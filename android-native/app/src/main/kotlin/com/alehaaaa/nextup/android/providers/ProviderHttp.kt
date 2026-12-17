package com.alehaaaa.nextup.android.providers

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runInterruptible
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.URI
import java.net.URLEncoder
import javax.net.ssl.HttpsURLConnection

internal enum class FailureKind { Credentials, TrialEnded, Rejected, RateLimited, Unavailable, InvalidResponse }
internal class ProviderFailure(val kind: FailureKind) : Exception(kind.name)

internal class HttpCall(
    val uri: URI,
    val method: String = "GET",
    val token: String? = null,
    val payload: ByteArray? = null,
    val contentType: String? = null,
    val maximumBytes: Int = 1024 * 1024,
    val cinemetaRedirect: Boolean = false,
) {
    override fun toString() = "HttpCall([redacted])"
}
internal class HttpReply(val code: Int, val bytes: ByteArray) {
    override fun toString() = "HttpReply($code, [redacted])"
}
internal fun interface ProviderTransport { suspend fun execute(call: HttpCall): HttpReply }

internal class HttpsProviderTransport(private val allowedHosts: Set<String>) : ProviderTransport {
    override suspend fun execute(call: HttpCall): HttpReply = runInterruptible(Dispatchers.IO) { once(call) }

    private fun once(call: HttpCall): HttpReply {
        val url = call.uri
        if (!isHttps(url) || url.host !in allowedHosts || call.method !in listOf("GET", "POST") ||
            call.maximumBytes !in 1..4 * 1024 * 1024 ||
            call.token?.let { !isApiKey(it) } == true || (call.payload?.size ?: 0) > 16_384)
            throw ProviderFailure(FailureKind.Rejected)
        val connection = url.toURL().openConnection() as HttpsURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.useCaches = false
            connection.connectTimeout = 7_000
            connection.readTimeout = 9_000
            connection.requestMethod = call.method
            connection.setRequestProperty("Accept", "application/json")
            connection.setRequestProperty("Cache-Control", "no-store")
            call.token?.let { connection.setRequestProperty("Authorization", "Bearer $it") }
            call.payload?.let { payload ->
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", call.contentType ?: "application/json; charset=UTF-8")
                connection.setFixedLengthStreamingMode(payload.size)
                connection.outputStream.use { it.write(payload) }
            }
            val status = connection.responseCode
            if (status in setOf(301, 302, 307, 308) && call.cinemetaRedirect && url.host == CINEMETA &&
                call.method == "GET" && call.token == null && call.payload == null && url.path.startsWith("/catalog/")) {
                val target = connection.getHeaderField("Location")?.let { runCatching { URI(it) }.getOrNull() }
                if (target != null && isHttps(target) && target.host == CINEMETA_CATALOG)
                    return once(HttpCall(target, maximumBytes = call.maximumBytes))
            }
            if (status !in 200..299) return HttpReply(status, byteArrayOf())
            val announcedSize = connection.contentLengthLong
            if (announcedSize > call.maximumBytes) throw ProviderFailure(FailureKind.InvalidResponse)
            val bytes = connection.inputStream.use { input ->
                val out = ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    if (Thread.currentThread().isInterrupted) throw InterruptedException()
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (out.size().toLong() + count > call.maximumBytes) throw ProviderFailure(FailureKind.InvalidResponse)
                    out.write(buffer, 0, count)
                }
                out.toByteArray()
            }
            return HttpReply(status, bytes)
        } catch (e: InterruptedException) {
            throw e
        } catch (e: CancellationException) {
            throw e
        } catch (e: ProviderFailure) {
            throw e
        } catch (_: Exception) {
            throw ProviderFailure(FailureKind.Unavailable)
        } finally {
            connection.disconnect()
        }
    }
}

internal fun isApiKey(value: String): Boolean =
    value.length in 4..2048 && value.all { it in '!'..'~' }

internal fun isHttps(uri: URI): Boolean = uri.scheme == "https" && !uri.host.isNullOrBlank() &&
    uri.rawUserInfo == null && uri.fragment == null && uri.port in listOf(-1, 443)

private fun encode(s: String) = URLEncoder.encode(s, "UTF-8")
internal fun form(values: Map<String, String>) = values.entries.joinToString("&") { "${encode(it.key)}=${encode(it.value)}" }
internal fun endpoint(host: String, path: String, query: Map<String, String> = emptyMap()): URI {
    require(path.startsWith('/') && !path.contains("..") && '?' !in path && '#' !in path)
    return URI("https://$host$path" + if (query.isEmpty()) "" else "?${form(query)}")
}

internal suspend fun ProviderTransport.json(call: HttpCall): JSONObject {
    val reply = execute(call)
    return when (reply.code) {
        in 200..299 -> {
            if (reply.bytes.size > call.maximumBytes) throw ProviderFailure(FailureKind.InvalidResponse)
            try { JSONObject(reply.bytes.toString(Charsets.UTF_8)) } catch (_: Exception) {
                throw ProviderFailure(FailureKind.InvalidResponse)
            }
        }
        401, 403 -> throw ProviderFailure(FailureKind.Credentials)
        410 -> throw ProviderFailure(FailureKind.TrialEnded)
        400, 404, 409 -> throw ProviderFailure(FailureKind.Rejected)
        429 -> throw ProviderFailure(FailureKind.RateLimited)
        else -> throw ProviderFailure(FailureKind.Unavailable)
    }
}

internal fun JSONObject.obj(key: String) = optJSONObject(key) ?: throw ProviderFailure(FailureKind.InvalidResponse)
internal fun JSONObject.string(key: String): String? = (opt(key) as? String)?.trim()?.takeIf(String::isNotEmpty)
internal fun org.json.JSONArray.objects(limit: Int = 100): List<JSONObject> =
    (0 until minOf(length(), limit)).mapNotNull { optJSONObject(it) }

internal fun parsePublicDirect(value: String?): URI {
    val uri = value?.let { runCatching { URI(it) }.getOrNull() }
        ?: throw ProviderFailure(FailureKind.InvalidResponse)
    val host = uri.host?.lowercase() ?: throw ProviderFailure(FailureKind.InvalidResponse)
    if (!isHttps(uri) || '.' !in host || host.endsWith(".local") || host.endsWith(".localhost") ||
        host.all { it.isDigit() || it == '.' } || ':' in host)
        throw ProviderFailure(FailureKind.InvalidResponse)
    return uri
}
