package com.alehaaaa.nextup.android.playback

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.view.Surface
import android.net.Uri

internal interface PlaybackEngine : PlaybackCommands {
    val requiresSurface: Boolean
    fun output(surface: Surface?)
}

internal fun interface PlaybackEngineFactory {
    fun create(context: Context, events: EngineEvents): PlaybackEngine
}

/** Platform decoder for an explicitly selected local or provider video. */
internal class PlatformMediaEngine(context: Context, private val events: EngineEvents, private val uri: Uri) : PlaybackEngine {
    private val app = context.applicationContext
    private var player: MediaPlayer? = null
    private val languages = TrackLanguagePreferences(app)
    private var tracks = PlayerTracks()
    private var prepared = false
    private var released = false
    override val requiresSurface = true

    override fun output(surface: Surface?) {
        if (released) return
        val current = player
        if (current != null) {
            action { current.setSurface(surface) }
            return
        }
        if (surface == null) return
        action {
            val mp = MediaPlayer().also { player = it }
            mp.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
            mp.setSurface(surface)
            mp.setOnPreparedListener {
                if (released || player !== it) return@setOnPreparedListener
                prepared = true
                action {
                    it.setVideoScalingMode(MediaPlayer.VIDEO_SCALING_MODE_SCALE_TO_FIT)
                    applyPreferredTracks(it)
                    events.prepared(it.duration.toLong())
                }
            }
            mp.setOnTimedTextListener { source, cue ->
                if (!released && player === source && tracks.captions != null) {
                    events.captionChanged(cue?.text)
                }
            }
            mp.setOnInfoListener { source, what, _ ->
                if (what == MediaPlayer.MEDIA_INFO_METADATA_UPDATE && prepared && !released && player === source) {
                    applyPreferredTracks(source)
                }
                false
            }
            mp.setOnSeekCompleteListener {
                if (!released && player === it) events.seekResolved(positionMs())
            }
            mp.setOnCompletionListener { if (!released && player === it) events.completed() }
            mp.setOnErrorListener { _, _, _ -> if (!released) events.failed(); true }
            when (uri.scheme) {
                "content" -> mp.setDataSource(app, uri)
                "https" -> mp.setDataSource(uri.toString())
                else -> throw IllegalArgumentException("Unsupported media scheme")
            }
            mp.prepareAsync()
        }
    }

    override fun seekTo(positionMs: Long) = action { checkNotNull(player).seekTo(positionMs, MediaPlayer.SEEK_CLOSEST) }
    override fun selectTrack(kind: TrackKind, index: Int?) {
        val mp = player?.takeIf { prepared && !released } ?: return
        val selection = index?.let { id ->
            tracks.available.firstOrNull { it.kind == kind && it.index == id } ?: return
        }
        runCatching {
            if (selection != null) mp.selectTrack(selection.index)
            else if (kind == TrackKind.Captions) tracks.captions?.let(mp::deselectTrack)
            publishTracks(mp)
        }.onSuccess {
            val chosen = if (kind == TrackKind.Audio) tracks.audio else tracks.captions
            if (chosen == index) languages.write(kind, selection)
            if (kind == TrackKind.Captions) events.captionChanged(null)
        }
    }

    private fun publishTracks(mp: MediaPlayer) {
        val available = mp.trackInfo.mapIndexedNotNull { index, info ->
            // Android draws only MEDIA_TRACK_TYPE_TIMEDTEXT through our onTimedText callback.
            // Do not list binary or raw subtitle kinds that this player does not render.
            val kind = when (info.trackType) {
                MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO -> TrackKind.Audio
                MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_TIMEDTEXT -> TrackKind.Captions
                else -> return@mapIndexedNotNull null
            }
            PlayerTrack(index, kind, normalizedTrackLanguage(info.language))
        }
        fun selected(kind: TrackKind, type: Int) = mp.getSelectedTrack(type)
            .takeIf { id -> available.any { it.kind == kind && it.index == id } }
        tracks = PlayerTracks(
            available, selected(TrackKind.Audio, MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_AUDIO),
            selected(TrackKind.Captions, MediaPlayer.TrackInfo.MEDIA_TRACK_TYPE_TIMEDTEXT),
        )
        events.tracksChanged(tracks)
    }

    private fun applyPreferredTracks(mp: MediaPlayer) {
        // Decoder-specific track enumeration and selection must not fail otherwise playable video.
        runCatching {
            publishTracks(mp)
            TrackKind.entries.forEach { kind ->
                when (val choice = languages.read(kind)) {
                    TrackLanguagePreferences.Off -> if (kind == TrackKind.Captions) tracks.captions?.let(mp::deselectTrack)
                    null -> Unit
                    else -> preferredTrack(tracks, kind, choice)?.let { track ->
                        val current = if (kind == TrackKind.Audio) tracks.audio else tracks.captions
                        if (current != track.index) mp.selectTrack(track.index)
                    }
                }
            }
            publishTracks(mp)
        }
    }

    override fun play() = action { checkNotNull(player).start() }
    override fun pause() = action { checkNotNull(player).pause() }
    override fun positionMs() = if (prepared && !released) runCatching { player?.currentPosition?.toLong() ?: 0L }.getOrDefault(0) else 0
    override fun release() {
        released = true
        player?.release()
        player = null
    }

    private inline fun action(block: () -> Unit) {
        if (released) return
        try { block() } catch (_: RuntimeException) { events.failed() }
        catch (_: java.io.IOException) { events.failed() }
    }
}

internal class PreferenceResumeStore(context: Context) : ResumeStore {
    private val prefs = context.applicationContext.getSharedPreferences("nextup_playback_resume_v1", Context.MODE_PRIVATE)
    override fun read(key: PlaybackKey): Long = prefs.getLong(key.storageKey, 0)
    override fun latest(titleId: String): PlaybackKey? {
        val token = prefs.getString("latest:$titleId", null) ?: return null
        val parts = token.split(':')
        if (parts.firstOrNull() != titleId) return null
        if (parts.size == 2 && parts[1] == "movie") return PlaybackKey(titleId)
        if (parts.size != 3) return null
        val season = parts[1].removePrefix("s").toIntOrNull() ?: return null
        val episode = parts[2].removePrefix("e").toIntOrNull() ?: return null
        return runCatching { PlaybackKey(titleId, season, episode) }.getOrNull()
    }

    override fun write(key: PlaybackKey, positionMs: Long) {
        val position = positionMs.coerceAtLeast(0)
        val token = "latest:${key.titleId}"
        prefs.edit().putLong(key.storageKey, position).apply {
            if (position > 0) putString(token, key.storageKey)
            else if (prefs.getString(token, null) == key.storageKey) remove(token)
        }.apply()
    }
}

internal class TrackLanguagePreferences(context: Context) {
    private val prefs = context.getSharedPreferences("nextup_playback_languages_v1", Context.MODE_PRIVATE)

    fun read(kind: TrackKind): String? = prefs.getString(kind.name, null)
    fun write(kind: TrackKind, track: PlayerTrack?) {
        prefs.edit().apply {
            when {
                track?.language != null -> putString(kind.name, track.language)
                track != null -> remove(kind.name) // A file-local track index never becomes a global preference.
                kind == TrackKind.Captions -> putString(kind.name, Off)
            }
        }.apply()
    }

    companion object { const val Off = "off" }
}

internal fun normalizedTrackLanguage(value: String?): String? = value?.trim()
    ?.replace('_', '-')?.lowercase(java.util.Locale.ROOT)
    ?.takeIf { it.matches(Regex("[a-z]{2,3}(-[a-z0-9]{2,8})*")) && it !in setOf("und", "zxx", "off") }

internal fun preferredTrack(tracks: PlayerTracks, kind: TrackKind, language: String): PlayerTrack? {
    val candidates = tracks.available.filter { it.kind == kind }
    val current = if (kind == TrackKind.Audio) tracks.audio else tracks.captions
    return candidates.firstOrNull { it.language == language && it.index == current }
        ?: candidates.firstOrNull { it.language == language }
        ?: candidates.firstOrNull { it.language?.substringBefore('-') == language.substringBefore('-') }
}
