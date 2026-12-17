package com.alehaaaa.nextup.android.playback

import com.alehaaaa.nextup.android.providers.CinemaTitle

/** IDs are stable local identities, never provider URLs. */
internal data class PlaybackKey(val titleId: String, val season: Int? = null, val episode: Int? = null) {
    init {
        require(titleId.matches(Regex("[a-z0-9-]+")))
        require((season == null && episode == null) || (season != null && season >= 0 && episode != null && episode > 0))
    }
    val storageKey: String get() = if (season == null) "$titleId:movie" else "$titleId:s$season:e$episode"
}

internal data class PlaybackTarget(
    val key: PlaybackKey,
    val title: String,
    val episodeLabel: String? = null,
    val media: CinemaTitle? = null,
)

internal interface ResumeStore {
    fun latest(titleId: String): PlaybackKey? = null
    fun read(key: PlaybackKey): Long
    fun write(key: PlaybackKey, positionMs: Long)
}

internal enum class TrackKind { Audio, Captions }
internal data class PlayerTrack(val index: Int, val kind: TrackKind, val language: String?)

internal data class PlayerTracks(
    val available: List<PlayerTrack> = emptyList(),
    val audio: Int? = null,
    val captions: Int? = null,
)

internal interface EngineEvents {
    fun tracksChanged(tracks: PlayerTracks) = Unit
    fun captionChanged(text: String?) = Unit
    fun prepared(durationMs: Long)
    fun seekResolved(positionMs: Long)
    fun completed()
    fun failed()
}

internal interface PlaybackCommands {
    fun seekTo(positionMs: Long)
    fun selectTrack(kind: TrackKind, index: Int?) = Unit
    fun play()
    fun pause()
    fun positionMs(): Long
    fun release()
}

internal enum class PlayerPhase { Loading, Playing, Paused, Ended, Failed }
internal data class PlayerStatus(
    val phase: PlayerPhase = PlayerPhase.Loading,
    val positionMs: Long = 0,
    val durationMs: Long = 0,
    val seeking: Boolean = false,
    val tracks: PlayerTracks = PlayerTracks(),
    val caption: String? = null,
)

internal class PlaybackSession(
    val target: PlaybackTarget,
    private val store: ResumeStore,
    private val onProgress: (PlaybackTarget, Long, Long) -> Unit = { _, _, _ -> },
    private val publish: (PlayerStatus) -> Unit,
) : EngineEvents {
    private lateinit var engine: PlaybackCommands
    private var released = false
    private var canAutoplay = true
    private var seekPending = false
    private var queuedSeek: Long? = null
    private var lastSavedMs = store.read(target.key).coerceAtLeast(0)
    var status = PlayerStatus()
        private set

    fun bind(value: PlaybackCommands) { check(!::engine.isInitialized); engine = value }

    override fun prepared(durationMs: Long) {
        if (released || status.phase != PlayerPhase.Loading) return
        val resume = lastSavedMs.takeIf { it < durationMs } ?: 0L
        set(status.copy(durationMs = durationMs.coerceAtLeast(0)))
        if (resume > 0) sendSeek(resume) else ready()
    }

    override fun seekResolved(positionMs: Long) {
        if (released || !seekPending) return
        seekPending = false
        queuedSeek?.let { next ->
            queuedSeek = null
            sendSeek(next)
            return
        }
        set(status.copy(positionMs = positionMs.coerceIn(0, status.durationMs), seeking = false))
        persist(status.positionMs)
        if (status.phase == PlayerPhase.Loading || status.phase == PlayerPhase.Ended ||
            (status.phase == PlayerPhase.Paused && canAutoplay)) ready()
    }

    override fun tracksChanged(tracks: PlayerTracks) {
        if (!released) set(status.copy(tracks = tracks))
    }

    override fun captionChanged(text: String?) {
        if (!released && !seekPending && status.phase !in listOf(PlayerPhase.Ended, PlayerPhase.Failed)) {
            set(status.copy(caption = text?.takeUnless(String::isBlank)))
        }
    }

    fun selectTrack(kind: TrackKind, index: Int?) {
        if (!released && (index == null && kind == TrackKind.Captions ||
                status.tracks.available.any { it.kind == kind && it.index == index })) {
            engine.selectTrack(kind, index)
        }
    }

    fun seekBy(offsetMs: Long) {
        if (released || !::engine.isInitialized || status.durationMs <= 0) return
        val base = queuedSeek ?: if (seekPending) status.positionMs else readPosition()
        seekTo(base + offsetMs)
    }

    fun seekTo(positionMs: Long) {
        if (released || status.durationMs <= 0 || status.phase in listOf(PlayerPhase.Loading, PlayerPhase.Failed)) return
        val destination = positionMs.coerceIn(0, status.durationMs - 1)
        if (seekPending) {
            queuedSeek = destination
            set(status.copy(positionMs = destination))
        } else sendSeek(destination)
    }

    fun toggle() {
        if (released) return
        when (status.phase) {
            PlayerPhase.Playing -> pauseAndSave()
            PlayerPhase.Paused -> {
                canAutoplay = true
                if (!seekPending) ready()
            }
            PlayerPhase.Ended -> if (status.durationMs > 0) { canAutoplay = true; sendSeek(0) }
            else -> Unit
        }
    }

    fun pauseAndSave() {
        canAutoplay = false
        if (released || status.phase != PlayerPhase.Playing) return
        engine.pause()
        if (status.phase == PlayerPhase.Failed) return
        if (!seekPending) {
            val position = readPosition()
            set(status.copy(phase = PlayerPhase.Paused, positionMs = position))
            persist(position)
        } else set(status.copy(phase = PlayerPhase.Paused))
    }

    fun tick() {
        if (released || seekPending || status.phase != PlayerPhase.Playing) return
        val position = readPosition()
        set(status.copy(positionMs = position))
        if (kotlin.math.abs(position - lastSavedMs) >= 2_000) persist(position)
    }

    override fun completed() {
        if (released || status.phase != PlayerPhase.Playing || seekPending) return
        persist(0, emit = false)
        val duration = status.durationMs
        set(status.copy(phase = PlayerPhase.Ended, positionMs = duration, caption = null))
        if (duration > 0) onProgress(target, duration, duration)
    }

    override fun failed() {
        if (released) return
        seekPending = false
        queuedSeek = null
        set(status.copy(phase = PlayerPhase.Failed, seeking = false, caption = null))
    }

    fun close() {
        if (released) return
        if (status.phase == PlayerPhase.Playing) pauseAndSave()
        else if (status.phase == PlayerPhase.Paused && !seekPending) persist(readPosition())
        released = true
        if (::engine.isInitialized) engine.release()
    }

    private fun sendSeek(positionMs: Long) {
        seekPending = true
        set(status.copy(positionMs = positionMs, seeking = true, caption = null))
        engine.seekTo(positionMs)
    }

    private fun ready() {
        set(status.copy(phase = if (canAutoplay) PlayerPhase.Playing else PlayerPhase.Paused))
        if (canAutoplay) engine.play()
    }

    private fun readPosition() = engine.positionMs().coerceIn(0, status.durationMs)
    private fun persist(position: Long, emit: Boolean = true) {
        if (status.durationMs == 0L || position == lastSavedMs) return
        store.write(target.key, position)
        lastSavedMs = position
        if (emit) onProgress(target, position, status.durationMs)
    }

    private fun set(value: PlayerStatus) {
        if (value == status) return
        status = value
        publish(value)
    }
}
