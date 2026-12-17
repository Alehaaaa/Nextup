package com.alehaaaa.nextup.android.providers

import com.alehaaaa.nextup.android.playback.PlaybackKey
import java.net.URI
import kotlinx.coroutines.CancellationException
import org.json.JSONObject

private const val TORRENTIO_HOST = "torrentio.strem.fun"
private const val MOVIE_PATH = "/stream/movie/{imdb_id}.json"
private const val SERIES_PATH = "/stream/series/{imdb_id}:{season}:{episode}.json"
private val hashPattern = Regex("[0-9a-f]{40}")
internal fun isSourceHash(value: String) = hashPattern.matches(value)

internal data class SourceQuery(val imdb: String, val season: Int?, val episode: Int?) {
    init {
        require(isImdbId(imdb))
        require((season == null && episode == null) ||
            (season != null && season in 0..999 && episode != null && episode in 1..9999))
    }

    companion object {
        fun from(key: PlaybackKey): SourceQuery? {
            val prefix = if (key.season == null) "movie-" else "series-"
            if (!key.titleId.startsWith(prefix)) return null
            return runCatching { SourceQuery(key.titleId.removePrefix(prefix), key.season, key.episode) }.getOrNull()
        }
    }
}

internal sealed class TitleSource(val label: String) {
    class Direct(label: String, val url: URI) : TitleSource(label)
    class Magnet(label: String, val hash: String) : TitleSource(label)
    override fun toString() = "TitleSource([redacted])"
}

/** Honor the checked-in definition's contract but never interpret arbitrary YAML as a network action. */
internal fun torrentioEndpoint(definition: String, query: SourceQuery): URI {
    parseProviderDefinition("torrentio", definition)
    val rawKey = if (query.season == null) "movie" else "series"
    val template = if (query.season == null) MOVIE_PATH else SERIES_PATH
    // Accept only the literal approved template; never substitute into a remotely supplied URL.
    val expected = Regex("""^    ${rawKey}:\s*"https://${Regex.escape(TORRENTIO_HOST + template)}"\s*(?:#.*)?$""")
    var inApi = false
    var inUrls = false
    var matches = 0
    var keys = 0
    definition.lineSequence().forEach { line ->
        if (line.isBlank() || line.trimStart().startsWith("#")) return@forEach
        if (!line.first().isWhitespace()) {
            inApi = line.trimEnd() == "api:"
            inUrls = false
        } else if (inApi && line.startsWith("  ") && line.getOrNull(2)?.isWhitespace() == false) {
            inUrls = line.trim() == "urls:"
        } else if (inApi && inUrls && line.trimStart().startsWith("$rawKey:")) {
            keys++
            if (expected.matches(line)) matches++
        }
    }
    if (matches != 1 || keys != 1) throw ProviderFailure(FailureKind.InvalidResponse)
    val path = template.replace("{imdb_id}", query.imdb).replace("{season}", query.season.toString())
        .replace("{episode}", query.episode.toString())
    return endpoint(TORRENTIO_HOST, path)
}

internal class TitleSources(
    private val transport: ProviderTransport = HttpsProviderTransport(setOf(TORRENTIO_HOST)),
) {
    suspend fun fetch(definition: String, query: SourceQuery): List<TitleSource> =
        parseTorrentioStreams(transport.json(HttpCall(torrentioEndpoint(definition, query), maximumBytes = 524_288)))
}

internal fun parseTorrentioStreams(result: JSONObject): List<TitleSource> {
    val streams = result.optJSONArray("streams") ?: throw ProviderFailure(FailureKind.InvalidResponse)
    val seen = mutableSetOf<String>()
    return streams.objects(120).mapNotNull { item ->
        val label = listOfNotNull(item.string("name"), item.string("title")).joinToString(" · ")
            .map { if (it.isISOControl()) ' ' else it }.joinToString("").take(190).ifBlank { "Torrentio" }
        val hints = item.optJSONObject("behaviorHints")
        val direct = item.string("url")?.takeIf { it.length <= 2048 }?.let {
            runCatching { parsePublicDirect(it) }.getOrNull()
        }?.takeIf { it.host == TORRENTIO_HOST && hints?.has("proxyHeaders") != true }
        val hash = item.string("infoHash")?.lowercase()?.takeIf(::isSourceHash)
        when {
            direct != null && seen.add("url:$direct") -> TitleSource.Direct(label, direct)
            hash != null && seen.add("hash:$hash") -> TitleSource.Magnet(label, hash)
            else -> null
        }
    }
}

private val videoExtensions = setOf("mp4", "m4v", "mkv", "webm", "mov", "avi", "ts")
private val excluded = Regex("(?i)(^|[^a-z0-9])(sample|trailer|featurette|extras)([^a-z0-9]|$)")
private val episodeToken = Regex("(?i)(?<![a-z0-9])s(\\d{1,3})[ ._-]*e(\\d{1,4})(?![a-z0-9])")
private val multiEpisode = Regex("(?i)s\\d{1,3}[ ._-]*e\\d{1,4}[ ._]*(?:(?:-|&|to)[ ._]*(?:e\\d|\\d)|e\\d)")

internal fun exactReadyFile(query: SourceQuery, rows: List<CloudFile>): CloudFile? {
    val videos = rows.filter { file ->
        val name = file.name.substringAfterLast('/')
        name.substringAfterLast('.', "").lowercase() in videoExtensions && !excluded.containsMatchIn(file.name) &&
            (query.season == null || (!multiEpisode.containsMatchIn(name) &&
                episodeToken.findAll(name).map { it.groupValues[1].toInt() to it.groupValues[2].toInt() }.toList() ==
                    listOf(query.season to query.episode)))
    }
    return videos.singleOrNull()
}

internal suspend fun <T> sourceAttempt(block: suspend () -> T): T? = try {
    block()
} catch (e: CancellationException) {
    throw e
} catch (_: Exception) {
    null
}
