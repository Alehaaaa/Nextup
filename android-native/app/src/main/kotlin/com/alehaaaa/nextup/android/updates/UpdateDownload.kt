package com.alehaaaa.nextup.android.updates

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import java.io.File
import java.io.InputStream
import java.io.OutputStream
import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.HttpsURLConnection

internal const val MAX_UPDATE_BYTES = 160L * 1024 * 1024
private val releasePath = Regex("/Alehaaaa/Nextup/releases/download/android-trial-v([0-9]+\\.[0-9]+\\.[0-9]+(?:-(?:alpha|beta|rc)[0-9]+)?)/Nextup-Android-Trial-\\1\\.apk")
private val assetHosts = setOf("release-assets.githubusercontent.com", "objects.githubusercontent.com")
internal class InvalidUpdate : Exception()
internal class DownloadFailed : Exception()

internal fun githubUpdateUrl(uri: URI, asset: Boolean): Boolean {
    if (uri.scheme != "https" || uri.rawUserInfo != null || uri.rawFragment != null || uri.port !in listOf(-1, 443))
        return false
    return if (asset) uri.host in assetHosts && uri.rawPath.startsWith("/github-production-release-asset")
        else uri.host == "github.com" && uri.rawQuery == null && releasePath.matches(uri.rawPath)
}

internal fun copyAndVerifyUpdate(input: InputStream, output: OutputStream, expectedSha: String, declaredSize: Long,
                                 limit: Long = MAX_UPDATE_BYTES, check: () -> Unit = {}, progress: (Long, Long) -> Unit): Long {
    if (!expectedSha.matches(Regex("[0-9a-f]{64}")) || declaredSize == 0L || declaredSize > limit) throw InvalidUpdate()
    val digest = MessageDigest.getInstance("SHA-256")
    val buffer = ByteArray(64 * 1024)
    var total = 0L
    var lastProgress = 0L
    while (true) {
        if (Thread.currentThread().isInterrupted) throw InterruptedException()
        check()
        val n = input.read(buffer)
        if (n < 0) break
        if (n == 0) continue
        total += n
        if (total > limit || declaredSize > 0 && total > declaredSize) throw InvalidUpdate()
        digest.update(buffer, 0, n)
        output.write(buffer, 0, n)
        if (total - lastProgress >= 256 * 1024) { progress(total, declaredSize); lastProgress = total }
    }
    if (total == 0L || declaredSize > 0 && total != declaredSize) throw InvalidUpdate()
    if (!MessageDigest.isEqual(digest.digest(), expectedSha.chunked(2).map { it.toInt(16).toByte() }.toByteArray()))
        throw InvalidUpdate()
    progress(total, declaredSize)
    return total
}

internal class UpdateTransfer {
    private val current = AtomicReference<HttpsURLConnection?>(null)
    private val cancelled = AtomicBoolean(false)
    private val started = System.nanoTime()

    fun opened(connection: HttpsURLConnection) { current.set(connection); check() }
    fun closed(connection: HttpsURLConnection) { current.compareAndSet(connection, null) }
    fun check() {
        if (cancelled.get()) throw InterruptedException()
        if (System.nanoTime() - started > TimeUnit.MINUTES.toNanos(3)) throw DownloadFailed()
    }
    fun cancel() { cancelled.set(true); current.getAndSet(null)?.disconnect() }
}

internal fun downloadUpdate(release: UpdateResult.Available, file: File, transfer: UpdateTransfer,
                            progress: (Long, Long) -> Unit) {
    fun fetch(uri: URI, asset: Boolean) {
        if (!githubUpdateUrl(uri, asset)) throw InvalidUpdate()
        val connection = uri.toURL().openConnection() as HttpsURLConnection
        try {
            transfer.opened(connection)
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 12_000
            connection.readTimeout = 12_000
            connection.setRequestProperty("Accept", "application/octet-stream")
            connection.setRequestProperty("Accept-Encoding", "identity")
            val status = connection.responseCode
            if (status in setOf(301, 302, 303, 307, 308) && !asset) {
                val redirect = connection.getHeaderField("Location")?.let { runCatching { URI(it) }.getOrNull() }
                    ?: throw InvalidUpdate()
                fetch(redirect, true)
                return
            }
            if (status != 200) throw DownloadFailed()
            if (connection.contentEncoding?.lowercase() !in listOf(null, "identity")) throw InvalidUpdate()
            connection.inputStream.use { input -> file.outputStream().use { out ->
                copyAndVerifyUpdate(input, out, release.sha256, connection.contentLengthLong, check = transfer::check, progress = progress)
            } }
        } finally { transfer.closed(connection); connection.disconnect() }
    }
    fetch(release.apk, false)
}

internal data class ApkIdentity(val id: String, val name: String?, val code: Long, val minSdk: Int, val signers: List<String>)
internal fun requireUpdateIdentity(release: UpdateResult.Available, candidate: ApkIdentity,
                                   current: ApkIdentity, sdk: Int) {
    if (candidate.id != APP_ID || current.id != APP_ID || candidate.name != release.name ||
        candidate.code != release.code.toLong() || candidate.code <= current.code ||
        candidate.minSdk != release.minSdk || candidate.minSdk > sdk ||
        candidate.signers != listOf(RELEASE_SIGNER) || current.signers != candidate.signers) throw InvalidUpdate()
}

@Suppress("DEPRECATION")
internal fun verifyUpdateApk(context: Context, release: UpdateResult.Available, file: File) {
    val pm = context.packageManager
    fun android.content.pm.PackageInfo.identity(): ApkIdentity {
        val certs = signingInfo?.apkContentsSigners.orEmpty().map { signature ->
            MessageDigest.getInstance("SHA-256").digest(signature.toByteArray()).joinToString("") { "%02x".format(it) }
        }
        return ApkIdentity(packageName, versionName, longVersionCode,
            applicationInfo?.minSdkVersion ?: throw InvalidUpdate(), certs)
    }
    val candidate = pm.getPackageArchiveInfo(file.absolutePath, PackageManager.GET_SIGNING_CERTIFICATES)
        ?.identity() ?: throw InvalidUpdate()
    val current = pm.getPackageInfo(context.packageName, PackageManager.GET_SIGNING_CERTIFICATES).identity()
    requireUpdateIdentity(release, candidate, current, Build.VERSION.SDK_INT)
}
