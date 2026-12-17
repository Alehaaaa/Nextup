package com.alehaaaa.nextup.android.providers

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.security.KeyStore
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal enum class ConnectionSlot(val label: String) {
    TMDB("TMDB"), OMDB("OMDb"), ALL_DEBRID("AllDebrid"), REAL_DEBRID("Real-Debrid"), TORBOX("TorBox"), TRIAL("Trial session");
    fun debrid(): DebridService? = when (this) {
        ALL_DEBRID -> DebridService.AllDebrid
        REAL_DEBRID -> DebridService.RealDebrid
        TORBOX -> DebridService.TorBox
        else -> null
    }
}
internal interface ConnectionVault {
    fun read(slot: ConnectionSlot): String?
    fun write(slot: ConnectionSlot, value: String?)
}

internal class KeystoreConnectionVault(context: Context) : ConnectionVault {
    private val prefs = context.applicationContext.getSharedPreferences("nextup_connections_v1", Context.MODE_PRIVATE)

    override fun read(slot: ConnectionSlot): String? = synchronized(lock) {
        val stored = prefs.getString(slot.name, null) ?: return null
        protect {
            val raw = Base64.decode(stored, Base64.NO_WRAP)
            if (raw.size !in 28..4096) throw GeneralSecurityException()
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, raw, 0, 12))
            cipher.updateAAD(aad(slot))
            cipher.doFinal(raw, 12, raw.size - 12).toString(Charsets.UTF_8)
        }
    }

    override fun write(slot: ConnectionSlot, value: String?) = synchronized(lock) {
        protect {
            val edit = prefs.edit()
            if (value == null) edit.remove(slot.name) else {
                val bytes = value.toByteArray()
                require(bytes.size in 1..3500)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.ENCRYPT_MODE, key(true))
                cipher.updateAAD(aad(slot))
                require(cipher.iv.size == 12)
                edit.putString(slot.name, Base64.encodeToString(cipher.iv + cipher.doFinal(bytes), Base64.NO_WRAP))
            }
            if (!edit.commit()) throw GeneralSecurityException()
        }
    }

    private fun key(create: Boolean): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(alias, null) as? SecretKey)?.let { return it }
        if (!create) throw GeneralSecurityException()
        val params = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).setRandomizedEncryptionRequired(true).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply { init(params) }.generateKey()
    }

    private fun aad(slot: ConnectionSlot) = "nextup:connections:v1:${slot.name}".toByteArray()
    private inline fun <T> protect(work: () -> T): T = try { work() } catch (_: Exception) {
        throw ProviderFailure(FailureKind.Unavailable)
    }
    private companion object {
        const val alias = "nextup.android.connections.v1"
        val lock = Any()
    }
}

internal fun TrialReceipt.encoded(): String =
    JSONObject().put("token", token).put("expiresAt", expiresAt.toEpochMilli() / 1000.0).toString()

internal fun String.receipt(): TrialReceipt? = runCatching {
    val row = JSONObject(this)
    val token = row.string("token")?.takeIf { it.matches(Regex("[A-Za-z0-9._-]{20,256}")) } ?: return null
    TrialReceipt(token, expiry(row))
}.getOrNull()
