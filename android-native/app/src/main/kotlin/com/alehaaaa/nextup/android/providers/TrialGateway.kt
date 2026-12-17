package com.alehaaaa.nextup.android.providers

import com.alehaaaa.nextup.android.core.requireActivationOrigin
import com.alehaaaa.nextup.android.validInviteFormat
import org.json.JSONObject
import java.net.URI
import java.time.Instant

internal data class TrialFileHint(val filename: String? = null, val season: Int? = null, val episode: Int? = null)
internal class TrialReceipt(
    val token: String, val expiresAt: Instant, val metadata: Set<ConnectionSlot>? = null,
) {
    override fun toString() = "TrialReceipt([redacted])"
}

/** Compatible with the Swift receipt-only gateway branch. Origin must be set by the build owner. */
internal class ReceiptGateway(origin: URI, private val transport: ProviderTransport) {
    private val base = requireActivationOrigin(origin)
    private val tmdbMarker = "nextup-gateway-session"

    fun tmdbSession(receipt: TrialReceipt, revoked: suspend () -> Unit): TmdbSession =
        TmdbSession(TmdbClient(ProviderTransport { original ->
            if (!isHttps(original.uri) || original.uri.host != TMDB_HOST ||
                original.method != "GET" || original.payload != null || original.token != tmdbMarker ||
                !original.uri.rawPath.startsWith("/3/")) throw ProviderFailure(FailureKind.Rejected)
            // Construct a new request to the fixed gateway. The synthetic TMDB bearer is never sent.
            val path = "/v1/tmdb" + original.uri.rawPath + (original.uri.rawQuery?.let { "?$it" } ?: "")
            val response = transport.execute(HttpCall(base.resolve(path), token = receipt.token,
                maximumBytes = original.maximumBytes.coerceAtMost(1024 * 1024)))
            if (response.code in listOf(401, 403, 410)) revoked()
            response
        }), tmdbMarker)
    suspend fun activate(code: String): TrialReceipt {
        val cleaned = code.trim()
        if (!validInviteFormat(cleaned))
            throw ProviderFailure(FailureKind.Rejected)
        val json = transport.json(request("activate", json = JSONObject().put("code", cleaned)))
        val token = json.string("token")?.takeIf { it.matches(Regex("[A-Za-z0-9._-]{20,256}")) }
            ?: throw ProviderFailure(FailureKind.InvalidResponse)
        return TrialReceipt(token, expiry(json), metadataSlots(json))
    }

    suspend fun refresh(receipt: TrialReceipt): TrialReceipt {
        val response = transport.json(request("status", receipt.token))
        return TrialReceipt(receipt.token, expiry(response), metadataSlots(response))
    }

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

private fun metadataSlots(json: JSONObject): Set<ConnectionSlot>? = json.optJSONObject("services")?.let { services ->
    buildSet {
        if (services.opt("tmdb") == true) add(ConnectionSlot.TMDB)
        if (services.opt("omdb") == true) add(ConnectionSlot.OMDB)
    }
}

internal fun expiry(json: JSONObject): Instant {
    val seconds = json.optDouble("expiresAt", Double.NaN)
    if (!seconds.isFinite() || seconds <= 0 || seconds >= 253_402_300_799)
        throw ProviderFailure(FailureKind.InvalidResponse)
    return Instant.ofEpochMilli((seconds * 1000).toLong())
}
