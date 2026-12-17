package com.alehaaaa.nextup.android.providers

import android.content.Context
import com.alehaaaa.nextup.android.BuildConfig
import com.alehaaaa.nextup.android.core.requireActivationOrigin
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.net.URI
import java.time.Duration
import java.time.Instant

internal class TmdbSession(val client: TmdbClient, val token: String) {
    override fun toString() = "TmdbSession([redacted])"
}

internal class ProviderHub(
    private val vault: ConnectionVault,
    transport: ProviderTransport,
    origin: URI?,
    private val storageDispatcher: CoroutineDispatcher = Dispatchers.IO,
    private val clock: () -> Instant = Instant::now,
) {
    val tmdb = TmdbClient(transport)
    private val omdb = OmdbClient(transport)
    val debrid = DebridClient(transport)
    private val gateway = origin?.let { ReceiptGateway(it, transport) }
    val supportsTrial get() = gateway != null
    private val metadataRefresh = Mutex()
    private class TrialMetadata(val token: String, val checkedAt: Instant, val receipt: TrialReceipt?)
    @Volatile private var lastTrialMetadata: TrialMetadata? = null

    suspend fun metadataSession(): TmdbSession? {
        key(ConnectionSlot.TMDB)?.let { return TmdbSession(tmdb, it) }
        val server = gateway ?: return null
        val trial = currentTrialMetadata() ?: return null
        if (trial.metadata?.contains(ConnectionSlot.TMDB) != true) return null
        return server.tmdbSession(trial) { removeTrial(trial.token) }
    }

    suspend fun metadataTrialSlots(): Set<ConnectionSlot> = currentTrialMetadata()?.metadata.orEmpty()
    suspend fun metadataTrialActive(): Boolean = metadataTrialSlots().isNotEmpty()

    private suspend fun currentTrialMetadata(): TrialReceipt? = metadataRefresh.withLock {
        val stored = key(ConnectionSlot.TRIAL)?.receipt() ?: return@withLock null
        val now = clock()
        if (!stored.expiresAt.isAfter(now)) return@withLock null
        val cached = lastTrialMetadata
        if (cached?.token == stored.token && Duration.between(cached.checkedAt, now).seconds in 0..59)
            return@withLock cached.receipt?.takeIf { it.expiresAt.isAfter(now) }
        try {
            trialStatus()?.takeIf { it.expiresAt.isAfter(now) }
        } catch (_: ProviderFailure) {
            lastTrialMetadata = TrialMetadata(stored.token, now, null)
            null
        }
    }

    private suspend fun removeTrial(token: String) {
        withContext(storageDispatcher) {
            if (vault.read(ConnectionSlot.TRIAL)?.receipt()?.token == token) vault.write(ConnectionSlot.TRIAL, null)
        }
        if (lastTrialMetadata?.token == token) lastTrialMetadata = null
    }

    suspend fun connected(slot: ConnectionSlot): Boolean = key(slot) != null
    suspend fun key(slot: ConnectionSlot): String? = withContext(storageDispatcher) { vault.read(slot) }
    suspend fun disconnect(slot: ConnectionSlot) = withContext(storageDispatcher) { vault.write(slot, null) }

    suspend fun connect(slot: ConnectionSlot, entered: String): AccountStatus? {
        check(slot != ConnectionSlot.TRIAL)
        val token = checkedKey(entered)
        val status = when (slot) {
            ConnectionSlot.TMDB -> { tmdb.trending(token); null }
            ConnectionSlot.OMDB -> { omdb.ratings("tt0111161", token); null }
            else -> debrid.account(checkNotNull(slot.debrid()), token)
        }
        withContext(storageDispatcher) { vault.write(slot, token) }
        return status
    }

    suspend fun activateInvite(code: String): TrialReceipt {
        val client = gateway ?: throw ProviderFailure(FailureKind.Unavailable)
        val receipt = client.activate(code)
        // Store only the revocable gateway receipt, never legacy bundled provider secrets.
        withContext(storageDispatcher) { vault.write(ConnectionSlot.TRIAL, receipt.encoded()) }
        lastTrialMetadata = TrialMetadata(receipt.token, clock(), receipt)
        return receipt
    }

    suspend fun trialStatus(): TrialReceipt? {
        val client = gateway ?: return null
        val current = key(ConnectionSlot.TRIAL)?.receipt() ?: return null
        return try {
            val refreshed = client.refresh(current)
            withContext(storageDispatcher) {
                val stillCurrent = vault.read(ConnectionSlot.TRIAL)?.receipt()
                if (stillCurrent?.token == current.token) vault.write(ConnectionSlot.TRIAL, refreshed.encoded())
            }
            lastTrialMetadata = TrialMetadata(refreshed.token, clock(), refreshed)
            refreshed
        } catch (e: ProviderFailure) {
            if (e.kind == FailureKind.Credentials || e.kind == FailureKind.TrialEnded) removeTrial(current.token)
            throw e
        }
    }

    suspend fun ratings(imdb: String): List<ScoreValue> {
        key(ConnectionSlot.OMDB)?.let { return omdb.ratings(imdb, it) }
        val receipt = currentTrialMetadata() ?: return emptyList()
        if (receipt.metadata?.contains(ConnectionSlot.OMDB) == false) return emptyList()
        return try {
            gateway?.ratings(receipt, imdb).orEmpty()
        } catch (e: ProviderFailure) {
            if (e.kind == FailureKind.Credentials || e.kind == FailureKind.TrialEnded) removeTrial(receipt.token)
            throw e
        }
    }

    suspend fun sendSelectedToPersonalAllDebrid(infoHash: String): AllDebridSubmission =
        debrid.addSelectedAllDebrid(key(ConnectionSlot.ALL_DEBRID) ?: throw ProviderFailure(FailureKind.Credentials), infoHash)

    suspend fun submittedPersonalAllDebridIsReady(item: CloudItem): Boolean =
        debrid.submittedAllDebridIsReady(key(ConnectionSlot.ALL_DEBRID) ?: throw ProviderFailure(FailureKind.Credentials), item)

    suspend fun ready(slot: ConnectionSlot): List<CloudItem> {
        val service = slot.debrid() ?: throw ProviderFailure(FailureKind.Rejected)
        return debrid.readyLibrary(service, key(slot) ?: throw ProviderFailure(FailureKind.Credentials))
    }

    suspend fun files(slot: ConnectionSlot, item: CloudItem): List<CloudFile> {
        val service = slot.debrid() ?: throw ProviderFailure(FailureKind.Rejected)
        return debrid.files(service, key(slot) ?: throw ProviderFailure(FailureKind.Credentials), item)
    }

    suspend fun openReadyFile(slot: ConnectionSlot, file: CloudFile): URI {
        if (slot.debrid() != file.service) throw ProviderFailure(FailureKind.Rejected)
        return debrid.resolveFile(key(slot) ?: throw ProviderFailure(FailureKind.Credentials), file)
    }

    companion object {
        fun production(context: Context): ProviderHub {
            val origin = BuildConfig.TRIAL_RECEIPT_ORIGIN.takeIf(String::isNotBlank)?.let {
                runCatching { requireActivationOrigin(URI(it)) }.getOrNull()
            }
            val hosts = setOf(TMDB_HOST, OMDB_HOST) + DebridService.entries.map { it.host } + listOfNotNull(origin?.host)
            return ProviderHub(KeystoreConnectionVault(context), HttpsProviderTransport(hosts), origin)
        }
    }
}

internal fun Throwable.providerMessage(): String = when ((this as? ProviderFailure)?.kind) {
    FailureKind.Credentials -> "The service didn’t accept that credential."
    FailureKind.TrialEnded -> "The server says this trial has ended."
    FailureKind.Rejected -> "The service didn’t accept that request."
    FailureKind.RateLimited -> "The service is busy. Try again shortly."
    FailureKind.InvalidResponse -> "The service returned an unexpected response."
    else -> "Couldn’t connect. Check the connection and try again."
}
