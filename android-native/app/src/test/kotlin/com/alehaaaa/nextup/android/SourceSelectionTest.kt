package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.playback.PlaybackKey
import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class SourceSelectionTest {
    @Test fun playUsesTheVisibleSeasonAndNeverChoosesAnUnairedEpisode() {
        val episodes = listOf(CinemaEpisode(1, 1, "Pilot", null, false),
            CinemaEpisode(2, 1, "Future", null, true), CinemaEpisode(3, 5, "Return", null, false))
        val saved = com.alehaaaa.nextup.android.playback.PlaybackKey("series-tt1234567", 3, 5)
        assertEquals(1, chooseCatalogEpisode(episodes, 1, saved)?.season)
        assertNull(chooseCatalogEpisode(episodes, 2, saved))
        assertEquals(5, chooseCatalogEpisode(episodes, 3, saved)?.number)
    }

    private val movie = SourceQuery("tt99999999", null, null)
    private val episode = SourceQuery("tt99999999", 8, 8)
    private val hash = "ab".repeat(20)
    private val definition = """
        id: torrentio
        display_name: "Torrentio"
        api:
          urls:
            movie: "https://torrentio.strem.fun/stream/movie/{imdb_id}.json"
            series: "https://torrentio.strem.fun/stream/series/{imdb_id}:{season}:{episode}.json"
        response_format:
          type: direct_json
          results_path: "streams"
    """.trimIndent()

    @Test fun exactIdentityAndCredentiallessLookup() = runBlocking {
        assertEquals(episode, SourceQuery.from(PlaybackKey("series-tt99999999", 8, 8)))
        assertNull(SourceQuery.from(PlaybackKey("series-tt99999999")))
        assertNull(SourceQuery.from(PlaybackKey("movie-tt99999999", 8, 8)))
        val client = TitleSources(ProviderTransport {
            assertEquals("https://torrentio.strem.fun/stream/series/tt99999999:8:8.json", it.uri.toString())
            assertEquals("GET", it.method)
            assertNull(it.token)
            assertNull(it.payload)
            HttpReply(200, """{"streams":[{"title":"Test","infoHash":"$hash"}]}""".toByteArray())
        })
        assertEquals(hash, (client.fetch(definition, episode).single() as TitleSource.Magnet).hash)
    }

    @Test fun unrecognizedTemplatesAndResponsesDoNotBecomeRequests() {
        assertEquals("/stream/movie/tt99999999.json", torrentioEndpoint(definition, movie).path)
        assertThrows(ProviderFailure::class.java) {
            torrentioEndpoint(definition.replace("torrentio.strem.fun", "example.com"), movie)
        }
        assertThrows(ProviderFailure::class.java) {
            torrentioEndpoint(definition.replace("  urls:", """  urls:
    movie: "https://example.com/private""""), movie)
        }
        val rows = parseTorrentioStreams(JSONObject("""
            {"streams":[
                {"url":"http://torrentio.strem.fun/sample.mp4"},
                {"url":"https://torrentio.strem.fun@localhost/sample.mp4"},
                {"url":"https://other.example/sample.mp4"},
                {"url":"https://torrentio.strem.fun/sample.mp4","behaviorHints":{"proxyHeaders":{}}},
                {"url":"https://torrentio.strem.fun/sample.mp4","title":"Synthetic direct"},
                {"url":"https://torrentio.strem.fun/sample.mp4","title":"Duplicate"},
                {"externalUrl":"https://torrentio.strem.fun/sample.mp4"},
                {"infoHash":"bad"},
                {"infoHash":"${hash.uppercase()}"},
                {"infoHash":"$hash"}
            ]}
        """.trimIndent()))
        assertEquals(2, rows.size)
        assertTrue(rows[0] is TitleSource.Direct)
        assertEquals(hash, (rows[1] as TitleSource.Magnet).hash)
    }

    @Test fun debridNeverGuessesWrongEpisodeOrAmbiguousMovie() {
        fun file(name: String) = CloudFile(DebridService.RealDebrid, "1", name, name, null)
        val correct = file("Dummy.S08E08.1080p.mkv")
        val unrelated = file("Dummy.S08E07.1080p.mkv")
        val sample = file("Dummy.S08E08.sample.mkv")
        val double = file("Dummy.S08E08-E09.mkv")
        val subtitles = file("Dummy.S08E08.srt")
        assertSame(correct, exactReadyFile(episode, listOf(correct, unrelated, sample, double, subtitles)))
        assertNull(exactReadyFile(episode, listOf(unrelated, sample, double)))
        assertNull(exactReadyFile(episode, listOf(correct, file("Dummy.S08E08.720p.mkv"))))
        assertNull(exactReadyFile(movie, listOf(correct, unrelated)))
        assertSame(correct, exactReadyFile(movie, listOf(correct, sample, subtitles)))
    }
    @Test fun explicitAllDebridSubmissionSendsOneMagnetAndDistinguishesQueue() = runBlocking {
        var requests = 0
        val client = DebridClient(ProviderTransport {
            assertEquals("https://api.alldebrid.com/v4/magnet/upload", it.uri.toString())
            assertEquals("POST", it.method)
            assertEquals("testPersonalKey", it.token)
            assertEquals(form(mapOf("magnets[]" to "magnet:?xt=urn:btih:$hash")), it.payload?.toString(Charsets.UTF_8))
            val ready = requests++ == 0
            HttpReply(200, """{"status":"success","data":{"magnets":[{"id":123,"hash":"$hash","ready":$ready}]}}""".toByteArray())
        })
        try {
            client.addSelectedAllDebrid("testPersonalKey", "magnet:?xl=42")
            fail("Invalid hash accepted")
        } catch (_: IllegalArgumentException) {
            assertEquals(0, requests)
        }
        val ready = client.addSelectedAllDebrid("testPersonalKey", hash)
        assertTrue(ready.ready)
        assertEquals("123", ready.item.id)
        assertFalse(client.addSelectedAllDebrid("testPersonalKey", hash).ready)
        assertEquals(2, requests)
    }

    @Test fun rejectsMismatchedAllDebridAcknowledgment() = runBlocking {
        val unexpected = "c".repeat(40)
        val client = DebridClient(ProviderTransport {
            HttpReply(200, """{"status":"success","data":{"magnets":[{"id":123,"hash":"$unexpected","ready":true}]}}""".toByteArray())
        })
        try {
            client.addSelectedAllDebrid("testPersonalKey", hash)
            fail("Wrong source accepted")
        } catch (e: ProviderFailure) {
            assertEquals(FailureKind.InvalidResponse, e.kind)
        }
    }

    @Test fun queuedSourceCanBeRecheckedByAcknowledgedIdWithoutUploadingAgain() = runBlocking {
        var requests = 0
        val client = DebridClient(ProviderTransport {
            assertEquals("https://api.alldebrid.com/v4.1/magnet/status", it.uri.toString())
            assertEquals("id=123", it.payload?.toString(Charsets.UTF_8))
            val statusCode = if (requests++ == 0) 1 else 4
            HttpReply(200, """{"status":"success","data":{"magnets":[{"id":123,"statusCode":$statusCode}]}}""".toByteArray())
        })
        val acknowledged = CloudItem("123", "Selected source", hash)
        assertFalse(client.submittedAllDebridIsReady("testPersonalKey", acknowledged))
        assertTrue(client.submittedAllDebridIsReady("testPersonalKey", acknowledged))
        assertEquals(2, requests)
    }

}
