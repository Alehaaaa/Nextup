package com.alehaaaa.nextup.android.providers

import com.alehaaaa.nextup.android.core.requireActivationOrigin
import com.alehaaaa.nextup.android.validInviteFormat
import org.json.JSONObject
import java.net.URI
import java.time.Instant

internal data class TrialFileHint(val filename: String? = null, val season: Int? = null, val episode: Int? = null)
internal class TrialReceipt(val token: String, val expiresAt: Instant) {
    override fun toString() = "TrialReceipt([redacted])"
}

/** Compatible with the Swift receipt-only gateway branch. Origin must be set by the build owner. */
internal class ReceiptGateway(origin: URI, private val transport: ProviderTransport) {
    private val base = requireActivationOrigin(origin)
    suspend fun activate(code: String): TrialReceipt {
        val cleaned = code.trim()
        if (!validInviteFormat(cleaned))
            throw ProviderFailure(FailureKind.Rejected)
        val json = transport.json(request("activate", json = JSONObject().put("code", cleaned)))
        val token = json.string("token")?.takeIf { it.matches(Regex("[A-Za-z0-9._-]{20,256}")) }
            ?: throw ProviderFailure(FailureKind.InvalidResponse)
        return TrialReceipt(token, expiry(json))
    }

    suspend fun refresh(receipt: TrialReceipt) =
        TrialReceipt(receipt.token, expiry(transport.json(request("status", receipt.token))))

    suspend fun ratings(receipt: TrialReceipt, imdbId: String): List<ScoreValue> {
        require(isImdbId(imdbId))
        return ratingsFromOmdb(transport.json(request("ratings", receipt.token, JSONObject().put("imdbID", imdbId))))
    }

    suspend fun resolve(receipt: TrialReceipt, magnet: String, hint: TrialFileHint): URI {
        require(magnet.length in 1..8192 && magnet.startsWith("magnet:?xt=urn:btih:", ignoreCase = true))
        require(hint.season == null || hint.season >= 0)
        require(hint.episode == null || hint.episode > 0)
        val payload = JSONObject().put("magnet", magnet)
        hint.filename?.take(255)?.let { payload.put("filename", it) }
        hint.season?.let { payload.put("season", it) }
        hint.episode?.let { payload.put("episode", it) }
        return parsePublicDirect(transport.json(request("resolve", receipt.token, payload)).string("url"))
    }

    private fun request(operation: String, token: String? = null, json: JSONObject? = null) =
        HttpCall(base.resolve("/v1/$operation"), if (json == null) "GET" else "POST", token,
            json?.toString()?.toByteArray(), maximumBytes = 65_536)
}

internal fun expiry(json: JSONObject): Instant {
    val seconds = json.optDouble("expiresAt", Double.NaN)
    if (!seconds.isFinite() || seconds <= 0 || seconds >= 253_402_300_799)
        throw ProviderFailure(FailureKind.InvalidResponse)
    return Instant.ofEpochMilli((seconds * 1000).toLong())
}
