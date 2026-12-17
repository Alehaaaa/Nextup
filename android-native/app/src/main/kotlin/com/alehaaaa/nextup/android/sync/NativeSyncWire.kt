package com.alehaaaa.nextup.android.sync

import com.alehaaaa.nextup.android.playback.PlaybackKey
import com.alehaaaa.nextup.android.providers.CinemaKind
import com.alehaaaa.nextup.android.providers.CinemaTitle
import com.alehaaaa.nextup.android.providers.isImdbId
import com.alehaaaa.nextup.android.providers.parseCinemaTitle
import org.json.JSONArray
import org.json.JSONObject
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.math.roundToLong

internal const val APPLE_EPOCH_MS = 978307200000L
internal const val MAX_NATIVE_BYTES = 2 * 1024 * 1024
internal val nativeHomeFlags = setOf("homeSpotlight", "pinClips")

internal enum class SyncProblem(val explanation: String) {
    InvalidAccount("Enter a valid HTTPS server, username, password and folder."),
    Unauthorized("The server didn’t accept these credentials."),
    MissingProfile("No native Nextup profile was found. Sync once from Swift using this account and folder, then try again."),
    Damaged("The existing Nextup profile could not be read. Nothing was written."),
    ReadOnly("This server doesn’t provide a safe revision tag. Your changes are kept here and weren’t sent."),
    Contention("Another device is syncing. Your changes are kept here and will be retried."),
    Unavailable("Couldn’t reach the sync server. Your changes are kept here."),
    Storage("Couldn’t save the sync configuration on this device."),
}
internal class NativeSyncFailure(val problem: SyncProblem, val retrySeconds: Long? = null) : Exception()

internal fun appleTime(unixMs: Long): Double = (unixMs - APPLE_EPOCH_MS) / 1000.0

/** CryptoKit AES.GCM combined layout: exactly 12 byte nonce || ciphertext || 16 byte tag. */
internal object NativeSyncWire {
    private val aad = "nextup-native-sync-v1".toByteArray(Charsets.UTF_8)
    fun key(data: ByteArray): ByteArray = valid {
        val json = JSONObject(data.toString(Charsets.UTF_8))
        check((json.opt("version") as? Number)?.toDouble() == 1.0)
        Base64.getDecoder().decode(json.getString("key")).also { check(it.size == 32) }
    }
    fun open(bytes: ByteArray, key: ByteArray): JSONObject = valid {
        check(key.size == 32 && bytes.size in 29..MAX_NATIVE_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, bytes.copyOfRange(0, 12)))
        cipher.updateAAD(aad)
        JSONObject(cipher.doFinal(bytes, 12, bytes.size - 12).toString(Charsets.UTF_8)).also(::verifyState)
    }
    fun seal(state: JSONObject, key: ByteArray, nonce: ByteArray = ByteArray(12).also(SecureRandom()::nextBytes)): ByteArray = valid {
        check(key.size == 32 && nonce.size == 12)
        verifyState(state)
        val clear = state.toString().toByteArray(Charsets.UTF_8)
        check(clear.size + 28 <= MAX_NATIVE_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        cipher.updateAAD(aad)
        nonce + cipher.doFinal(clear)
    }
    private fun verifyState(state: JSONObject) {
        check((state.opt("version") as? Number)?.toDouble() == 1.0)
        check((state.opt("settingsChangedAt") as? Number)?.toDouble()?.isFinite() == true)
        check(listOf("addons", "favorites", "watchlist", "progress").all { state.optJSONArray(it) != null })
        check(state.optJSONObject("secrets") != null)
    }
    private inline fun <T> valid(block: () -> T): T = try { block() }
    catch (_: Exception) { throw NativeSyncFailure(SyncProblem.Damaged) }
}

internal data class NativeProgress(val item: CinemaTitle, val key: PlaybackKey, val positionMs: Long, val durationMs: Long, val date: Double) {
    val finished get() = durationMs > 0 && positionMs.toDouble() / durationMs >= 0.9
    fun wire(): JSONObject = JSONObject().put("item", item.swiftItem()).put("season", key.season)
        .put("episode", key.episode).put("position", positionMs / 1000.0).put("duration", durationMs / 1000.0).put("updatedAt", date)
}

internal data class NativeLocalPoint(val key: PlaybackKey, val positionMs: Long)

/** An unversioned position may be newer than the Swift record; protect it rather than guessing. */
internal fun mayImportNativeProgress(active: NativeLocalPoint?, target: NativeLocalPoint,
                                     known: (PlaybackKey, Long) -> Boolean): Boolean =
    listOfNotNull(active, target).all { point -> point.positionMs <= 0L || known(point.key, point.positionMs) }

internal sealed interface NativeEdit {
    val queueKey: String
    fun json(): JSONObject

    data class Watchlist(val item: JSONObject, val add: Boolean) : NativeEdit {
        override val queueKey = "watchlist:" + checkNotNull(swiftKey(item))
        override fun json() = JSONObject().put("type", "watchlist").put("item", item).put("add", add)
    }
    data class Flag(val flag: String, val value: Boolean) : NativeEdit {
        override val queueKey = "flag:$flag"
        override fun json() = JSONObject().put("type", "flag").put("flag", flag).put("value", value)
    }
    data class Progress(val data: JSONObject) : NativeEdit {
        override val queueKey = "progress:" + checkNotNull(swiftKey(data.getJSONObject("item")))
        override fun json() = JSONObject().put("type", "progress").put("data", data)
    }

    companion object {
        fun fromJson(json: JSONObject): NativeEdit? = runCatching {
            when (json.optString("type")) {
                "watchlist" -> Watchlist(json.getJSONObject("item"), json.getBoolean("add"))
                "flag" -> Flag(json.getString("flag").also { check(it in nativeHomeFlags) }, json.getBoolean("value"))
                "progress" -> Progress(json.getJSONObject("data").also { check(readNativeProgress(it) != null) })
                else -> null
            }
        }.getOrNull()
    }
}

internal fun CinemaTitle.swiftItem(): JSONObject = JSONObject().put("kind", kind.path).put("imdbID", id)
    .put("title", name).put("year", year.take(4).toIntOrNull()).put("overview", description).put("posterURL", poster)
    .put("backdropURL", backdrop).put("rating", imdb?.toDoubleOrNull()?.takeIf(Double::isFinite))

private fun swiftKey(item: JSONObject): String? {
    val kind = item.optString("kind").takeIf { tag -> CinemaKind.entries.any { it.path == tag } } ?: return null
    val imdb = item.optString("imdbID").takeIf(::isImdbId) ?: return null
    return "$kind-$imdb"
}

internal fun swiftTitle(item: JSONObject): CinemaTitle? {
    val key = swiftKey(item) ?: return null
    val kind = CinemaKind.entries.first { it.path == key.substringBefore('-') }
    val raw = JSONObject().put("id", item.getString("imdbID")).put("name", item.opt("title"))
        .put("year", item.opt("year")).put("description", item.opt("overview")).put("poster", item.opt("posterURL"))
        .put("background", item.opt("backdropURL")).put("imdbRating", (item.opt("rating") as? Number)?.toString())
    return parseCinemaTitle(kind, raw)
}

internal fun readNativeProgress(json: JSONObject): NativeProgress? = runCatching {
    val item = swiftTitle(json.getJSONObject("item")) ?: return null
    val position = (json.opt("position") as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0 } ?: return null
    val duration = (json.opt("duration") as? Number)?.toDouble()?.takeIf { it.isFinite() && it > 0 } ?: return null
    if (duration > 365 * 86400 || position > duration + 2.0) return null
    val date = (json.opt("updatedAt") as? Number)?.toDouble()?.takeIf(Double::isFinite) ?: return null
    val season = (json.opt("season") as? Number)?.toInt()
    val episode = (json.opt("episode") as? Number)?.toInt()
    val key = if (item.kind == CinemaKind.Movie && season == null && episode == null) PlaybackKey(item.key)
        else if (item.kind == CinemaKind.Series && season != null && episode != null) PlaybackKey(item.key, season, episode)
        else return null
    NativeProgress(item, key, (position.coerceAtMost(duration) * 1000).roundToLong(), (duration * 1000).roundToLong(), date)
}.getOrNull()

internal data class NativeProjection(
    val watchlist: List<CinemaTitle>,
    val progress: List<NativeProgress>,
    val flags: Map<String, Boolean>,
)

private fun objects(array: JSONArray): List<JSONObject> = (0 until array.length()).mapNotNull(array::optJSONObject)
private fun JSONObject.home(): JSONObject? = runCatching {
    val data = Base64.getDecoder().decode(getString("homeLayout"))
    check(data.size < MAX_NATIVE_BYTES)
    JSONObject(data.toString(Charsets.UTF_8))
}.getOrNull()

internal fun projectNative(state: JSONObject): NativeProjection {
    val home = state.home()
    val flags = buildMap {
        (home?.opt("showHero") as? Boolean)?.let { put("homeSpotlight", it) }
        home?.optJSONArray("quickAccess")?.let { values ->
            put("pinClips", (0 until values.length()).any { values.opt(it) == "clips" })
        }
    }
    val watch = objects(state.getJSONArray("watchlist")).mapNotNull(::swiftTitle).distinctBy { it.key }
    val progress = objects(state.getJSONArray("progress")).mapNotNull(::readNativeProgress)
        .sortedWith(progressOrdering).distinctBy { it.item.key }
    return NativeProjection(watch, progress, flags)
}

// Mirrors Swift tie-breaking for rows with canonical IMDb IDs (other rows are carried through untouched).
private val progressOrdering = compareByDescending<NativeProgress> { it.date }
    .thenByDescending { it.key.season ?: -1 }.thenByDescending { it.key.episode ?: -1 }
    .thenByDescending { it.finished }.thenByDescending { it.positionMs }.thenBy { it.item.key }

internal data class NativeMerge(val changed: Boolean, val applied: Set<String>)

internal fun mergeNative(state: JSONObject, edits: List<NativeEdit>, changedAt: Double): NativeMerge {
    var changed = false
    var settingsChanged = false
    val applied = linkedSetOf<String>()
    for (edit in edits) when (edit) {
        is NativeEdit.Watchlist -> {
            val remote = state.getJSONArray("watchlist")
            val key = swiftKey(edit.item)
            val rows = (0 until remote.length()).map(remote::get)
            val present = rows.any { it is JSONObject && swiftKey(it) == key }
            if (present != edit.add) {
                val merged = if (edit.add) listOf(edit.item) + rows
                    else rows.filterNot { it is JSONObject && swiftKey(it) == key }
                state.put("watchlist", JSONArray(merged))
                changed = true; settingsChanged = true
            }
            applied += edit.queueKey
        }
        is NativeEdit.Flag -> {
            val home = state.home() ?: continue
            val previous = when (edit.flag) {
                "homeSpotlight" -> home.opt("showHero") as? Boolean ?: continue
                "pinClips" -> home.optJSONArray("quickAccess")?.let { array -> (0 until array.length()).any { array.opt(it) == "clips" } } ?: continue
                else -> continue
            }
            if (previous != edit.value) {
                if (edit.flag == "homeSpotlight") home.put("showHero", edit.value)
                else {
                    val array = home.getJSONArray("quickAccess")
                    val shortcuts = (0 until array.length()).map(array::get).filterNot { it == "clips" }
                    home.put("quickAccess", JSONArray(if (edit.value) listOf("clips") + shortcuts else shortcuts))
                }
                state.put("homeLayout", Base64.getEncoder().encodeToString(home.toString().toByteArray(Charsets.UTF_8)))
                changed = true; settingsChanged = true
            }
            applied += edit.queueKey
        }
        is NativeEdit.Progress -> {
            val fresh = readNativeProgress(edit.data) ?: continue
            val remote = state.getJSONArray("progress")
            val rows = (0 until remote.length()).map(remote::get)
            val matches = rows.filterIsInstance<JSONObject>().filter { swiftKey(it.optJSONObject("item") ?: JSONObject()) == fresh.item.key }
            // Do not overwrite an exact row that a newer Swift version encoded in an unknown way.
            if (matches.any { readNativeProgress(it) == null }) continue
            val best = matches.mapNotNull(::readNativeProgress).minWithOrNull(progressOrdering)
            if (best == null || progressOrdering.compare(fresh, best) < 0) {
                val newItem = edit.data.getJSONObject("item")
                val mergedItem = JSONObject(newItem.toString())
                // Restore identifiers and richer display fields already present on Swift.
                for (prior in matches) {
                    val existing = prior.getJSONObject("item")
                    for (field in existing.keys()) if (mergedItem.isNull(field) || mergedItem.opt(field) == "")
                        mergedItem.put(field, existing.opt(field))
                }
                val record = JSONObject(edit.data.toString()).put("item", mergedItem)
                val first = rows.indexOfFirst { it in matches }
                val kept = rows.filterNot { it in matches }.toMutableList()
                kept.add(if (first < 0) 0 else first.coerceAtMost(kept.size), record)
                state.put("progress", JSONArray(kept))
                changed = true
            }
            applied += edit.queueKey
        }
    }
    if (settingsChanged) state.put("settingsChangedAt", maxOf(changedAt, state.getDouble("settingsChangedAt") + 0.001))
    return NativeMerge(changed, applied)
}
