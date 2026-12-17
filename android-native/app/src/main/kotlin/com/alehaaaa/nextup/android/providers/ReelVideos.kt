package com.alehaaaa.nextup.android.providers

import org.json.JSONObject

internal data class ReelVideo(val id: String, val name: String, val type: String, val official: Boolean)
internal fun isYouTubeReelId(id: String) = Regex("[A-Za-z0-9_-]{11}").matches(id)

internal fun parseReelVideos(json: JSONObject): List<ReelVideo> = json.optJSONArray("results")?.objects()
    ?.mapNotNull { item ->
        val id = item.string("key")?.takeIf(::isYouTubeReelId) ?: return@mapNotNull null
        if (item.string("site") != "YouTube") return@mapNotNull null
        ReelVideo(id, item.string("name")?.take(160) ?: return@mapNotNull null,
            item.string("type") ?: return@mapNotNull null, item.optBoolean("official", false))
    }.orEmpty()

private val preferredTypes = listOf("Clip", "Trailer", "Teaser")
private val talking = """(?i)\b(interview|premiere|red carpet|behind[- ]the[- ]scenes|bts|featurette|making of|q&a|press|junket|the cast|cast of|reflects|talks|discuss|explains|reveals|on set|set visit|reaction|react|breakdown|commentary|director|vignette|first look|sneak peek at|panel|comic[- ]con|podcast|spotlight|a look at|exclusive look|conversation|in their words|sit down|sits down|chat|recap|review|honest|bloopers|gag reel)\b""".toRegex()

// Mirrors the actual Swift Reels policy: scenes first, then trailers/teasers;
// do not pass interviews/featurettes off as a scene, even if mistagged by TMDB.
internal fun bestReelVideo(videos: List<ReelVideo>): ReelVideo? =
    videos.filter { it.type in preferredTypes && isYouTubeReelId(it.id) && !talking.containsMatchIn(it.name) }
        .minWithOrNull(compareBy<ReelVideo> { preferredTypes.indexOf(it.type) }.thenByDescending { it.official })

internal fun <T> alternateReelKinds(movies: List<T>, series: List<T>): List<T> = buildList {
    for (i in 0 until maxOf(movies.size, series.size)) {
        movies.getOrNull(i)?.let(::add)
        series.getOrNull(i)?.let(::add)
    }
}
