package com.alehaaaa.nextup.android

import java.time.Instant

internal data class EpisodeKey(val season: Int, val episode: Int): Comparable<EpisodeKey> {
    override fun compareTo(other: EpisodeKey): Int = compareValuesBy(this, other, EpisodeKey::season, EpisodeKey::episode)
}

internal data class Episode(val key: EpisodeKey, val label: String, val aired: Boolean = true)

internal fun nextEpisode(
    episodes: List<Episode>,
    watched: Set<EpisodeKey>,
    latestCompleted: EpisodeKey?,
    resume: EpisodeKey?,
): Episode? {
    val eligible = episodes.distinctBy { it.key }.filter { it.aired && it.key.season > 0 }.sortedBy { it.key }
    eligible.firstOrNull { it.key == resume && it.key !in watched }?.let { return it }
    return eligible.firstOrNull { it.key !in watched && (latestCompleted == null || it.key > latestCompleted) }
}

internal fun timeRemaining(positionSeconds: Long, durationSeconds: Long): String? {
    if (durationSeconds <= 0 || positionSeconds !in 0 until durationSeconds) return null
    val remaining = durationSeconds - positionSeconds
    val minutes = remaining / 60 + if (remaining % 60 > 0) 1 else 0
    return if (minutes < 60) "${minutes}min left" else "${minutes / 60}h ${minutes % 60}min left"
}

internal enum class TrialState { NotStarted, Active, Expired }
internal fun trialState(verifiedStart: Instant?, verifiedExpiry: Instant?, now: Instant): TrialState = when {
    verifiedStart == null && verifiedExpiry == null -> TrialState.NotStarted
    verifiedStart == null || verifiedExpiry == null -> TrialState.Expired
    verifiedStart.isAfter(now) || !now.isBefore(verifiedExpiry) -> TrialState.Expired
    else -> TrialState.Active
}

internal fun validInviteFormat(raw: String): Boolean = raw.trim().matches(Regex("[A-Z]{5,64}"))


/** The visible season wins over a saved episode in another season. */
internal fun chooseCatalogEpisode(
    episodes: List<com.alehaaaa.nextup.android.providers.CinemaEpisode>,
    season: Int?,
    saved: com.alehaaaa.nextup.android.playback.PlaybackKey?,
): com.alehaaaa.nextup.android.providers.CinemaEpisode? {
    val playable = episodes.filter { it.season == season && !it.upcoming }
    val resume = saved?.takeIf { it.season == season }?.episode
    return playable.firstOrNull { it.number == resume } ?: playable.firstOrNull()
}
