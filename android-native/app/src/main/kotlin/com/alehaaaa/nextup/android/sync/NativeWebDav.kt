package com.alehaaaa.nextup.android.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runInterruptible
import java.io.ByteArrayOutputStream
import java.net.URI
import java.security.MessageDigest
import java.util.Base64
import javax.net.ssl.HttpsURLConnection

internal enum class SyncPreset(val display: String, val url: String?) {
    CloudEurope("pCloud Europe", "https://ewebdav.pcloud.com/"),
    CloudUS("pCloud United States", "https://webdav.pcloud.com/"),
    Koofr("Koofr", "https://app.koofr.net/dav/Koofr/"),
    Custom("Other WebDAV server", null),
}

internal class SyncAccount(
    val preset: SyncPreset, val endpoint: URI, val username: String, val password: String, val folder: String,
) {
    val scopeKey: String
        get() {
            val identity = listOf(endpoint.toASCIIString(), username, folder).joinToString("\u0000")
            return MessageDigest.getInstance("SHA-256").digest(identity.toByteArray()).joinToString("") { "%02x".format(it) }
        }
    override fun toString() = "SyncAccount([redacted])"

    companion object {
        fun create(preset: SyncPreset, custom: String, username: String, password: String, folder: String): SyncAccount {
            val input = preset.url ?: custom.trim()
            val prefixed = if ("://" in input) input else "https://$input"
            val raw = prefixed.trimEnd('/') + "/"
            val uri = runCatching { URI(raw) }.getOrNull()
            val user = username.trim()
            val parts = folder.trim().trim('/').split('/')
            if (uri == null || uri.scheme != "https" || uri.host.isNullOrBlank() ||
                uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null ||
                uri.port !in -1..65535 || uri.port == 0 || raw.length > 1024 ||
                uri.normalize() != uri || uri.rawPath.contains(Regex("%(?:2e|2f|5c|00)", RegexOption.IGNORE_CASE)) ||
                uri.path.any { it == '\\' || it.isISOControl() } ||
                user.isEmpty() || user.length > 260 || user.any { it == ':' || it.isISOControl() } ||
                password.isBlank() || password.length > 2048 || password.any { it.isISOControl() } ||
                parts.size > 12 || parts.any { it.isBlank() || it.length > 100 || it in listOf(".", "..") ||
                    it.any { char -> char in "\\%?#" || char.isISOControl() } })
                throw NativeSyncFailure(SyncProblem.InvalidAccount)
            return SyncAccount(preset, uri, user, password, parts.joinToString("/"))
        }
    }
}

internal data class DavRevision(val contents: ByteArray, val strongTag: String?)
internal interface NativeDav {
    suspend fun get(file: String): DavRevision
    suspend fun replace(file: String, bytes: ByteArray, matching: String): Boolean
}

/** Only an explicitly connected HTTPS host, no redirects and only the existing native profile files. */
internal class HttpsNativeDav(private val account: SyncAccount) : NativeDav {
    override suspend fun get(file: String): DavRevision = request(file, "GET")
    override suspend fun replace(file: String, bytes: ByteArray, matching: String): Boolean {
        require(validStrongTag(matching))
        return try { request(file, "PUT", bytes, matching); true }
        catch (e: NativeSyncFailure) { if (e.problem == SyncProblem.Contention) false else throw e }
    }

    private suspend fun request(file: String, method: String, body: ByteArray? = null, match: String? = null): DavRevision =
        runInterruptible(Dispatchers.IO) {
            require(file in setOf("key.json", "state.enc"))
            require(method == "GET" || file == "state.enc" && method == "PUT" && body != null && match != null)
            val limit = if (file == "key.json") 8192 else MAX_NATIVE_BYTES
            val path = (account.folder.split("/") + "nextup-native" + file).joinToString("/") { part ->
                // The path is relative and each folder is encoded separately, so a space or Unicode name is safe.
                URI(null, null, "/$part", null).toASCIIString().removePrefix("/")
            }
            val connection = URI(account.endpoint.toASCIIString() + path).toURL().openConnection() as HttpsURLConnection
            try {
                connection.instanceFollowRedirects = false
                connection.useCaches = false
                connection.connectTimeout = 12_000
                connection.readTimeout = 18_000
                connection.requestMethod = method
                val auth = Base64.getEncoder().encodeToString("${account.username}:${account.password}".toByteArray(Charsets.UTF_8))
                connection.setRequestProperty("Authorization", "Basic $auth")
                connection.setRequestProperty("User-Agent", "Nextup/1.0 (Android)")
                connection.setRequestProperty("Cache-Control", "no-store, no-cache")
                connection.setRequestProperty("Accept-Encoding", "identity")
                if (body != null) {
                    check(body.size <= limit)
                    connection.doOutput = true
                    connection.setRequestProperty("If-Match", match!!)
                    connection.setRequestProperty("Content-Type", "application/octet-stream")
                    connection.setFixedLengthStreamingMode(body.size)
                    connection.outputStream.use { it.write(body) }
                }
                when (val code = connection.responseCode) {
                    401, 403 -> throw NativeSyncFailure(SyncProblem.Unauthorized)
                    404 -> throw NativeSyncFailure(SyncProblem.MissingProfile)
                    412 -> throw NativeSyncFailure(SyncProblem.Contention)
                    429, 503 -> throw NativeSyncFailure(SyncProblem.Unavailable,
                        connection.getHeaderField("Retry-After")?.toLongOrNull()?.coerceIn(1, 1800))
                    in 200..299 -> Unit
                    else -> throw NativeSyncFailure(SyncProblem.Unavailable)
                }
                if (body != null) return@runInterruptible DavRevision(byteArrayOf(), null)
                if (connection.contentLengthLong > limit || connection.contentEncoding?.lowercase() !in listOf(null, "identity"))
                    throw NativeSyncFailure(SyncProblem.Damaged)
                val data = connection.inputStream.use { input ->
                    val result = ByteArrayOutputStream()
                    val buffer = ByteArray(8192)
                    while (true) {
                        if (Thread.currentThread().isInterrupted) throw InterruptedException()
                        val size = input.read(buffer)
                        if (size < 0) break
                        if (result.size() + size > limit) throw NativeSyncFailure(SyncProblem.Damaged)
                        result.write(buffer, 0, size)
                    }
                    result.toByteArray()
                }
                DavRevision(data, connection.getHeaderField("ETag")?.takeIf(::validStrongTag))
            } catch (e: CancellationException) { throw e }
            catch (e: InterruptedException) { throw e }
            catch (e: NativeSyncFailure) { throw e }
            catch (_: Exception) { throw NativeSyncFailure(SyncProblem.Unavailable) }
            finally { connection.disconnect() }
        }
}

internal fun validStrongTag(tag: String): Boolean =
    tag.matches(Regex(""""[!#-~]{1,250}""""))

internal data class NativeExchange(
    val local: NativeProjection, val applied: Set<String>, val readOnly: Boolean, val blockedEdits: Boolean,
)

/** Only updates an existing, strongly revisioned Swift snapshot. It never writes key.json or sidecars. */
internal suspend fun exchangeNative(client: NativeDav, edits: List<NativeEdit>, changedAt: Double): NativeExchange {
    val key = NativeSyncWire.key(client.get("key.json").contents)
    try {
        repeat(5) {
            val remote = client.get("state.enc")
            val state = NativeSyncWire.open(remote.contents, key)
            val projection = projectNative(state)
            val strong = remote.strongTag
            // Do not assume a server without a strong tag supports concurrency protection.
            if (strong == null || !validStrongTag(strong)) return NativeExchange(projection, emptySet(), readOnly = true, blockedEdits = false)
            val merge = mergeNative(state, edits, changedAt)
            if (!merge.changed || client.replace("state.enc", NativeSyncWire.seal(state, key), strong)) {
                return NativeExchange(projectNative(state), merge.applied, readOnly = false,
                    blockedEdits = merge.applied.size != edits.size)
            }
        }
        throw NativeSyncFailure(SyncProblem.Contention)
    } finally { key.fill(0) }
}
