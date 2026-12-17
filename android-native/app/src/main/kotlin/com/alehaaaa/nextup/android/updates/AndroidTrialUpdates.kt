package com.alehaaaa.nextup.android.updates

import com.alehaaaa.nextup.android.providers.HttpCall
import com.alehaaaa.nextup.android.providers.HttpsProviderTransport
import com.alehaaaa.nextup.android.providers.ProviderTransport
import com.alehaaaa.nextup.android.providers.string
import org.json.JSONObject
import java.net.URI

private const val REPO = "Alehaaaa/Nextup"
internal const val APP_ID = "com.alehaaaa.nextup.android.trial"
internal const val RELEASE_SIGNER = "29cea222a61e3a3043e71749eaaa43b5d52e811ee2e75a9b62e7413a490c30d9"
private const val FEED_HOST = "raw.githubusercontent.com"
internal val releaseFeedUri = URI("https://$FEED_HOST/$REPO/refs/heads/android/trial/android-native/updates/android-trial.json")
private val releaseVersion = Regex("[0-9]+\\.[0-9]+\\.[0-9]+(?:-(?:alpha|beta|rc)[0-9]+)?")

internal sealed interface UpdateResult {
    data object NoRelease : UpdateResult
    data object Current : UpdateResult
    data object UnsupportedDevice : UpdateResult
    data object Unavailable : UpdateResult
    data class Available(
        val name: String, val code: Int, val minSdk: Int, val releasePage: URI, val apk: URI, val sha256: String
    ) : UpdateResult
}

internal class AndroidTrialUpdates(
    private val transport: ProviderTransport = HttpsProviderTransport(setOf(FEED_HOST)),
) {
    suspend fun check(currentCode: Int, deviceSdk: Int): UpdateResult {
        val response = transport.execute(HttpCall(URI("$releaseFeedUri?check=${System.currentTimeMillis() / 60_000}"), maximumBytes = 16_384))
        if (response.code == 404) return UpdateResult.NoRelease
        if (response.code != 200 || response.bytes.size > 16_384) return UpdateResult.Unavailable
        return runCatching { readUpdate(JSONObject(response.bytes.toString(Charsets.UTF_8)), currentCode, deviceSdk) }
            .getOrDefault(UpdateResult.Unavailable)
    }
}

internal fun readUpdate(data: JSONObject, installed: Int, sdk: Int): UpdateResult {
    if (data.optInt("schema") != 1 || data.string("channel") != "android-trial" || data.string("applicationId") != APP_ID)
        return UpdateResult.Unavailable
    if (data.has("release") && data.isNull("release")) return UpdateResult.NoRelease
    val item = data.optJSONObject("release") ?: return UpdateResult.Unavailable
    val name = item.string("versionName")?.takeIf(releaseVersion::matches) ?: return UpdateResult.Unavailable
    val code = (item.opt("versionCode") as? Int)?.takeIf { it > 0 } ?: return UpdateResult.Unavailable
    val minSdk = (item.opt("minSdk") as? Int)?.takeIf { it in 28..100 } ?: return UpdateResult.Unavailable
    val tag = "android-trial-v$name"
    val page = "https://github.com/$REPO/releases/tag/$tag"
    val apk = "https://github.com/$REPO/releases/download/$tag/Nextup-Android-Trial-$name.apk"
    val sha = item.string("sha256")?.takeIf { it.matches(Regex("[0-9a-f]{64}")) }
        ?: return UpdateResult.Unavailable
    val signer = item.string("certificateSha256")
    if (signer != RELEASE_SIGNER || item.string("tag") != tag || item.string("releasePage") != page || item.string("apkUrl") != apk)
        return UpdateResult.Unavailable
    return when {
        code <= installed -> UpdateResult.Current
        minSdk > sdk -> UpdateResult.UnsupportedDevice
        else -> UpdateResult.Available(name, code, minSdk, URI(page), URI(apk), sha)
    }
}
