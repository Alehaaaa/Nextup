package com.alehaaaa.nextup.android.sync

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import com.alehaaaa.nextup.android.playback.PlaybackTarget
import com.alehaaaa.nextup.android.playback.PlaybackKey
import com.alehaaaa.nextup.android.playback.ResumeStore
import com.alehaaaa.nextup.android.providers.CinemaTitle
import com.alehaaaa.nextup.android.providers.isImdbId
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal data class NativeSyncStatus(
    val preset: SyncPreset? = null,
    val folder: String? = null,
    val busy: Boolean = false,
    val notice: String? = null,
    val lastSync: Long? = null,
    val localRevision: Int = 0,
    val progressTitles: List<CinemaTitle> = emptyList(),
)

internal interface LocalNextupSync {
    fun watchlist(): List<CinemaTitle>
    fun setWatchlist(items: List<CinemaTitle>)
    fun setFlag(flag: String, value: Boolean)
    val resume: ResumeStore
}

/**
 * Foreground, local-first sync. Account-scoped edits are retained on disconnect, process death, or
 * failure; a result only acknowledges the exact mutation snapshot that was sent.
 */
internal class AndroidNextupSync(
    context: Context,
    private val local: LocalNextupSync,
    private val makeDav: (SyncAccount) -> NativeDav = ::HttpsNativeDav,
) : AutoCloseable {
    private val app = context.applicationContext
    private val prefs = app.getSharedPreferences("nextup_native_sync_v1", Context.MODE_PRIVATE)
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val secure = WebDavCredentialStore(app)
    private val mutable = MutableStateFlow(NativeSyncStatus())
    val status = mutable.asStateFlow()
    private var account: SyncAccount? = null
    private var currentJob: Job? = null
    private var scheduled: Job? = null
    private var active = false
    private var loaded = false
    private var generation = 0L
    private var failures = 0
    private var dirtyWhileRunning = false

    init {
        currentJob = worker.launch {
            val result = withContext(Dispatchers.IO) { runCatching { secure.load() } }
            loaded = true
            account = result.getOrNull()
            showAccount(notice = if (result.isFailure) SyncProblem.Storage.explanation else null)
            if (active && account != null) schedule(0)
        }
    }

    /** Normal app launches pull immediately; changes during a viewing session are coalesced. */
    fun foreground(value: Boolean) {
        active = value
        if (!value) {
            scheduled?.cancel()
            scheduled = null
        } else if (loaded && currentJob?.isActive != true) schedule(0)
    }

    fun connect(preset: SyncPreset, endpoint: String, username: String, folder: String, password: String) {
        if (!loaded || mutable.value.busy || account != null) return
        val candidate = try { SyncAccount.create(preset, endpoint, username, password, folder) }
        catch (e: NativeSyncFailure) { showAccount(notice = e.problem.explanation); return }
        val ticket = ++generation
        currentJob = worker.launch {
            showAccount(busy = true)
            try {
                // Initial sign-in is an authenticated GET and decrypt only. Old account credentials
                // and private data are not replaced until this candidate is actually valid.
                val remote = exchangeNative(makeDav(candidate), emptyList(), appleTime(System.currentTimeMillis()))
                check(ticket == generation)
                withContext(Dispatchers.IO) { secure.save(candidate) }
                if (ticket != generation) return@launch
                account = candidate
                failures = 0
                apply(candidate, remote, loadQueue(candidate).values.mapNotNull(NativeEdit::fromJson))
                if (remote.readOnly) showAccount(notice = SyncProblem.ReadOnly.explanation)
                else if (loadQueue(candidate).isNotEmpty()) schedule(BUNDLE_MS)
            } catch (e: CancellationException) { throw e }
            catch (e: NativeSyncFailure) { showAccount(notice = e.problem.explanation) }
            catch (_: Exception) { showAccount(notice = SyncProblem.Storage.explanation) }
        }
    }

    fun disconnect() {
        if (!loaded || account == null) return
        ++generation
        scheduled?.cancel()
        currentJob?.cancel()
        account = null
        dirtyWhileRunning = false
        currentJob = worker.launch {
            val cleared = withContext(Dispatchers.IO) { runCatching { secure.clear() }.isSuccess }
            mutable.value = NativeSyncStatus(localRevision = mutable.value.localRevision + 1,
                notice = if (cleared) null else SyncProblem.Storage.explanation)
        }
    }

    fun recordWatchlist(item: CinemaTitle, saved: Boolean) {
        if (isImdbId(item.id)) enqueue(NativeEdit.Watchlist(item.swiftItem(), saved))
    }

    fun recordFlag(key: String, value: Boolean) {
        if (key in nativeHomeFlags) enqueue(NativeEdit.Flag(key, value))
    }

    fun recordProgress(target: PlaybackTarget, positionMs: Long, durationMs: Long) {
        val media = target.media ?: return
        if (!isImdbId(media.id) || target.key.titleId != media.key || durationMs <= 0 ||
            positionMs !in 0..durationMs) return
        val progress = NativeProgress(media, target.key, positionMs, durationMs, appleTime(System.currentTimeMillis()))
        val wire = progress.wire()
        if (readNativeProgress(wire) != null) enqueue(NativeEdit.Progress(wire))
    }

    /**
     * Coalesced at the durable queue boundary by exact title/setting key. A transfer starts no more
     * often than BUNDLE_MS during continuous playback (no starvation caused by resetting the timer).
     */
    private fun enqueue(edit: NativeEdit) {
        val profile = account ?: return
        try {
            val queue = loadQueue(profile)
            if (queue.size >= MAX_EDITS && !queue.containsKey(edit.queueKey)) {
                showAccount(notice = "Sync has too many unsent changes. Connect and sync before adding more.")
                return
            }
            queue[edit.queueKey] = edit.json()
            saveQueue(profile, queue)
            if (currentJob?.isActive == true) dirtyWhileRunning = true
            else if (scheduled?.isActive != true) schedule(BUNDLE_MS)
        } catch (_: Exception) {
            showAccount(notice = SyncProblem.Storage.explanation)
        }
    }

    fun syncNow() {
        val profile = account ?: return
        if (currentJob?.isActive == true) return
        scheduled?.cancel()
        scheduled = null
        val ticket = generation
        currentJob = worker.launch {
            showAccount(busy = true)
            var retryMs: Long? = null
            try {
                val snapshot = loadQueue(profile)
                val sent = snapshot.values.mapNotNull(NativeEdit::fromJson)
                val remote = exchangeNative(makeDav(profile), sent, appleTime(System.currentTimeMillis()))
                if (generation != ticket || account !== profile) return@launch
                val remaining = loadQueue(profile)
                for (key in remote.applied) {
                    if (snapshot[key]?.toString() == remaining[key]?.toString()) remaining.remove(key)
                }
                apply(profile, remote, remaining.values.mapNotNull(NativeEdit::fromJson),
                    accepted = sent.filter { it.queueKey in remote.applied })
                saveQueue(profile, remaining)
                failures = 0
                showAccount(notice = when {
                    remote.readOnly -> SyncProblem.ReadOnly.explanation
                    remote.blockedEdits -> "This Swift profile can’t accept some changes. Those edits are still on this device."
                    else -> null
                })
            } catch (e: CancellationException) { throw e }
            catch (e: NativeSyncFailure) {
                if (generation != ticket) return@launch
                showAccount(notice = e.problem.explanation)
                if (e.problem in setOf(SyncProblem.Unavailable, SyncProblem.Contention)) {
                    failures++
                    retryMs = maxOf(15_000L shl failures.coerceAtMost(4), (e.retrySeconds ?: 0) * 1000)
                }
            } catch (_: Exception) {
                if (generation == ticket) showAccount(notice = SyncProblem.Storage.explanation)
            } finally {
                if (generation == ticket) {
                    val again = dirtyWhileRunning
                    dirtyWhileRunning = false
                    if (retryMs != null) schedule(retryMs)
                    else if (again) schedule(BUNDLE_MS)
                }
            }
        }
    }

    private fun schedule(delayMs: Long) {
        if (!active || account == null || scheduled?.isActive == true) return
        scheduled = worker.launch {
            delay(delayMs.coerceAtLeast(1))
            // Do not cancel the timer itself from syncNow().
            scheduled = null
            if (active) syncNow()
        }
    }

    private fun apply(profile: SyncAccount, remote: NativeExchange, pending: List<NativeEdit>,
                      accepted: List<NativeEdit> = emptyList()) {
        val view = remote.local
        val previous = prefs.getStringSet("seen-${profile.scopeKey}", emptySet()).orEmpty()
        val remoteKeys = view.watchlist.mapTo(mutableSetOf()) { it.key }
        val current = local.watchlist()
        val existing = current.associateBy { it.key }
        val titles = LinkedHashMap<String, CinemaTitle>()
        view.watchlist.forEach { titles[it.key] = existing[it.key] ?: it }
        current.filter { it.key !in previous }.forEach { titles.putIfAbsent(it.key, it) }

        val progress = view.progress.associateByTo(LinkedHashMap()) { it.item.key }
        val flags = view.flags.toMutableMap()
        for (edit in pending) when (edit) {
            is NativeEdit.Watchlist -> swiftTitle(edit.item)?.let { item ->
                if (edit.add) titles.putIfAbsent(item.key, existing[item.key] ?: item) else titles.remove(item.key)
            }
            is NativeEdit.Flag -> flags[edit.flag] = edit.value
            is NativeEdit.Progress -> readNativeProgress(edit.data)?.let { value ->
                progress[value.item.key] = value // A fresh device edit wins on-screen while it’s pending.
            }
        }

        // Do not shrink/truncate local data to match the server or publish this local overlay.
        if (titles.size <= 500) {
            local.setWatchlist(titles.values.toList())
            prefs.edit().putStringSet("seen-${profile.scopeKey}", remoteKeys).apply()
        }
        flags.forEach(local::setFlag)
        // Old Android seek points had no clock/duration. Do not silently overwrite an
        // unknown local point on first connection. Only this profile's previous imports
        // or a matching queued/acknowledged local recording establish provenance.
        val expected = (accepted + pending).filterIsInstance<NativeEdit.Progress>().mapNotNull { readNativeProgress(it.data) }
            .associate { it.key to it.positionMs }
        val marker = prefs.edit()
        fun markerKey(key: PlaybackKey) = "imported-${profile.scopeKey}:${key.storageKey}"
        fun known(key: PlaybackKey, value: Long) =
            expected[key] == value || prefs.getLong(markerKey(key), -1) == value
        for (point in progress.values) {
            val active = local.resume.latest(point.item.key)?.let { NativeLocalPoint(it, local.resume.read(it)) }
            val stored = NativeLocalPoint(point.key, local.resume.read(point.key))
            if (!mayImportNativeProgress(active, stored, ::known)) continue
            val position = if (point.finished) 0L else point.positionMs
            if (point.finished && active != null && active.key != point.key) {
                local.resume.write(active.key, 0)
                marker.remove(markerKey(active.key))
            }
            local.resume.write(point.key, position)
            if (position > 0) marker.putLong(markerKey(point.key), position) else marker.remove(markerKey(point.key))
        }
        marker.apply()
        mutable.value = NativeSyncStatus(profile.preset, profile.folder, busy = false, lastSync = System.currentTimeMillis(),
            localRevision = mutable.value.localRevision + 1,
            progressTitles = progress.values.filter { !it.finished && it.positionMs > 0 }.map { it.item })
    }

    private fun showAccount(busy: Boolean = false, notice: String? = null) {
        mutable.value = mutable.value.copy(preset = account?.preset, folder = account?.folder, busy = busy, notice = notice)
    }

    private fun loadQueue(profile: SyncAccount): LinkedHashMap<String, JSONObject> {
        val raw = prefs.getString("queue-${profile.scopeKey}", "[]") ?: "[]"
        val data = JSONArray(raw)
        val edits = LinkedHashMap<String, JSONObject>()
        for (i in 0 until data.length()) {
            val body = data.getJSONObject(i)
            val edit = NativeEdit.fromJson(body) ?: throw NativeSyncFailure(SyncProblem.Storage)
            edits[edit.queueKey] = body
        }
        return edits
    }
    private fun saveQueue(profile: SyncAccount, queue: Map<String, JSONObject>) {
        check(prefs.edit().putString("queue-${profile.scopeKey}", JSONArray(queue.values.toList()).toString()).commit())
    }

    override fun close() { worker.cancel() }

    private companion object {
        const val BUNDLE_MS = 9_000L
        const val MAX_EDITS = 1000
    }
}

private class WebDavCredentialStore(context: Context) {
    private val prefs = context.getSharedPreferences("nextup_private_webdav_v1", Context.MODE_PRIVATE)
    fun save(account: SyncAccount) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        cipher.updateAAD(AAD)
        val json = JSONObject().put("preset", account.preset.name).put("url", account.endpoint.toASCIIString())
            .put("user", account.username).put("password", account.password).put("folder", account.folder)
        val bytes = cipher.iv + cipher.doFinal(json.toString().toByteArray(Charsets.UTF_8))
        check(prefs.edit().putString("profile", Base64.getEncoder().encodeToString(bytes)).commit())
    }
    fun load(): SyncAccount? {
        val raw = prefs.getString("profile", null)?.let { Base64.getDecoder().decode(it) } ?: return null
        check(raw.size > 28)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, raw.copyOfRange(0, 12)))
        cipher.updateAAD(AAD)
        val clear = JSONObject(cipher.doFinal(raw, 12, raw.size - 12).toString(Charsets.UTF_8))
        return SyncAccount.create(SyncPreset.valueOf(clear.getString("preset")), clear.getString("url"),
            clear.getString("user"), clear.getString("password"), clear.getString("folder"))
    }
    fun clear() { check(prefs.edit().remove("profile").commit()) }

    private fun key(create: Boolean): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        check(create)
        val spec = KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).setRandomizedEncryptionRequired(true).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
    }

    private companion object {
        const val ALIAS = "nextup.android.native-sync.credentials.v1"
        val AAD = "nextup-android-webdav-credentials-v1".toByteArray(Charsets.UTF_8)
    }
}
