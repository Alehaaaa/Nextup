package com.alehaaaa.nextup.android

import androidx.activity.ComponentActivity
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import com.alehaaaa.nextup.android.playback.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

private val Signal = PlaybackTarget(PlaybackKey("signal", 2, 5), "Signal Coast", "S2 E5")

internal class MemoryResume : ResumeStore {
    val positions = mutableMapOf<PlaybackKey, Long>()
    val recent = mutableMapOf<String, PlaybackKey>()
    override fun latest(titleId: String) = recent[titleId]
    override fun read(key: PlaybackKey) = positions[key] ?: 0L
    override fun write(key: PlaybackKey, positionMs: Long) {
        positions[key] = positionMs
        if (positionMs > 0) recent[key.titleId] = key
        else if (recent[key.titleId] == key) recent.remove(key.titleId)
    }
}

internal class FakeEngine(private val events: EngineEvents, private val autoResolve: Boolean = true) : PlaybackEngine {
    override val requiresSurface = false
    val seeks = mutableListOf<Long>()
    var position = 0L
    var started = 0
    var paused = 0
    var closed = false
    override fun output(surface: android.view.Surface?) { events.prepared(45_000) }
    override fun seekTo(positionMs: Long) {
        seeks += positionMs
        if (autoResolve) resolve(positionMs)
    }
    fun resolve(actualMs: Long) { position = actualMs; events.seekResolved(actualMs) }
    override fun play() { started++ }
    override fun pause() { paused++ }
    override fun positionMs() = position
    override fun release() { closed = true }
}

class PlaybackSessionTest {
    @Test fun savesExactPositionAndSeeksBeforePlayingWhenReopened() {
        val store = MemoryResume()
        val first = PlaybackSession(Signal, store) {}
        val engine1 = FakeEngine(first)
        first.bind(engine1)
        engine1.output(null)
        engine1.position = 12_345
        first.close()
        assertTrue(engine1.closed)
        assertEquals(12_345L, store.read(Signal.key))
        assertEquals(0L, store.read(PlaybackKey("signal", 2, 6)))

        val second = PlaybackSession(Signal, store) {}
        val engine2 = FakeEngine(second, autoResolve = false)
        second.bind(engine2)
        engine2.output(null)
        assertEquals(listOf(12_345L), engine2.seeks)
        assertEquals(0, engine2.started)
        engine2.resolve(12_345)
        assertEquals(1, engine2.started)
        assertEquals(PlayerPhase.Playing, second.status.phase)
    }

    @Test fun rapidSeekQueuesAndUsesOnlyConfirmedPositions() {
        val store = MemoryResume()
        val session = PlaybackSession(Signal, store) {}
        val engine = FakeEngine(session, autoResolve = false)
        session.bind(engine)
        engine.output(null)
        session.seekBy(10_000)
        session.seekBy(10_000)
        assertEquals(listOf(10_000L), engine.seeks)
        assertEquals(0L, store.read(Signal.key))
        engine.resolve(10_005)
        assertEquals(listOf(10_000L, 20_000L), engine.seeks)
        assertEquals(0L, store.read(Signal.key))
        engine.resolve(20_013)
        assertEquals(20_013L, store.read(Signal.key))
    }

    @Test fun lifecyclePauseAndCompletionHaveDifferentResumeEffects() {
        val store = MemoryResume()
        val session = PlaybackSession(Signal, store) {}
        val engine = FakeEngine(session)
        session.bind(engine)
        engine.output(null)
        engine.position = 19_891
        session.pauseAndSave()
        assertEquals(PlayerPhase.Paused, session.status.phase)
        assertEquals(19_891L, store.read(Signal.key))
        session.toggle()
        session.completed()
        assertEquals(PlayerPhase.Ended, session.status.phase)
        assertEquals(0L, store.read(Signal.key))
        session.close()
        session.seekResolved(45_000)
        assertEquals(0L, store.read(Signal.key))
    }
}

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34])
class PlaybackScreenTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test @Config(qualifiers = "w390dp-h844dp-port-night-xxhdpi")
    fun phonePlayerPersistsAndRestoresPosition() = runFlow(false)

    @Test @Config(qualifiers = "w960dp-h540dp-land-television-night-xhdpi")
    fun televisionPlayerPersistsAndRestoresPosition() = runFlow(true)

    private fun runFlow(tv: Boolean) {
        val engines = mutableListOf<FakeEngine>()
        val store = PreferenceResumeStore(compose.activity)
        val factory = PlaybackEngineFactory { _, events -> FakeEngine(events).also(engines::add) }
        compose.setContent {
            var active by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(true) }
            if (active) PlayerScreen(Signal, tv, store, factory, onExit = { active = false })
            else Pill("Resume playback", tv) { active = true }
        }
        compose.onNodeWithTag("playerScreen").assertExists()
        compose.runOnIdle { engines.last().position = 12_345 }
        compose.onNodeWithText("Back").performSemanticsAction(SemanticsActions.OnClick)
        assertEquals(12_345L, store.read(Signal.key))
        assertEquals(0L, store.read(PlaybackKey("signal", 2, 6)))
        compose.onNodeWithText("Resume playback").performSemanticsAction(SemanticsActions.OnClick)
        compose.runOnIdle {
            assertEquals(2, engines.size)
            assertTrue(engines.first().closed)
            assertEquals(listOf(12_345L), engines.last().seeks)
        }
    }
}
