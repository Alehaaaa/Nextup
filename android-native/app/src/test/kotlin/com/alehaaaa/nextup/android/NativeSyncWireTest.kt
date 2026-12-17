package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.sync.*
import com.alehaaaa.nextup.android.playback.PlaybackKey
import com.alehaaaa.nextup.android.providers.CinemaKind
import com.alehaaaa.nextup.android.providers.CinemaTitle
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test
import java.util.Base64

private val vectorKey = ByteArray(32) { it.toByte() }
private val vectorNonce = ByteArray(12) { (it + 32).toByte() }
private const val oracle = "ICEiIyQlJicoKSorqRjQFR7rc2F0Xnj/7TqHnKQ9hfLg8yCGDZgLdy3LKitPv9cquwkXu3CZAfwrKyWTvwbO6PtKQhOnFhpubohRgPQEumri9I364hmdBYEGZE335FZnxZ7ybe11uVc2Pu6ubTNcM7s3vMmSwdlFBmSzinTH3csCS5jeD1YX"
private val vectorJson = """{"version":1,"settingsChangedAt":12.5,"addons":[],"favorites":[],"watchlist":[],"secrets":{},"progress":[]}"""
private val title = CinemaTitle("tt7654321", CinemaKind.Series, "Test Series", "2024", "A test description", null, null, emptyList(), null, null, null)
private val movie = title.copy(kind = CinemaKind.Movie, id = "tt7654322", name = "Test Film")

private fun swiftState(name: String = "Preserved"): JSONObject = JSONObject(vectorJson)
    .put("favorites", JSONArray().put(movie.swiftItem()))
    .put("addons", JSONArray().put(JSONObject().put("choice", name)))
    .put("secrets", JSONObject().put("untouched", "fake-fixture-only"))
    .put("unknownFutureField", JSONObject().put("preserve", true))
    .put("homeLayout", Base64.getEncoder().encodeToString("""{"showHero":true,"quickAccess":["watch","clips","liveTV"],"collections":[{"name":"Keep"}],"landscapeCards":false}""".toByteArray()))

private val encodedKey = JSONObject().put("version", 1).put("key", Base64.getEncoder().encodeToString(vectorKey))
    .toString().toByteArray()

private class MemoryDav(
    var serverState: JSONObject = swiftState(),
    var etag: String? = "\"first\"",
    var collide: Boolean = false,
) : NativeDav {
    var writes = 0
    override suspend fun get(file: String) = if (file == "key.json") DavRevision(encodedKey, null)
        else DavRevision(NativeSyncWire.seal(serverState, vectorKey), etag)

    override suspend fun replace(file: String, bytes: ByteArray, matching: String): Boolean {
        assertEquals("state.enc", file)
        assertEquals(etag, matching)
        writes++
        if (collide) {
            collide = false
            serverState = swiftState("Edited elsewhere").put("watchlist", JSONArray().put(movie.swiftItem()))
            etag = "\"second\""
            return false
        }
        serverState = NativeSyncWire.open(bytes, vectorKey)
        return true
    }
}

class NativeSyncWireTest {
    @Test fun cryptoKitCombinedLayoutAndDateMatchIndependentAesGcmVector() {
        val expected = Base64.getDecoder().decode(oracle)
        assertEquals(JSONObject(vectorJson).toString(), NativeSyncWire.open(expected, vectorKey).toString())
        val sealed = NativeSyncWire.seal(JSONObject(vectorJson), vectorKey, vectorNonce)
        assertArrayEquals(vectorNonce, sealed.copyOfRange(0, 12))
        assertEquals(JSONObject(vectorJson).toString(), NativeSyncWire.open(sealed, vectorKey).toString())
        assertEquals(12.5, appleTime(978307212500L), 0.00001)
        val damaged = expected.copyOf().apply { set(lastIndex, (last().toInt() xor 1).toByte()) }
        assertEquals(SyncProblem.Damaged, assertThrows(NativeSyncFailure::class.java) { NativeSyncWire.open(damaged, vectorKey) }.problem)
    }

    @Test fun conditionalConflictPullsAgainAndNeverOverwritesUnrelatedAppleSettings() = runBlocking {
        val dav = MemoryDav(collide = true)
        val watch = NativeEdit.Watchlist(title.swiftItem(), true)
        val pin = NativeEdit.Flag("pinClips", false)
        val result = exchangeNative(dav, listOf(watch, pin), 100.0)
        assertEquals(2, dav.writes)
        assertEquals(setOf(watch.queueKey, pin.queueKey), result.applied)
        assertEquals(setOf(title.key, movie.key), result.local.watchlist.map { it.key }.toSet())
        assertEquals("Edited elsewhere", dav.serverState.getJSONArray("addons").getJSONObject(0).getString("choice"))
        assertEquals("fake-fixture-only", dav.serverState.getJSONObject("secrets").getString("untouched"))
        val layout = JSONObject(Base64.getDecoder().decode(dav.serverState.getString("homeLayout")).toString(Charsets.UTF_8))
        assertEquals("""["watch","liveTV"]""", layout.getJSONArray("quickAccess").toString())
        assertEquals("Keep", layout.getJSONArray("collections").getJSONObject(0).getString("name"))
        assertFalse(layout.getBoolean("landscapeCards"))
        assertTrue(dav.serverState.getJSONObject("unknownFutureField").getBoolean("preserve"))
    }

    @Test fun weakOrMissingDavTagsNeverAcknowledgeOrWrite() = runBlocking {
        for (weak in listOf(null, "W/\"weak\"")) {
            val dav = MemoryDav(etag = weak)
            val snapshot = exchangeNative(dav, listOf(NativeEdit.Watchlist(title.swiftItem(), true)), 50.0)
            assertTrue(snapshot.readOnly)
            assertTrue(snapshot.applied.isEmpty())
            assertEquals(0, dav.writes)
        }
    }

    @Test fun progressUsesPerTitleTimeAndPreservesSwiftOnlyDataWithoutKnownImdb() = runBlocking {
        val key = PlaybackKey(title.key, 2, 4)
        val older = NativeProgress(title, PlaybackKey(title.key, 2, 3), 9_000, 30_000, 95.0).wire()
        val finished = NativeProgress(title, key, 29_000, 30_000, 100.0).wire()
        val titleOnlyInSwift = NativeProgress(movie, PlaybackKey(movie.key), 9_000, 600_000, 100.0).wire()
        titleOnlyInSwift.getJSONObject("item").apply { remove("imdbID"); put("tmdbID", 101) }
        val state = swiftState().put("progress", JSONArray().put(finished).put(titleOnlyInSwift))
        val dav = MemoryDav(serverState = state)
        val ignored = exchangeNative(dav, listOf(NativeEdit.Progress(older)), 101.0)
        assertEquals(0, dav.writes)
        assertTrue(ignored.local.progress.single().finished)
        assertEquals(4, ignored.local.progress.single().key.episode)
        val newer = NativeProgress(title, PlaybackKey(title.key, 2, 5), 10_000, 30_000, 101.0).wire()
        val updated = exchangeNative(dav, listOf(NativeEdit.Progress(newer)), 102.0)
        assertEquals(1, dav.writes)
        assertEquals(5, updated.local.progress.single().key.episode)
        assertEquals(101, dav.serverState.getJSONArray("progress").getJSONObject(1).getJSONObject("item").getInt("tmdbID"))
        assertEquals(12.5, dav.serverState.getDouble("settingsChangedAt"), 0.001)
    }

    @Test fun unversionedLocalResumeIsNeverSilentlyReplacedOnFirstImport() {
        val knownEpisode = PlaybackKey(title.key, 2, 4)
        val newerEpisode = PlaybackKey(title.key, 2, 5)
        val local = NativeLocalPoint(knownEpisode, 13_025)
        val incoming = NativeLocalPoint(newerEpisode, 0)
        assertFalse(mayImportNativeProgress(local, incoming) { _, _ -> false })
        assertFalse(mayImportNativeProgress(null, local) { _, _ -> false })
        assertFalse(mayImportNativeProgress(local, incoming) { key, stored -> key == knownEpisode && stored == 12_500L })
        assertTrue(mayImportNativeProgress(local, incoming) { key, stored -> key == knownEpisode && stored == 13_025L })
        assertTrue(mayImportNativeProgress(null, incoming) { _, _ -> false })
    }

    @Test fun unavailableHomeLayoutDoesNotInventOneAndDavRejectsUnsafeTargets() = runBlocking {
        val state = JSONObject(vectorJson)
        val dav = MemoryDav(serverState = state)
        val result = exchangeNative(dav, listOf(NativeEdit.Flag("homeSpotlight", false)), 100.0)
        assertTrue(result.blockedEdits)
        assertEquals(0, dav.writes)
        assertThrows(NativeSyncFailure::class.java) { SyncAccount.create(SyncPreset.Custom, "http://example.test", "username", "password", "Debrify") }
        assertThrows(NativeSyncFailure::class.java) { SyncAccount.create(SyncPreset.Custom, "https://example.test", "username", "password", "../Debrify") }
        assertEquals("https://app.koofr.net/dav/Koofr/", SyncAccount.create(SyncPreset.Koofr, "", "username", "password", "Données").endpoint.toString())
    }
}
