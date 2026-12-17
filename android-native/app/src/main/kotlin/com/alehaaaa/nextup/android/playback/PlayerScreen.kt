package com.alehaaaa.nextup.android.playback

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Slider
import androidx.compose.material3.TextButton
import androidx.compose.foundation.layout.*
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.alehaaaa.nextup.android.Pill
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

@Composable
internal fun PlayerScreen(
    target: PlaybackTarget,
    tv: Boolean,
    store: ResumeStore,
    factory: PlaybackEngineFactory,
    onProgress: (PlaybackTarget, Long, Long) -> Unit = { _, _, _ -> },
    onExit: () -> Unit,
) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var status by remember(target) { mutableStateOf(PlayerStatus()) }
    val callback by rememberUpdatedState(onProgress)
    val session = remember(target, store, factory) {
        PlaybackSession(target, store, onProgress = { item, position, duration -> callback(item, position, duration) }) { status = it }
    }
    val engine = remember(session) { factory.create(context, session).also(session::bind) }
    var trackMenu by remember(session) { mutableStateOf(false) }
    val tracksFocus = remember { FocusRequester() }
    val exitFocus = remember { FocusRequester() }
    val playFocus = remember { FocusRequester() }
    val rewindFocus = remember { FocusRequester() }
    val forwardFocus = remember { FocusRequester() }
    BackHandler(!trackMenu) { session.close(); onExit() }

    DisposableEffect(session, owner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_PAUSE) session.pauseAndSave()
        }
        owner.lifecycle.addObserver(observer)
        if (!engine.requiresSurface) engine.output(null)
        onDispose {
            owner.lifecycle.removeObserver(observer)
            session.close()
        }
    }
    LaunchedEffect(session) {
        while (isActive) { delay(250); session.tick() }
    }
    LaunchedEffect(tv, status.phase != PlayerPhase.Loading, status.phase == PlayerPhase.Failed) {
        if (tv) {
            withFrameNanos { }
            if (status.phase == PlayerPhase.Loading || status.phase == PlayerPhase.Failed) exitFocus.requestFocus()
            else playFocus.requestFocus()
        }
    }

    val gutter = if (tv) 44.dp else 20.dp
    Box(Modifier.fillMaxSize().background(Color(0xFF0D0C12)).testTag("playerScreen")) {
        if (engine.requiresSurface) AndroidView(
            factory = { viewContext ->
                SurfaceView(viewContext).apply {
                    isFocusable = false
                    isFocusableInTouchMode = false
                    importantForAccessibility = android.view.View.IMPORTANT_FOR_ACCESSIBILITY_NO
                    holder.addCallback(object : SurfaceHolder.Callback {
                        override fun surfaceCreated(holder: SurfaceHolder) { engine.output(holder.surface) }
                        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
                        override fun surfaceDestroyed(holder: SurfaceHolder) {
                            session.pauseAndSave()
                            engine.output(null)
                        }
                    })
                }
            },
            modifier = Modifier.fillMaxSize(),
        )
        Column(Modifier.align(Alignment.TopStart).statusBarsPadding().padding(horizontal = gutter, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Pill("Back", tv, if (tv) Modifier.focusRequester(exitFocus) else Modifier) { session.close(); onExit() }
            Text(listOfNotNull(target.title, target.episodeLabel).joinToString(" · "), color = Color.White)
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth()) {
            status.caption?.let { caption ->
                Text(caption, color = Color.White, textAlign = TextAlign.Center,
                    modifier = Modifier.align(Alignment.CenterHorizontally)
                        .padding(horizontal = gutter, vertical = 10.dp)
                        .background(Color(0xDB000000)).padding(horizontal = 10.dp, vertical = 6.dp)
                        .testTag("playbackCaption"))
            }
            Column(Modifier.fillMaxWidth().background(Color(0xE60D0C12))
                .navigationBarsPadding().padding(horizontal = gutter, vertical = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp)) {
            PlayerTimeline(status, tv, playFocus, session::seekTo, session::seekBy)
            if (status.phase !in listOf(PlayerPhase.Loading, PlayerPhase.Failed) &&
                (status.phase != PlayerPhase.Ended || status.durationMs > 0)
            ) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.align(Alignment.CenterHorizontally)) {
                    if (status.durationMs > 0) Pill("−10 s", tv, if (tv) Modifier.focusRequester(rewindFocus).focusProperties { right = playFocus } else Modifier,
                        label = "Back 10 seconds") { session.seekBy(-10_000) }
                    val label = when (status.phase) {
                        PlayerPhase.Playing -> "Pause"
                        PlayerPhase.Ended -> "Replay"
                        else -> "Resume"
                    }
                    Pill(label, tv, if (tv) Modifier.focusRequester(playFocus).focusProperties {
                        if (status.durationMs > 0) { left = rewindFocus; right = forwardFocus }
                        else if (status.tracks.available.isNotEmpty()) right = tracksFocus
                    } else Modifier,
                        primary = true) { session.toggle() }
                    if (status.durationMs > 0) Pill("+10 s", tv, if (tv) Modifier.focusRequester(forwardFocus).focusProperties {
                        left = playFocus
                        if (status.tracks.available.isNotEmpty()) right = tracksFocus
                    } else Modifier, label = "Forward 10 seconds") { session.seekBy(10_000) }
                    if (tv && status.tracks.available.isNotEmpty()) {
                        Pill("Audio & subtitles", tv, Modifier.focusRequester(tracksFocus)
                            .focusProperties { left = if (status.durationMs > 0) forwardFocus else playFocus }) { trackMenu = true }
                    }
                }
                if (!tv && status.tracks.available.isNotEmpty()) {
                    Pill("Audio & subtitles", false, Modifier.align(Alignment.CenterHorizontally)) { trackMenu = true }
                }
            }
            }
        }
        if (trackMenu) {
            TrackDialog(status.tracks, tv, session::selectTrack) {
                trackMenu = false
                if (tv) tracksFocus.requestFocus()
            }
        }
    }
}

@Composable
private fun PlayerTimeline(
    status: PlayerStatus,
    tv: Boolean,
    playFocus: FocusRequester,
    seekTo: (Long) -> Unit,
    seekBy: (Long) -> Unit,
) {
    val canSeek = status.durationMs > 0 && status.phase !in listOf(PlayerPhase.Loading, PlayerPhase.Failed)
    var scrub by remember { mutableStateOf<Float?>(null) }
    var focused by remember { mutableStateOf(false) }
    val percent = (scrub ?: (status.positionMs.toDouble() / status.durationMs.coerceAtLeast(1)).toFloat())
        .coerceIn(0f, 1f)
    val timeLabel = when {
        status.phase == PlayerPhase.Loading -> "Opening video…"
        status.phase == PlayerPhase.Failed -> "Couldn’t play this video on this device."
        status.durationMs == 0L -> if (status.phase == PlayerPhase.Ended) "Playback ended" else "Timeline unavailable"
        else -> "${elapsed(scrub?.let { (status.durationMs * it.toDouble()).toLong() } ?: status.positionMs)} / ${elapsed(status.durationMs)}"
    }
    fun destination(value: Float) = (status.durationMs * value.coerceIn(0f, 1f).toDouble()).toLong()
    if (canSeek && !tv) {
        Slider(value = percent, onValueChange = { scrub = it }, onValueChangeFinished = {
            scrub?.let { seekTo(destination(it)) }
            scrub = null
        }, modifier = Modifier.fillMaxWidth().testTag("playerTimeline").semantics {
            contentDescription = "Playback timeline"
            stateDescription = timeLabel
        })
    } else if (canSeek) {
        // Only left/right belong to the timeline; Up/Down must still reach other controls.
        Box(Modifier.fillMaxWidth().height(36.dp).testTag("playerTimeline")
            .focusProperties { down = playFocus }
            .onFocusChanged { focused = it.isFocused }
            .onPreviewKeyEvent {
                if (it.type != KeyEventType.KeyDown) false
                else when (it.key) {
                    Key.DirectionLeft -> { seekBy(-10_000); true }
                    Key.DirectionRight -> { seekBy(10_000); true }
                    else -> false
                }
            }.semantics {
                contentDescription = "Playback timeline"
                stateDescription = timeLabel
                progressBarRangeInfo = ProgressBarRangeInfo(percent, 0f..1f)
                setProgress { value -> seekTo(destination(value)); true }
            }.focusable().background(if (focused) Color(0xFF413455) else Color.Transparent)
            .padding(horizontal = 8.dp), contentAlignment = Alignment.Center) {
            LinearProgressIndicator(progress = { percent }, modifier = Modifier.fillMaxWidth()
                .clearAndSetSemantics {})
        }
    }
    Text(timeLabel, color = Color.White, modifier = Modifier.testTag("playbackPosition"))
}

@Composable
private fun TrackDialog(
    tracks: PlayerTracks,
    tv: Boolean,
    select: (TrackKind, Int?) -> Unit,
    dismiss: () -> Unit,
) {
    val close = remember { FocusRequester() }
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text("Audio & subtitles") },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                for (kind in TrackKind.entries) {
                    val options = tracks.available.filter { it.kind == kind }
                    val selected = if (kind == TrackKind.Audio) tracks.audio else tracks.captions
                    if (options.isEmpty()) continue
                    Text(if (kind == TrackKind.Audio) "Audio" else "Subtitles")
                    if (kind == TrackKind.Captions) TrackChoice("Off", selected == null) { select(kind, null) }
                    options.forEachIndexed { order, track ->
                        val name = track.language?.let {
                            java.util.Locale.forLanguageTag(it).getDisplayName().takeIf(String::isNotBlank)
                        }
                        val label = when {
                            name == null -> "Track ${order + 1}"
                            options.count { it.language == track.language } > 1 -> "$name · Track ${order + 1}"
                            else -> name
                        }
                        TrackChoice(label, selected == track.index) { select(kind, track.index) }
                    }
                }
            }
        },
        confirmButton = { TextButton(onClick = dismiss, modifier = if (tv) Modifier.focusRequester(close) else Modifier) { Text("Done") } },
    )
    LaunchedEffect(tv) { if (tv) { withFrameNanos { }; close.requestFocus() } }
}

@Composable
private fun TrackChoice(label: String, chosen: Boolean, select: () -> Unit) {
    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
        .selectable(selected = chosen, onClick = select, role = Role.RadioButton).padding(horizontal = 8.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
        RadioButton(selected = chosen, onClick = null)
        Text(label)
    }
}

private fun elapsed(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1_000
    val hours = seconds / 3600
    val minutes = (seconds / 60) % 60
    val tail = (seconds % 60).toString().padStart(2, '0')
    return if (hours > 0) "$hours:${minutes.toString().padStart(2, '0')}:$tail" else "$minutes:$tail"
}
