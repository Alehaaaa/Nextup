package com.alehaaaa.nextup.android.providers

import org.json.JSONObject

internal const val TMDB_HOST = "api.themoviedb.org"
internal const val OMDB_HOST = "www.omdbapi.com"
internal enum class MediaKind(val resource: String) { Movie("movie"), Series("tv") }
internal data class CatalogEntry(
    val id: Int,
    val kind: MediaKind,
    val title: String,
    val year: String?,
    val synopsis: String?,
    val vote: Double?,
)
internal data class CatalogDetails(val entry: CatalogEntry, val imdbId: String?, val genres: List<String>, val seasons: List<Int>)
internal data class EpisodeInfo(val number: Int, val title: String, val date: String?)
internal data class ScoreValue(val name: String, val display: String)

internal class TmdbClient(private val transport: ProviderTransport) {
    suspend fun trending(key: String) = list("/3/trending/all/week", key)
    suspend fun search(term: String, key: String): List<CatalogEntry> {
        val query = term.trim()
        if (query.isEmpty()) return emptyList()
        return list("/3/search/multi", key, mapOf("query" to query.take(120), "include_adult" to "false"))
    }

    suspend fun details(entry: CatalogEntry, key: String): CatalogDetails {
        require(entry.id > 0)
        val json = read("/3/${entry.kind.resource}/${entry.id}", key, mapOf("append_to_response" to "external_ids"))
        val imdb = json.string("imdb_id") ?: json.optJSONObject("external_ids")?.string("imdb_id")
        return CatalogDetails(parseEntry(json, entry.kind) ?: entry, imdb?.takeIf(::isImdbId),
            json.optJSONArray("genres")?.objects()?.mapNotNull { it.string("name") }.orEmpty(),
            json.optJSONArray("seasons")?.objects()?.mapNotNull { row ->
                row.optInt("season_number", -1).takeIf { it >= 0 }
            }?.distinct().orEmpty())
    }

    suspend fun episodes(seriesId: Int, season: Int, key: String): List<EpisodeInfo> {
        require(seriesId > 0 && season >= 0)
        return read("/3/tv/$seriesId/season/$season", key).optJSONArray("episodes")?.objects(150)?.mapNotNull { row ->
            val number = row.optInt("episode_number", -1).takeIf { it > 0 } ?: return@mapNotNull null
            EpisodeInfo(number, row.string("name") ?: "Episode $number", row.string("air_date"))
        }.orEmpty()
    }

    private suspend fun list(path: String, key: String, query: Map<String, String> = emptyMap()) =
        read(path, key, query).optJSONArray("results")?.objects()?.mapNotNull(::parseEntry)
            ?.distinctBy { it.kind to it.id } ?: throw ProviderFailure(FailureKind.InvalidResponse)

    private suspend fun read(path: String, key: String, query: Map<String, String> = emptyMap()) =
        transport.json(HttpCall(endpoint(TMDB_HOST, path, query), token = checkedKey(key)))

    private fun parseEntry(json: JSONObject, fallback: MediaKind? = null): CatalogEntry? {
        val kind = when (json.string("media_type")) {
            "tv" -> MediaKind.Series
            "movie" -> MediaKind.Movie
            null -> fallback ?: return null
            else -> return null
        }
        val id = json.optInt("id", -1).takeIf { it > 0 } ?: return null
        val title = json.string(if (kind == MediaKind.Movie) "title" else "name") ?: return null
        if (json.optBoolean("adult", false)) return null
        val year = json.string(if (kind == MediaKind.Movie) "release_date" else "first_air_date")
            ?.take(4)?.takeIf { it.length == 4 && it.all(Char::isDigit) }
        return CatalogEntry(id, kind, title.take(250), year, json.string("overview")?.take(4_000),
            json.optDouble("vote_average", Double.NaN).takeIf { it.isFinite() && it > 0 && it <= 10 })
    }
}

internal fun isImdbId(id: String) = Regex("tt[0-9]{6,12}").matches(id)
internal fun checkedKey(key: String): String =
    key.trim().takeIf(::isApiKey) ?: throw ProviderFailure(FailureKind.Credentials)

internal class OmdbClient(private val transport: ProviderTransport) {
    suspend fun ratings(imdb: String, key: String): List<ScoreValue> {
        require(isImdbId(imdb))
        val row = transport.json(HttpCall(endpoint(OMDB_HOST, "/", mapOf("i" to imdb, "apikey" to checkedKey(key))), maximumBytes = 65_536))
        if (row.string("Response") != "True") throw ProviderFailure(FailureKind.Rejected)
        if (row.string("imdbID") != imdb) throw ProviderFailure(FailureKind.InvalidResponse)
        return ratingsFromOmdb(row)
    }
}

internal fun ratingsFromOmdb(row: JSONObject): List<ScoreValue> =
    row.optJSONArray("Ratings")?.objects(8)?.mapNotNull {
        val source = it.string("Source")?.takeIf { name -> name in setOf("Internet Movie Database", "Rotten Tomatoes", "Metacritic") }
            ?: return@mapNotNull null
        val display = it.string("Value")?.takeIf { value -> Regex("[0-9./%]{1,14}").matches(value) } ?: return@mapNotNull null
        ScoreValue(if (source == "Internet Movie Database") "IMDb" else source, display)
    }.orEmpty()
