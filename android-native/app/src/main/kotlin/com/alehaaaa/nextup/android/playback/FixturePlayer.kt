package com.alehaaaa.nextup.android.playback

import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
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
internal fun FixturePlayer(
    target: PlaybackTarget,
    tv: Boolean,
    store: ResumeStore,
    factory: FixtureEngineFactory,
    onExit: () -> Unit,
) {
    val context = LocalContext.current
    val owner = LocalLifecycleOwner.current
    var status by remember(target) { mutableStateOf(PlayerStatus()) }
    val session = remember(target, store, factory) { PlaybackSession(target, store) { status = it } }
    val engine = remember(session) { factory.create(context, session).also(session::bind) }
    val exitFocus = remember { FocusRequester() }
    val playFocus = remember { FocusRequester() }
    val rewindFocus = remember { FocusRequester() }
    val forwardFocus = remember { FocusRequester() }
    BackHandler { session.close(); onExit() }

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
    Box(Modifier.fillMaxSize().background(Color(0xFF0D0C12)).testTag("fixturePlayer")) {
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
            Text("Offline playback test", color = Color(0xFFD8CFEA))
        }
        Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().background(Color(0xE60D0C12))
            .navigationBarsPadding().padding(horizontal = gutter, vertical = 16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            val percent = if (status.durationMs > 0) status.positionMs.toFloat() / status.durationMs else 0f
            LinearProgressIndicator(progress = { percent.coerceIn(0f, 1f) }, modifier = Modifier.fillMaxWidth())
            Text(
                when {
                    status.phase == PlayerPhase.Loading -> "Opening the test clip…"
                    status.phase == PlayerPhase.Failed -> "Could not play the test clip on this device."
                    else -> "${elapsed(status.positionMs)} / ${elapsed(status.durationMs)}"
                }, color = Color.White, modifier = Modifier.testTag("fixturePosition"),
            )
            if (status.phase !in listOf(PlayerPhase.Loading, PlayerPhase.Failed)) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.align(Alignment.CenterHorizontally)) {
                    Pill("−10 s", tv, if (tv) Modifier.focusRequester(rewindFocus).focusProperties { right = playFocus } else Modifier,
                        label = "Back 10 seconds") { session.seekBy(-10_000) }
                    val label = when (status.phase) {
                        PlayerPhase.Playing -> "Pause"
                        PlayerPhase.Ended -> "Replay"
                        else -> "Resume"
                    }
                    Pill(label, tv, if (tv) Modifier.focusRequester(playFocus).focusProperties { left = rewindFocus; right = forwardFocus } else Modifier,
                        primary = true) { session.toggle() }
                    Pill("+10 s", tv, if (tv) Modifier.focusRequester(forwardFocus).focusProperties { left = playFocus } else Modifier,
                        label = "Forward 10 seconds") { session.seekBy(10_000) }
                }
            }
        }
    }
}

private fun elapsed(ms: Long): String {
    val seconds = ms.coerceAtLeast(0) / 1_000
    return "${seconds / 60}:${(seconds % 60).toString().padStart(2, '0')}"
}
