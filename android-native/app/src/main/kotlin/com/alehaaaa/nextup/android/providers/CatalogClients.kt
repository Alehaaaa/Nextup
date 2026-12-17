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
    val poster: String? = null,
    val backdrop: String? = null,
)
internal data class CatalogDetails(val entry: CatalogEntry, val imdbId: String?, val genres: List<String>, val seasons: List<Int>)
internal data class EpisodeInfo(val number: Int, val title: String, val date: String?)
internal data class ScoreValue(val name: String, val display: String)
internal data class TmdbPersonRef(val id: Int, val name: String, val portrait: String?, val role: String?)
internal data class TmdbTitleCredits(val cast: List<TmdbPersonRef>, val crew: List<TmdbPersonRef>)
internal data class TmdbPerson(
    val ref: TmdbPersonRef,
    val biography: String?,
    val department: String?,
    val birthday: java.time.LocalDate?,
    val deathday: java.time.LocalDate?,
    val birthplace: String?,
    val knownFor: List<CatalogEntry>,
)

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

    suspend fun findImdb(imdb: String, kind: MediaKind, key: String): CatalogEntry? {
        require(isImdbId(imdb))
        val row = read("/3/find/$imdb", key, mapOf("external_source" to "imdb_id"))
        val results = row.optJSONArray(if (kind == MediaKind.Movie) "movie_results" else "tv_results")
        return results?.objects(4)?.mapNotNull { parseEntry(it, kind)?.takeIf { candidate -> candidate.kind == kind } }
            ?.singleOrNull()
    }

    suspend fun titleCredits(entry: CatalogEntry, key: String): TmdbTitleCredits {
        require(entry.id > 0)
        val credits = read("/3/${entry.kind.resource}/${entry.id}/credits", key)
        validateResponseId(credits, entry.id)
        fun people(field: String, role: String): List<TmdbPersonRef> =
            credits.optJSONArray(field)?.objects(200).orEmpty().filter {
                field != "crew" || it.string("department") in CREW_DEPARTMENTS
            }.mapNotNull { person(it, it.string(role)) }
        val crew = people("crew", "job").sortedBy { crewPriority(it.role) }.distinctBy { it.id }.take(18)
        return TmdbTitleCredits(people("cast", "character").distinctBy { it.id }.take(20), crew)
    }

    suspend fun related(entry: CatalogEntry, key: String, similar: Boolean = false): List<CatalogEntry> {
        require(entry.id > 0)
        val suffix = if (similar) "similar" else "recommendations"
        return read("/3/${entry.kind.resource}/${entry.id}/$suffix", key).optJSONArray("results")
            ?.objects(24)?.mapNotNull { row -> parseEntry(row, entry.kind) }
            .orEmpty().filterNot { it.id == entry.id && it.kind == entry.kind }.distinctBy { it.kind to it.id }
    }

    suspend fun imdbId(entry: CatalogEntry, key: String): String? {
        require(entry.id > 0)
        val data = read("/3/${entry.kind.resource}/${entry.id}/external_ids", key)
        validateResponseId(data, entry.id)
        return data.string("imdb_id")?.takeIf(::isImdbId)
    }

    suspend fun personDetails(ref: TmdbPersonRef, key: String): TmdbPerson {
        require(ref.id > 0)
        val row = read("/3/person/${ref.id}", key, mapOf("append_to_response" to "combined_credits"))
        validateResponseId(row, ref.id)
        val info = person(row, null) ?: throw ProviderFailure(FailureKind.InvalidResponse)
        val credits = row.optJSONObject("combined_credits")
        val cast = credits?.optJSONArray("cast")?.objects(400).orEmpty()
        val crew = credits?.optJSONArray("crew")?.objects(400).orEmpty().filter {
            it.string("job") in PRINCIPAL_CREW
        }
        val ordered = (cast + crew).sortedByDescending {
            it.optDouble("popularity", 0.0).takeIf(Double::isFinite) ?: 0.0
        }.mapNotNull { parseEntry(it) }.distinctBy { it.kind to it.id }.take(24)
        return TmdbPerson(info.copy(portrait = info.portrait ?: ref.portrait), row.string("biography")?.take(10_000),
            row.string("known_for_department")?.take(60), tmdbDate(row.string("birthday")), tmdbDate(row.string("deathday")),
            row.string("place_of_birth")?.take(180), ordered)
    }

    private fun validateResponseId(row: JSONObject, expected: Int) {
        if (row.optInt("id", -1) != expected) throw ProviderFailure(FailureKind.InvalidResponse)
    }

    private fun person(row: JSONObject, role: String?): TmdbPersonRef? {
        if (row.optBoolean("adult", false)) return null
        val id = row.optInt("id", -1).takeIf { it > 0 } ?: return null
        val name = row.string("name")?.take(160) ?: return null
        return TmdbPersonRef(id, name, tmdbImage(row.string("profile_path"), "w342"), role?.take(160))
    }

    private suspend fun list(path: String, key: String, query: Map<String, String> = emptyMap()) =
        read(path, key, query).optJSONArray("results")?.objects()?.mapNotNull(::parseEntry)
            ?.distinctBy { it.kind to it.id } ?: throw ProviderFailure(FailureKind.InvalidResponse)

    suspend fun clipVideos(entry: CatalogEntry, key: String): List<ReelVideo> {
        require(entry.id > 0)
        return parseReelVideos(read("/3/${entry.kind.resource}/${entry.id}/videos", key))
    }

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
            json.optDouble("vote_average", Double.NaN).takeIf { it.isFinite() && it > 0 && it <= 10 },
            tmdbImage(json.string("poster_path"), "w342"), tmdbImage(json.string("backdrop_path"), "w780"))
    }
}

private val CREW_DEPARTMENTS = setOf("Directing", "Writing", "Production", "Camera", "Sound", "Editing", "Art", "Costume & Make-Up", "Visual Effects")
private val PRINCIPAL_CREW = setOf("Director", "Writer", "Screenplay", "Creator", "Executive Producer", "Producer")
private fun crewPriority(role: String?): Int = when (role) {
    "Director", "Creator" -> 0
    "Writer", "Screenplay", "Story" -> 1
    "Producer", "Executive Producer", "Director of Photography", "Original Music Composer", "Editor" -> 2
    else -> 3
}

private fun tmdbDate(value: String?) = value?.let { runCatching { java.time.LocalDate.parse(it) }.getOrNull() }
private fun tmdbImage(path: String?, size: String): String? = path?.takeIf {
    Regex("""/[A-Za-z0-9_-]{1,140}\.(?:jpg|jpeg|png|webp)""", RegexOption.IGNORE_CASE).matches(it)
}?.let { "https://image.tmdb.org/t/p/$size$it" }

internal val CinemaKind.tmdbKind: MediaKind
    get() = if (this == CinemaKind.Movie) MediaKind.Movie else MediaKind.Series

/** Keeps an actual IMDb identity; never substitutes a TMDB ID into Cinemeta or invents a source match. */
internal fun CatalogEntry.asCinemaTitle(imdbId: String): CinemaTitle {
    require(isImdbId(imdbId))
    return CinemaTitle(imdbId, if (kind == MediaKind.Movie) CinemaKind.Movie else CinemaKind.Series,
        title, year.orEmpty(), synopsis.orEmpty(), poster, backdrop, emptyList(), null, null, null)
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
