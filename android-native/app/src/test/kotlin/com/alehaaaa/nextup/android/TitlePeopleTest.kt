package com.alehaaaa.nextup.android

import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToKey
import androidx.compose.ui.test.performScrollToNode
import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.time.LocalDate

private const val primaryTitle = """{"id":11,"name":"Signal Coast","first_air_date":"2025-03-04"}"""
private const val similar = """{"id":12,"name":"Harbor Lights","first_air_date":"2024-01-03","poster_path":"/van.jpg"}"""
private const val knownFor = """{"id":13,"media_type":"movie","title":"Tidal Watch","release_date":"2021-08-03","poster_path":"/mars.png"}"""
private const val cast = """{"id":11,"cast":[{"id":7,"name":"Test Actor","character":"Lead pilot","profile_path":"/portrait.jpg"},{"id":28,"name":"Filtered","adult":true},{"id":7,"name":"Duplicate"}],
    "crew":[{"id":9,"name":"Test Director","department":"Directing","job":"Director"},{"id":18,"name":"Filtered","department":"Unknown","job":"Unverified"}]}"""
private const val person = """{"id":7,"name":"Test Actor","profile_path":"/portrait.jpg","biography":"A biography supplied by TMDB.","birthday":"1990-03-15","place_of_birth":"Seattle","combined_credits":{"cast":[$knownFor],"crew":[]}}"""
private const val noRecommendations = """{"results":[]}"""

private fun metadataTransport(requests: MutableList<HttpCall> = mutableListOf(), omitRecommendations: Boolean = false) =
    ProviderTransport { call ->
        synchronized(requests) { requests += call }
        val payload = when (call.uri.path) {
            "/3/find/tt1234567" -> """{"tv_results":[$primaryTitle],"movie_results":[]}"""
            "/3/find/tt7654321" -> """{"tv_results":[$similar]}"""
            "/3/find/tt7654322" -> """{"movie_results":[$knownFor]}"""
            "/3/tv/11/credits" -> cast
            "/3/tv/11/recommendations" -> if (omitRecommendations) noRecommendations else """{"results":[$primaryTitle,$similar]}"""
            "/3/tv/11/similar" -> """{"results":[$similar]}"""
            "/3/tv/12/external_ids" -> """{"id":12,"imdb_id":"tt7654321"}"""
            "/3/movie/13/external_ids" -> """{"id":13,"imdb_id":"tt7654322"}"""
            "/3/person/7" -> person
            else -> null
        }
        if (payload == null) HttpReply(404, byteArrayOf()) else HttpReply(200, payload.toByteArray())
    }

class TitlePeopleTest {
    @Test fun resolvesOnlyExactTitleKindAndParsesActorCrewAndProfile() = runBlocking {
        val requests = mutableListOf<HttpCall>()
        val client = TmdbClient(metadataTransport(requests))
        val found = client.findImdb("tt1234567", MediaKind.Series, "local-test-token")!!
        assertEquals(11, found.id)
        assertEquals("external_source=imdb_id", requests.first().uri.query)
        assertNull(client.findImdb("tt1234567", MediaKind.Movie, "local-test-token"))
        val credits = client.titleCredits(found, "local-test-token")
        val actor = credits.cast.single()
        assertEquals("Lead pilot", actor.role)
        assertEquals("https://image.tmdb.org/t/p/w342/portrait.jpg", actor.portrait)
        assertEquals("Test Director", credits.crew.single().name)
        val profile = client.personDetails(actor, "local-test-token")
        assertEquals("Seattle", profile.birthplace)
        assertEquals("Tidal Watch", profile.knownFor.single().title)
        assertEquals("append_to_response=combined_credits", requests.last().uri.query)
        assertEquals(34, personAge(profile.birthday!!, LocalDate.parse("2025-03-14")))
    }

    @Test fun linkedDetailsUseCanonicalImdbWithNoInventedTitleOrSelfMatch() = runBlocking {
        val client = TmdbClient(metadataTransport(omitRecommendations = true))
        val token = "local-test-token"
        val found = client.findImdb("tt1234567", MediaKind.Series, token)!!
        assertEquals(emptyList<CatalogEntry>(), client.related(found, token))
        val related = client.related(found, token, similar = true)
        val imdbResolved = loadLinkedTitles(related + related + found, { item ->
            if (item.id == found.id) "tt1234567" else client.imdbId(item, token)
        }, "series-tt1234567")
        val linked = imdbResolved.single()
        assertEquals("series-tt7654321", linked.key)
        assertEquals("Harbor Lights", linked.name)
        assertEquals("https://image.tmdb.org/t/p/w342/van.jpg", linked.poster)
        assertEquals(emptyList<CinemaTitle>(), loadLinkedTitles(related, { "12" }))
    }
}

@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [34], qualifiers = "w390dp-h844dp-port-night-xxhdpi")
class TitlePeopleScreenTest {
    @get:Rule val compose = createAndroidComposeRule<ComponentActivity>()

    @Test fun titleCastAndKnownForOpenAndBackThroughTheStack() {
        val vault = FixtureVault().apply { write(ConnectionSlot.TMDB, "local-test-token") }
        val hub = ProviderHub(vault, metadataTransport(), null, Dispatchers.Main.immediate)
        compose.setContent { NextupAppUi(false, providerOverride = hub, catalogOverride = screenshotCatalog(), showWelcome = false) }
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("heroTitle").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription("Signal Coast details").performClick()
        compose.onNodeWithTag("titleDetailsPage").performScrollToKey("title-people")
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("cast-person-7").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("cast-person-7").performClick()
        compose.onNodeWithTag("personPage").assertExists()
        compose.onNodeWithText("Test Actor").assertExists()
        compose.waitUntil(7_500) { compose.onAllNodesWithText("Known For").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("personPage").performScrollToKey("known-for")
        compose.waitUntil(7_500) { compose.onAllNodesWithTag("linked-title-movie-tt7654322").fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("linked-title-movie-tt7654322").performClick()
        compose.onNodeWithText("TIDAL WATCH").assertExists()
        compose.runOnIdle { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithTag("personPage").assertExists()
        compose.runOnIdle { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithTag("titleDetailsPage").assertExists()
    }
}
