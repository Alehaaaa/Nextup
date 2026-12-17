package com.alehaaaa.nextup.android.providers

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.net.URI
import java.time.Instant
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal const val CINEMETA = "v3-cinemeta.strem.io"
internal const val CINEMETA_CATALOG = "cinemeta-catalogs.strem.io"
internal val CINEMETA_HOSTS = setOf(CINEMETA, CINEMETA_CATALOG)
internal enum class CinemaKind(val path: String, val label: String) { Movie("movie", "Movies"), Series("series", "Series") }
internal data class CinemaClip(val id: String, val label: String)
internal data class CinemaEpisode(val season: Int, val number: Int, val name: String, val image: String?, val upcoming: Boolean)
internal data class CinemaTitle(
    val id: String, val kind: CinemaKind, val name: String, val year: String, val description: String,
    val poster: String?, val backdrop: String?, val genres: List<String>, val runtime: String?, val imdb: String?,
    val certification: String?, val episodes: List<CinemaEpisode> = emptyList(), val clips: List<CinemaClip> = emptyList(),
) {
    val key get() = "${kind.path}-$id"
}

internal class Cinemeta(private val transport: ProviderTransport, private val directory: File? = null) {
    suspend fun catalog(kind: CinemaKind, query: String? = null): List<CinemaTitle> {
        val extra = query?.trim()?.take(100)?.takeIf(String::isNotEmpty)
        val suffix = extra?.let { "/${form(mapOf("search" to it)).replace("+", "%20").replace(".", "%2E")}" }.orEmpty()
        val path = "/catalog/${kind.path}/top$suffix.json"
        return get(if (extra == null) "catalog-${kind.path}" else null, path) { root ->
            val rows = root.optJSONArray("metas") ?: throw ProviderFailure(FailureKind.InvalidResponse)
            rows.objects(60).mapNotNull { parseCinemaTitle(kind, it) }.distinctBy { it.id }
        }
    }

    suspend fun details(item: CinemaTitle): CinemaTitle {
        require(isImdbId(item.id))
        return get("meta-${item.key}", "/meta/${item.kind.path}/${item.id}.json") {
            val row = it.obj("meta")
            val full = parseCinemaTitle(item.kind, row)?.takeIf { data -> data.id == item.id }
                ?: throw ProviderFailure(FailureKind.InvalidResponse)
            val episodes = row.optJSONArray("videos")?.objects(5000).orEmpty().mapNotNull { video ->
                val season = video.optInt("season", -1)
                val number = video.optInt("episode", video.optInt("number", -1))
                if (season < 0 || number < 1) return@mapNotNull null
                val date = video.string("released") ?: video.string("firstAired")
                val upcoming = date?.let { s -> runCatching { Instant.parse(s).isAfter(Instant.now()) }.getOrDefault(false) } ?: false
                CinemaEpisode(season, number, (video.string("title") ?: video.string("name") ?: "Episode $number").take(200),
                    image(video.string("thumbnail")), upcoming)
            }.distinctBy { episode -> episode.season to episode.number }.sortedWith(compareBy({ e -> e.season }, { e -> e.number }))
            full.copy(episodes = episodes, clips = parseCinemaClips(row))
        }
    }

    private suspend fun <T> get(cacheKey: String?, path: String, parse: (JSONObject) -> T): T = withContext(Dispatchers.IO) {
        val file = cacheKey?.let { directory?.let { dir -> AtomicFile(File(dir, "$it.json")) } }
        fun body(bytes: ByteArray): T {
            if (bytes.size > MAX) throw ProviderFailure(FailureKind.InvalidResponse)
            return try { parse(JSONObject(bytes.toString(Charsets.UTF_8))) } catch (e: ProviderFailure) { throw e }
            catch (_: Exception) { throw ProviderFailure(FailureKind.InvalidResponse) }
        }
        fun cached(): T? = file?.let { runCatching { if (it.baseFile.length() in 1..MAX.toLong()) body(it.readFully()) else null }.getOrNull() }
        val fresh = if (path.startsWith("/meta/")) 24 * 60 * 60_000L else 15 * 60_000L
        if (file != null && System.currentTimeMillis() - file.baseFile.lastModified() in 0..fresh)
            cached()?.let { return@withContext it }
        try {
            val call = HttpCall(endpoint(CINEMETA, path), maximumBytes = MAX, cinemetaRedirect = true)
            val reply = transport.execute(call)
            if (reply.code !in 200..299) throw ProviderFailure(FailureKind.Unavailable)
            val result = body(reply.bytes)
            if (file != null) runCatching {
                val out = file.startWrite()
                try { out.write(reply.bytes); file.finishWrite(out) } catch (e: Exception) { file.failWrite(out); throw e }
            }
            result
        } catch (e: CancellationException) { throw e }
        catch (e: Exception) { cached() ?: throw e }
    }

    suspend fun clearCache() = withContext(Dispatchers.IO) {
        directory?.listFiles()?.filter { it.isFile }?.forEach { it.delete() }
    }

    companion object {
        private const val MAX = 4 * 1024 * 1024
        fun production(context: Context) = Cinemeta(HttpsProviderTransport(CINEMETA_HOSTS), File(context.cacheDir, "cinemeta").apply { mkdirs() })
    }
}

private fun image(value: String?): String? = value?.takeIf { it.length <= 2048 }?.let {
    runCatching { URI(it) }.getOrNull()?.takeIf { uri ->
        isHttps(uri) && uri.host in setOf("images.metahub.space", "episodes.metahub.space", "image.tmdb.org", "m.media-amazon.com")
    }?.toString()
}

internal fun parseCinemaTitle(kind: CinemaKind, json: JSONObject): CinemaTitle? {
    val id = json.string("id")?.takeIf(::isImdbId) ?: return null
    if (json.string("type")?.let { it != kind.path } == true) return null
    val name = json.string("name")?.take(200) ?: return null
    val genres = json.optJSONArray("genres") ?: json.optJSONArray("genre")
    return CinemaTitle(id, kind, name, (json.string("releaseInfo") ?: json.opt("year")?.toString().orEmpty()).take(24),
        json.string("description")?.take(3000).orEmpty(), image(json.string("poster")), image(json.string("background")),
        if (genres == null) emptyList() else (0 until minOf(genres.length(), 8)).mapNotNull { (genres.opt(it) as? String)?.take(30) },
        json.string("runtime")?.take(36), json.string("imdbRating")?.takeIf { it.toDoubleOrNull()?.let { score -> score in 0.1..10.0 } == true },
        (json.string("certification") ?: json.string("rated"))?.take(12))
}

internal fun parseCinemaClips(meta: JSONObject): List<CinemaClip> {
    val youtubeId = Regex("[A-Za-z0-9_-]{11}")
    val trailers = meta.optJSONArray("trailers")?.objects(25).orEmpty().mapNotNull { item ->
        val id = item.string("source")?.takeIf(youtubeId::matches) ?: return@mapNotNull null
        CinemaClip(id, item.string("type")?.take(50) ?: "Trailer")
    }
    val streams = meta.optJSONArray("trailerStreams")?.objects(25).orEmpty().mapNotNull { item ->
        val id = item.string("ytId")?.takeIf(youtubeId::matches) ?: return@mapNotNull null
        CinemaClip(id, "Trailer")
    }
    return (trailers + streams).distinctBy { it.id }.take(8)
}
