package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.net.URI
import java.time.Instant

internal fun reply(json: String, status: Int = 200) = HttpReply(status, json.toByteArray())
internal class FixtureVault : ConnectionVault {
    val items = mutableMapOf<ConnectionSlot, String>()
    override fun read(slot: ConnectionSlot) = items[slot]
    override fun write(slot: ConnectionSlot, value: String?) { if (value == null) items.remove(slot) else items[slot] = value }
}

class ProviderContractsTest {
    @Test fun shortTrialCodeReachesTheSharedWorker() = runBlocking {
        var received: String? = null
        val gateway = ReceiptGateway(java.net.URI("https://example.test"), ProviderTransport { call ->
            received = org.json.JSONObject(call.payload!!.decodeToString()).getString("code")
            reply("""{"token":"synthetic_receipt_token_1234","expiresAt":2000000000}""")
        })
        gateway.activate("  ABCDE  ")
        org.junit.Assert.assertEquals("ABCDE", received)
    }

    @Test fun tmdbReadsMovieAndTvUsingBearerAndKeepsTitleKind() = runBlocking {
        val calls = mutableListOf<HttpCall>()
        val client = TmdbClient(ProviderTransport {
            calls.add(it)
            when (it.uri.path) {
                "/3/search/multi" -> reply("""{"results":[{"media_type":"tv","id":9,"name":"Signal","first_air_date":"2025-01-02"},{"media_type":"movie","id":9,"title":"Other"},{"media_type":"person","id":10,"name":"Unused"},{"media_type":"movie","id":11,"title":"Adult","adult":true}]}""")
                "/3/tv/9" -> reply("""{"id":9,"name":"Signal","external_ids":{"imdb_id":"tt1234567"},"genres":[{"name":"Drama"}],"seasons":[{"season_number":2}]}""")
                "/3/tv/9/season/2" -> reply("""{"episodes":[{"episode_number":5,"name":"Arrival","air_date":"2025-01-05"}]}""")
                else -> error("Unexpected path")
            }
        })
        val entries = client.search(" A&B + C ", "fixture-read-token")
        assertEquals(listOf(MediaKind.Series, MediaKind.Movie), entries.map { it.kind })
        assertEquals("2025", entries.first().year)
        assertEquals("tt1234567", client.details(entries.first(), "fixture-read-token").imdbId)
        assertEquals(5, client.episodes(9, 2, "fixture-read-token").single().number)
        assertTrue(calls.first().uri.rawQuery.contains("query=A%26B+%2B+C"))
        assertTrue(calls.all { it.uri.host == TMDB_HOST && it.token == "fixture-read-token" })
        assertTrue(calls.none { it.uri.toString().contains("fixture-read-token") || it.toString().contains("fixture-read-token") })
    }

    @Test fun omdbUsesExactImdbIdAndOptInKey() = runBlocking {
        val client = OmdbClient(ProviderTransport {
            assertEquals(OMDB_HOST, it.uri.host)
            assertEquals("i=tt1234567&apikey=fixture-omdb", it.uri.rawQuery)
            assertNull(it.token)
            assertFalse(it.toString().contains("fixture-omdb"))
            reply("""{"Response":"True","imdbID":"tt1234567","Ratings":[{"Source":"Internet Movie Database","Value":"8.0/10"},{"Source":"Rotten Tomatoes","Value":"90%"},{"Source":"Unexpected","Value":"90%"}]}""")
        })
        assertEquals(listOf(ScoreValue("IMDb", "8.0/10"), ScoreValue("Rotten Tomatoes", "90%")),
            client.ratings("tt1234567", "fixture-omdb"))
    }

    @Test fun eachDebridUsesItsOwnAccountAndReadyLibraryEndpoints() = runBlocking {
        val fake = ProviderTransport { call ->
            assertEquals("fixture-auth", call.token)
            assertNull(call.uri.query?.substringBefore("=")?.takeIf { it == "apikey" })
            when (call.uri.host to call.uri.path) {
                "api.alldebrid.com" to "/v4/user" -> reply("""{"status":"success","data":{"user":{"isPremium":true,"premiumUntil":1900000000}}}""")
                "api.alldebrid.com" to "/v4.1/magnet/status" -> {
                    assertEquals("POST", call.method)
                    assertEquals("status=ready", call.payload!!.toString(Charsets.UTF_8))
                    reply("""{"status":"success","data":{"magnets":[{"id":3,"filename":"Local AD asset"}]}}""")
                }
                "api.real-debrid.com" to "/rest/1.0/user" -> reply("""{"username":"fake","type":"premium","expiration":"2030-01-01T00:00:00Z"}""")
                "api.real-debrid.com" to "/rest/1.0/torrents" -> reply("""[{"id":"rd3","filename":"Local RD asset","status":"downloaded"},{"id":"rd4","filename":"Not ready","status":"downloading"}]""")
                "api.torbox.app" to "/v1/api/user/me" -> reply("""{"success":true,"data":{"plan":1}}""")
                "api.torbox.app" to "/v1/api/torrents/mylist" -> reply("""{"success":true,"data":[{"id":4,"name":"Local TB asset","download_finished":true},{"id":6,"name":"Not ready","download_finished":false}]}""")
                else -> error("Unexpected route")
            }
        }
        val client = DebridClient(fake)
        for ((service, expected) in listOf(DebridService.AllDebrid to "3", DebridService.RealDebrid to "rd3", DebridService.TorBox to "4")) {
            assertEquals(true, client.account(service, "fixture-auth").premium)
            assertEquals(expected, client.readyLibrary(service, "fixture-auth").single().id)
        }
    }

    @Test fun deferredResolutionUsesOnlyTheChosenProviderAndRejectsUnsafeUrls() = runBlocking {
        val client = DebridClient(ProviderTransport {
            when (it.uri.host) {
                "api.torbox.app" -> {
                    assertEquals("/v1/api/torrents/requestdl", it.uri.path)
                    assertTrue(it.uri.rawQuery.contains("token=fake-torbox"))
                    assertNull(it.token)
                    reply("""{"success":true,"data":"https://files.example.org/stream"}""")
                }
                "api.real-debrid.com" -> {
                    assertEquals("/rest/1.0/unrestrict/link", it.uri.path)
                    assertEquals("POST", it.method)
                    assertTrue(it.payload!!.toString(Charsets.UTF_8).startsWith("link=https%3A"))
                    reply("""{"download":"http://192.168.0.1/stream"}""")
                }
                else -> error("Unexpected route")
            }
        })
        assertEquals("files.example.org", client.torBoxDownload("fake-torbox", 5, 0).host)
        val rejected = runCatching { client.resolveExistingLink(DebridService.RealDebrid, "fixture-auth", URI("https://files.example.org/asset")) }.exceptionOrNull() as ProviderFailure
        assertEquals(FailureKind.InvalidResponse, rejected.kind)
    }

    @Test fun readyAssetsResolveUsingExactFileIdentityWithoutAddingTorrents() = runBlocking {
        val client = DebridClient(ProviderTransport {
            when (it.uri.path) {
                "/v4/magnet/files" -> {
                    assertEquals("id%5B%5D=3", it.payload!!.toString(Charsets.UTF_8))
                    reply("""{"status":"success","data":{"magnets":[{"id":3,"files":[{"n":"Season","e":[{"n":"Episode 5.mp4","s":100,"l":"https://files.example.org/ad5"}]}]}]}}""")
                }
                "/rest/1.0/torrents/info/rd3" -> reply("""{"id":"rd3","status":"downloaded","files":[{"id":5,"path":"/e5.mp4","selected":1},{"id":4,"path":"/e4.mp4","selected":1}],"links":["https://files.example.org/rd4","https://files.example.org/rd5"]}""")
                "/v1/api/torrents/mylist" -> reply("""{"success":true,"data":{"id":4,"download_finished":true,"files":[{"id":5,"name":"e5.mp4"}]}}""")
                "/v4/link/unlock" -> {
                    assertTrue(it.payload!!.toString(Charsets.UTF_8).endsWith("ad5"))
                    reply("""{"status":"success","data":{"link":"https://cdn.example.org/ad5"}}""")
                }
                "/rest/1.0/unrestrict/link" -> {
                    assertTrue(it.payload!!.toString(Charsets.UTF_8).endsWith("rd5"))
                    reply("""{"download":"https://cdn.example.org/rd5"}""")
                }
                "/v1/api/torrents/requestdl" -> {
                    assertTrue(it.uri.rawQuery.contains("torrent_id=4&file_id=5"))
                    assertTrue(it.uri.rawQuery.contains("redirect=false"))
                    reply("""{"success":true,"data":"https://cdn.example.org/tb5"}""")
                }
                else -> error("Unexpected route")
            }
        })
        val ad = client.files(DebridService.AllDebrid, "fixture-auth", CloudItem("3", "AD")).single()
        assertEquals("Season/Episode 5.mp4", ad.name)
        assertEquals("/ad5", client.resolveFile("fixture-auth", ad).path)
        val rd = client.files(DebridService.RealDebrid, "fixture-auth", CloudItem("rd3", "RD")).last()
        assertEquals("5", rd.fileId)
        assertEquals("/rd5", client.resolveFile("fixture-auth", rd).path)
        val tb = client.files(DebridService.TorBox, "fixture-auth", CloudItem("4", "TB")).single()
        assertEquals("/tb5", client.resolveFile("fixture-auth", tb).path)
        assertFalse(rd.toString().contains("files.example.org"))
    }

    @Test fun trialPersistsOnlyOpaqueReceiptAndClearsOnServerExpiry() = runBlocking {
        val vault = FixtureVault()
        val fakeReceipt = "opaque-fixture-receipt-no-real-secret"
        val calls = mutableListOf<String>()
        val hub = ProviderHub(vault, ProviderTransport {
            calls.add(it.uri.path)
            when (it.uri.path) {
                "/v1/activate" -> {
                    assertEquals("POST", it.method)
                    assertNull(it.token)
                    assertEquals("FAKE-INVITE", JSONObject(it.payload!!.toString(Charsets.UTF_8)).getString("code"))
                    reply("""{"token":"$fakeReceipt","expiresAt":1900000000}""")
                }
                "/v1/status" -> {
                    assertEquals("GET", it.method)
                    assertEquals(fakeReceipt, it.token)
                    reply("", 410)
                }
                else -> error("Unexpected route")
            }
        }, URI("https://trial.example.org"))
        val receipt = hub.activateInvite("FAKE-INVITE")
        assertEquals(Instant.ofEpochSecond(1_900_000_000), receipt.expiresAt)
        assertTrue(!receipt.toString().contains(fakeReceipt))
        assertEquals(setOf(ConnectionSlot.TRIAL), vault.items.keys)
        assertFalse(vault.items.values.single().contains("FAKE-INVITE"))
        val result = runCatching { hub.trialStatus() }.exceptionOrNull() as ProviderFailure
        assertEquals(FailureKind.TrialEnded, result.kind)
        assertTrue(vault.items.isEmpty())
        assertEquals(listOf("/v1/activate", "/v1/status"), calls)
    }

    @Test fun failedCredentialDoesNotReplaceAnExistingKeyAndHostsAreConstrained() = runBlocking {
        val vault = FixtureVault().apply { write(ConnectionSlot.TMDB, "fixture-old") }
        val hub = ProviderHub(vault, ProviderTransport { reply("", 401) }, null)
        assertEquals(FailureKind.Credentials, (runCatching { hub.connect(ConnectionSlot.TMDB, "fixture-new") }.exceptionOrNull() as ProviderFailure).kind)
        assertEquals("fixture-old", vault.read(ConnectionSlot.TMDB))
        val guard = HttpsProviderTransport(setOf(TMDB_HOST))
        for (u in listOf("https://evil.example/3/movie/1", "http://$TMDB_HOST/3/movie/1", "https://other@$TMDB_HOST/3/movie/1", "https://$TMDB_HOST:444/3/movie/1")) {
            assertEquals(FailureKind.Rejected, (runCatching { guard.execute(HttpCall(URI(u), token = "fixture-key")) }.exceptionOrNull() as ProviderFailure).kind)
        }
    }
}
