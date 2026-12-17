package com.alehaaaa.nextup.android

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.onAllNodesWithText
import kotlinx.coroutines.Dispatchers
import com.alehaaaa.nextup.android.providers.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w390dp-h844dp-port-night-xxhdpi")
class ProviderScreenTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun phoneDiscoversConnectedTmdbTitleAndLoadsItsDetails() {
        val vault = FixtureVault().apply { write(ConnectionSlot.TMDB, "fixture-read-token") }
        val hub = ProviderHub(vault, ProviderTransport {
            when (it.uri.path) {
                "/3/trending/all/week" -> reply("""{"results":[{"media_type":"movie","id":9,"title":"Fixture Movie","release_date":"2025-01-02"}]}""")
                "/3/movie/9" -> reply("""{"id":9,"title":"Fixture Movie","overview":"Fixture synopsis comes from the details endpoint.","genres":[{"name":"Drama"}]}""")
                else -> error("Unexpected path")
            }
        }, null, Dispatchers.Main.immediate)
        compose.setContent { NextupAppUi(false, providerOverride = hub, catalogOverride = screenshotCatalog(), showWelcome = false) }
        compose.onNodeWithText("Discover").performClick()
        compose.waitUntil(7_500) { compose.onAllNodesWithText("Use TMDB").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Use TMDB").performClick()
        compose.onNodeWithTag("liveCatalog").assertExists()
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Fixture Movie · 2025").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithText("Fixture Movie · 2025").performClick()
        compose.onNodeWithText("Fixture synopsis comes from the details endpoint.").assertExists()
    }
}
