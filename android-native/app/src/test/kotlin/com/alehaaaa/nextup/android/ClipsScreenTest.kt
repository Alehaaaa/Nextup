package com.alehaaaa.nextup.android

import androidx.activity.ComponentActivity
import androidx.compose.foundation.layout.Box
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.providers.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ClipsScreenTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test @Config(sdk = [34], qualifiers = "w390dp-h720dp-port-night-xxhdpi")
    fun phoneReplacesActiveEmbedAndOpensRealCatalogTitle() = verify(false)

    @Test @Config(sdk = [34], qualifiers = "w960dp-h540dp-land-television-night-xhdpi")
    fun televisionUsesSinglePageAndItsNextControl() = verify(true)

    private fun verify(tv: Boolean) {
        val catalog = Cinemeta(ProviderTransport {
            val series = it.uri.path.contains("series")
            val title = if (series) "Test Series" else "Test Movie"
            val type = if (series) "series" else "movie"
            val id = if (series) "tt7654321" else "tt1234567"
            val video = if (series) "clipvid0101" else "clipvid0100"
            val row = """{"id":"$id","type":"$type","name":"$title","trailers":[{"source":"$video","type":"Trailer"}]}"""
            reply(if (it.uri.path.startsWith("/meta/")) """{"meta":$row}""" else """{"metas":[$row]}""")
        })
        val hub = ProviderHub(FixtureVault(), ProviderTransport { error("No live metadata") }, null)
        var opened: CinemaTitle? = null
        var saved: CinemaTitle? = null
        compose.setContent {
            MaterialTheme {
                ClipsPage(catalog, tv, 20.dp, hub, onBack = {}, onTitle = { opened = it },
                    isSaved = { false }, toggleSaved = { saved = it },
                    embed = { id, modifier, _, _, status ->
                        LaunchedEffect(id) { status(ReelPlayback.Ready) }
                        Box(modifier.testTag("onlyEmbed-$id"))
                    })
            }
        }
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("onlyEmbed-clipvid0100").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("onlyEmbed-clipvid0101").assertDoesNotExist()
        // The touch and D-pad UIs share the same next action, even when WebView owns player focus.
        fun select(label: String) {
            val node = compose.onNodeWithText(label)
            if (tv) node.performSemanticsAction(SemanticsActions.OnClick) else node.performClick()
        }
        select("Next")
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("onlyEmbed-clipvid0101").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("onlyEmbed-clipvid0100").assertDoesNotExist()
        select("View Series")
        select("Watchlist")
        assertEquals("tt7654321", opened?.id)
        assertEquals(opened, saved)
    }
}
