package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

internal fun screenshotCatalog() = Cinemeta(ProviderTransport { call ->
    val media = if (call.uri.path.contains("series")) "series" else "movie"
    fun entry(id: String, name: String) = """{"id":"$id","type":"$media","name":"$name","releaseInfo":"2025","description":"An actual synopsis supplied by the catalog.", "genres":["Drama","Thriller"],"certification":"16+","imdbRating":"8.3","runtime":"53 min"}"""
    reply(when {
        call.uri.path.startsWith("/meta/") -> """{"meta":""" + entry("tt1234567", "Signal Coast").dropLast(1) +
            ""","videos":[{"season":2,"episode":5,"title":"Episode 5"},{"season":2,"episode":6,"title":"Episode 6"}]}}"""
        media == "series" -> """{"metas":[${entry("tt1234567","Signal Coast")},${entry("tt1234568","Night Crossing")}]}"""
        else -> """{"metas":[${entry("tt2234567","Low Orbit")},${entry("tt2234568","The River Road")}]}"""
    })
})

class CinemetaTest {
    @Test fun clipsUseValidatedVideoIdsAndDeduplicate() {
        val data = org.json.JSONObject("""{"trailers":[{"source":"7W1m5ER3I1Y","type":"Trailer"},{"source":"javascript:bad"}],"trailerStreams":[{"ytId":"7W1m5ER3I1Y"},{"ytId":"tFMo3UJ4B4g"}]}""")
        assertEquals(listOf("7W1m5ER3I1Y", "tFMo3UJ4B4g"), parseCinemaClips(data).map { it.id })
    }

    @Test fun noKeySearchEncodesPathAndRejectsBadIdsAndArtwork() = runBlocking {
        val call = arrayOfNulls<HttpCall>(1)
        val client = Cinemeta(ProviderTransport {
            call[0] = it
            reply("""{"metas":[{"id":"tt2543164","type":"movie","name":"Arrival","poster":"http://192.168.1.1/unsafe"},{"id":"fake","name":"Reject this"}]}""")
        })
        val result = client.catalog(CinemaKind.Movie, "some / title & more")
        assertEquals(listOf("Arrival"), result.map { it.name })
        assertNull(result.single().poster)
        assertNull(call[0]?.token)
        assertEquals("/catalog/movie/top/search=some%20%2F%20title%20%26%20more.json", call[0]?.uri?.rawPath)
    }

    @Test fun episodesUseRealNumbersAndDeduplicate() = runBlocking {
        val client = screenshotCatalog()
        val title = client.catalog(CinemaKind.Series).first()
        assertEquals("Signal Coast", title.name)
        assertEquals(listOf(2 to 5, 2 to 6), client.details(title).episodes.map { it.season to it.number })
    }
}
