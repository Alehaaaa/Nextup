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
                    events.prepared(it.duration.toLong())
                }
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
