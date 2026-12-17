package com.alehaaaa.nextup.android

import androidx.activity.ComponentActivity
import android.graphics.Canvas
import android.view.View

import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.unit.dp
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import android.graphics.Bitmap
import java.io.File
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34])
class ScreenshotTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()
    @Test @Config(qualifiers = "w390dp-h844dp-port-night-xxhdpi")
    fun phone() {
        compose.setContent { NextupAppUi(false, catalogOverride = screenshotCatalog(), showWelcome = false) }
        awaitCatalog()
        compose.onNodeWithText("Nextup").assertDoesNotExist()
        verifyRatingsOrder()
        val playHeight = playBounds().let { it.bottom - it.top }
        val titleTop = compose.onNodeWithTag("heroTitle").getUnclippedBoundsInRoot().top
        capture("Nextup-Android-Phone-Home.png")
        compose.onNodeWithContentDescription("Signal Coast details").performClick()
        compose.waitUntil(7_500) { compose.onAllNodesWithText("Season 2").fetchSemanticsNodes().isNotEmpty() }
        verifyDetails(playHeight, titleTop)
        verifyHeaderGeometry(390f, inline = false, details = true)
        capture("Nextup-Android-Phone-Details.png")
    }

    @Test @Config(qualifiers = "w960dp-h540dp-land-television-night-xhdpi")
    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    fun television() {
        compose.setContent { NextupAppUi(true, catalogOverride = screenshotCatalog(), showWelcome = false) }
        awaitCatalog()
        verifyRatingsOrder()
        val playHeight = playBounds().let { it.bottom - it.top }
        val titleTop = compose.onNodeWithTag("heroTitle").getUnclippedBoundsInRoot().top
        verifyHeaderGeometry(960f, inline = true, details = false)
        assertTrue("TV Spotlight title should sit lower than the navigation", titleTop >= 106.dp)
        capture("Nextup-Android-TV-Home.png")
        val info = compose.onNodeWithContentDescription("Signal Coast details")
        info.performSemanticsAction(SemanticsActions.RequestFocus)
        info.assertIsFocused()
        compose.onRoot().performKeyInput { pressKey(Key.DirectionCenter) }
        compose.onNodeWithText("Episodes").assertExists()
        compose.waitUntil(7_500) { compose.onAllNodesWithText("Season 2").fetchSemanticsNodes().isNotEmpty() }
        verifyDetails(playHeight, titleTop)
        verifyHeaderGeometry(960f, inline = true, details = true)
        capture("Nextup-Android-TV-Details.png")
    }

    @Test @Config(qualifiers = "w960dp-h540dp-land-television-night-xhdpi")
    @OptIn(androidx.compose.ui.test.ExperimentalTestApi::class)
    fun televisionNavigation() {
        compose.setContent { NextupAppUi(true, catalogOverride = screenshotCatalog(), showWelcome = false) }
        awaitCatalog()
        val dots = compose.onNodeWithTag("spotlightDots")
        val bounds = dots.getUnclippedBoundsInRoot()
        assertEquals(480f, (bounds.left.value + bounds.right.value) / 2f, 1f)
        compose.onNodeWithContentDescription("Previous Spotlight title").assertDoesNotExist()
        compose.onNodeWithContentDescription("Next Spotlight title").assertDoesNotExist()
        compose.onNodeWithText("Trial").assertDoesNotExist()

        fun dpad(key: Key) { compose.onRoot().performKeyInput { pressKey(key) } }
        androidx.test.platform.app.InstrumentationRegistry.getInstrumentation().setInTouchMode(false)
        dpad(Key.Tab) // Match a TV's keyboard input mode before requesting focus.
        val play = compose.onNodeWithContentDescription("Play")
        play.performSemanticsAction(SemanticsActions.RequestFocus)
        play.assertIsFocused()
        dpad(Key.DirectionLeft)
        compose.onNodeWithContentDescription("Spotlight title 4 of 4").assertExists()
        play.assertIsFocused()
        dpad(Key.DirectionRight)
        compose.onNodeWithContentDescription("Add to watchlist").assertIsFocused()
        compose.onNodeWithContentDescription("Spotlight title 4 of 4").assertExists()
        dpad(Key.DirectionRight)
        compose.onNodeWithContentDescription("The River Road details").assertIsFocused()
        dpad(Key.DirectionRight)
        compose.onNodeWithContentDescription("Spotlight title 1 of 4").assertExists()
        compose.onNodeWithContentDescription("Signal Coast details").assertIsFocused()
        dpad(Key.DirectionLeft)
        compose.onNodeWithContentDescription("Add to watchlist").assertIsFocused()

        val search = compose.onNodeWithContentDescription("Search")
        val settings = compose.onNodeWithContentDescription("Settings")
        assertTrue("Standalone Search is the rightmost control",
            search.getUnclippedBoundsInRoot().left > settings.getUnclippedBoundsInRoot().right)
        compose.onNodeWithText("Search").assertDoesNotExist()
        search.performSemanticsAction(SemanticsActions.RequestFocus)
        search.assertIsFocused()
        dpad(Key.DirectionCenter)
        compose.onNodeWithTag("route-Search").assertExists()
        settings.performSemanticsAction(SemanticsActions.RequestFocus)
        settings.assertIsFocused()
        dpad(Key.DirectionCenter)
        compose.onNodeWithTag("route-Settings").assertExists()
        compose.onNodeWithText("Sources & Filters").assertExists()
        capture("Nextup-Android-TV-Settings.png")
    }

    private fun awaitCatalog() {
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("heroTitle").fetchSemanticsNodes().isNotEmpty() }
    }

    @Test @Config(qualifiers = "w390dp-h844dp-port-night-xxhdpi")
    fun phoneToolbarPinnableClipsAndGroupedSettings() {
        compose.setContent { NextupAppUi(false, catalogOverride = screenshotCatalog(), showWelcome = false) }
        awaitCatalog()
        val clips = compose.onNodeWithContentDescription("Clips")
        val gear = compose.onNodeWithContentDescription("Settings")
        assertTrue("Clips sits immediately left of the Settings gear", clips.getUnclippedBoundsInRoot().right < gear.getUnclippedBoundsInRoot().left)
        gear.performClick()
        compose.onNodeWithText("Sources & Filters").assertExists()
        capture("Nextup-Android-Phone-Settings.png")
        compose.onNodeWithText("Home Rows, Title Details").performClick()
        compose.onNodeWithText("Pin Clips").performScrollTo().performClick()
        compose.onNodeWithContentDescription("Back").performClick()
        compose.onNodeWithContentDescription("Back").performClick()
        clips.assertDoesNotExist()
    }

    @Test @Config(qualifiers = "w390dp-h620dp-port-night-xxhdpi")
    fun phoneEndOfDiscoverClearsBottomNavigation() {
        compose.setContent { NextupAppUi(false, catalogOverride = screenshotCatalog(), showWelcome = false) }
        awaitCatalog()
        compose.onNodeWithText("Discover").performClick()
        compose.waitUntil(7_500) { compose.onAllNodesWithText("The River Road").fetchSemanticsNodes().isNotEmpty() }
        val list = compose.onNodeWithTag("route-Discover")
        val bar = compose.onNodeWithTag("bottomNavigation")
        assertTrue("The scroll viewport must not extend behind the bottom bar",
            list.getUnclippedBoundsInRoot().bottom <= bar.getUnclippedBoundsInRoot().top)
        list.performScrollToIndex(2)
        assertTrue("The last rail must scroll above the bar",
            compose.onNodeWithText("Night Crossing").getUnclippedBoundsInRoot().bottom <= bar.getUnclippedBoundsInRoot().top)
    }

    @Test @Config(qualifiers = "w390dp-h620dp-port-night-xxhdpi")
    fun phoneWelcomeKeepsPrimaryActionAvailableAndInviteOptional() {
        val hub = com.alehaaaa.nextup.android.providers.ProviderHub(
            FixtureVault(),
            com.alehaaaa.nextup.android.providers.ProviderTransport { error("No live activation should happen") },
            java.net.URI("https://example.test"),
        )
        compose.setContent { NextupAppUi(false, providerOverride = hub, catalogOverride = screenshotCatalog(), showWelcome = true) }
        compose.onNodeWithTag("trialWelcome").assertExists()
        compose.onNodeWithTag("trialInvite").assertDoesNotExist()
        val primary = compose.onNodeWithTag("welcomeStart")
        primary.assertExists()
        capture("Nextup-Android-Phone-Welcome.png")
        compose.onNodeWithText("Redeem Invite").performScrollTo().performClick()
        compose.onNodeWithTag("trialInvite").assertExists()
        primary.performClick()
        compose.onNodeWithTag("trialWelcome").assertDoesNotExist()
    }

    @Test @Config(qualifiers = "w960dp-h540dp-land-television-night-xhdpi")
    fun televisionWelcomeCanBeSkippedWithoutAnAccount() {
        compose.setContent { NextupAppUi(true, catalogOverride = screenshotCatalog(), showWelcome = true) }
        compose.onNodeWithText("Welcome to Nextup").assertExists()
        compose.onNodeWithTag("welcomeStart").assertExists()
        capture("Nextup-Android-TV-Welcome.png")
        compose.onNodeWithTag("welcomeStart").performSemanticsAction(SemanticsActions.OnClick)
        compose.onNodeWithTag("trialWelcome").assertDoesNotExist()
    }

    private fun playBounds() = compose.onNodeWithContentDescription("Play").getUnclippedBoundsInRoot()

    private fun verifyRatingsOrder() {
        val row = compose.onNodeWithTag("heroRatings").getUnclippedBoundsInRoot()
        val synopsis = compose.onNodeWithTag("heroSynopsis").getUnclippedBoundsInRoot()
        compose.onNodeWithContentDescription("IMDb: 8.3").assertExists()
        assertTrue("Ratings must sit above the synopsis", row.bottom < synopsis.top)
        assertTrue("Synopsis must sit above the actions", synopsis.bottom < playBounds().top)
    }

    private fun verifyDetails(homePlayHeight: androidx.compose.ui.unit.Dp, homeTitleTop: androidx.compose.ui.unit.Dp) {
        verifyRatingsOrder()
        val play = playBounds()
        val title = compose.onNodeWithTag("heroTitle").getUnclippedBoundsInRoot()
        assertTrue("Details title should move up to make room for episodes: Home $homeTitleTop, Details ${title.top}", homeTitleTop - title.top >= 12.dp)
        assertEquals("Play must not resize between Home and Details", homePlayHeight.value, (play.bottom - play.top).value, 1f)
        val episodes = compose.onNodeWithText("Episodes").getUnclippedBoundsInRoot()
        val gap = episodes.top - play.bottom
        assertTrue("Episodes must follow Play tightly; gap was $gap", gap in 0.dp..30.dp)
    }

    private fun verifyHeaderGeometry(width: Float, inline: Boolean, details: Boolean) {
        val title = compose.onNodeWithTag("heroTitle").getUnclippedBoundsInRoot()
        val genres = compose.onNodeWithTag("heroGenres").getUnclippedBoundsInRoot()
        val certification = compose.onNodeWithTag("heroCertification").getUnclippedBoundsInRoot()
        if (inline) {
            val artwork = compose.onNodeWithTag("tvBackdrop").getUnclippedBoundsInRoot()
            assertEquals("TV title aligns to the left content gutter", 44f, title.left.value, 1f)
            assertEquals("TV title is vertically centered on the backdrop",
                (artwork.top.value + artwork.bottom.value) / 2,
                (title.top.value + title.bottom.value) / 2, 1f)
            assertEquals("Genres share the certification row",
                (certification.top.value + certification.bottom.value) / 2,
                (genres.top.value + genres.bottom.value) / 2, 1f)
        } else {
            assertEquals("Phone title stays centered", width / 2, (title.left.value + title.right.value) / 2, 1f)
            assertTrue("Phone keeps a tight two-line metadata block", genres.top - certification.bottom in 0.dp..4.dp)
        }
        if (details) {
            val back = compose.onNodeWithContentDescription("Back").getUnclippedBoundsInRoot()
            val chevron = compose.onNodeWithTag("backChevron", useUnmergedTree = true).getUnclippedBoundsInRoot()
            assertTrue("Back clears the title", back.bottom + 10.dp <= title.top)
            assertEquals("Chevron is horizontally centered",
                back.left.value + back.right.value, chevron.left.value + chevron.right.value, 1f)
            assertEquals("Chevron is vertically centered",
                back.top.value + back.bottom.value, chevron.top.value + chevron.bottom.value, 1f)
        }
    }

    private fun capture(file: String) {
        compose.waitForIdle()
        compose.onRoot().assertExists()
        val bitmap = compose.runOnIdle {
            val content = compose.activity.findViewById<View>(android.R.id.content)
            Bitmap.createBitmap(content.width, content.height, Bitmap.Config.ARGB_8888).also {
                content.draw(Canvas(it))
            }
        }
        val dir = File(checkNotNull(System.getProperty("nextup.captureDir")))
        dir.mkdirs()
        File(dir, file).outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
