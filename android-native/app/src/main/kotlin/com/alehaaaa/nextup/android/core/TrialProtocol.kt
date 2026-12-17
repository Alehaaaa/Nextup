package com.alehaaaa.nextup.android.core

import com.alehaaaa.nextup.android.validInviteFormat
import org.json.JSONObject
import java.net.URI

/** Existing Swift v2 handshake. This response is a seed, not a verifiable expiry receipt. */
internal class TrialProtocol(
    origin: URI,
    private val transport: TrialTransport,
) {
    private val endpoint: URI = requireActivationOrigin(origin).resolve("/v2/activate")

    fun redeem(invite: String): ActivationResult {
        if (!validInviteFormat(invite)) return ActivationResult.BadInvite
        val request = JSONObject().put("code", invite.trim()).put("wantsTMDB", true).toString()
        val reply = try {
            transport.postJson(endpoint, request.toByteArray(Charsets.UTF_8), maximumResponseBytes = 4096)
        } catch (_: Exception) {
            return ActivationResult.Unavailable
        }
        return parseTrialReply(reply.status, reply.payload)
    }
}

internal fun requireActivationOrigin(origin: URI): URI {
    require(origin.scheme.equals("https", ignoreCase = true)
        && !origin.host.isNullOrBlank()
        && origin.userInfo == null && origin.rawQuery == null && origin.rawFragment == null
        && origin.port in listOf(-1, 443)
        && origin.rawPath in listOf("", "/")) { "A plain HTTPS activation origin is required." }
    return origin
}

internal interface TrialTransport {
    /** Implementations must not redirect, persist or log the request or reply. */
    fun postJson(endpoint: URI, body: ByteArray, maximumResponseBytes: Int): TrialHttpResponse
}

internal class TrialHttpResponse(val status: Int, val payload: ByteArray)

internal sealed interface ActivationResult {
    data object BadInvite : ActivationResult
    data object Unavailable : ActivationResult
    // No data class: toString() must not reveal any seed values.
    class Seed(val allDebrid: String, val omdb: String, val tmdb: String) : ActivationResult {
        override fun toString() = "ActivationResult.Seed([redacted])"
    }
}

internal fun parseTrialReply(status: Int, body: ByteArray): ActivationResult {
    if (status in setOf(400, 401, 404, 409, 410)) return ActivationResult.BadInvite
    if (status != 200 || body.size > 4096) return ActivationResult.Unavailable
    val json = try { JSONObject(body.toString(Charsets.UTF_8)) } catch (_: Exception) { return ActivationResult.Unavailable }
    if (json.opt("version") != 1) return ActivationResult.Unavailable
    val allDebrid = json.opt("allDebrid") as? String ?: return ActivationResult.Unavailable
    val omdb = json.opt("omdb") as? String ?: return ActivationResult.Unavailable
    val tmdb = json.opt("tmdb") as? String ?: return ActivationResult.Unavailable
    if (allDebrid.isBlank() || allDebrid.toByteArray().size !in 1..160 ||
        omdb.isBlank() || omdb.toByteArray().size !in 1..160 ||
        tmdb.length !in 1..2048 || !tmdb.matches(Regex("[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+"))
    ) return ActivationResult.Unavailable
    return ActivationResult.Seed(allDebrid, omdb, tmdb)
}
