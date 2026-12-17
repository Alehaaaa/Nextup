package com.alehaaaa.nextup.android.updates

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import com.alehaaaa.nextup.android.BuildConfig
import java.io.File
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

internal sealed interface InstallStage {
    data object Idle : InstallStage
    data class Downloading(val read: Long, val total: Long) : InstallStage
    data object Verifying : InstallStage
    data object Submitted : InstallStage
    data class Confirmation(val intent: Intent, val presented: Boolean = false) : InstallStage
    data object Finished : InstallStage
    data class Error(val message: String) : InstallStage
}

internal object UpdateInstallCoordinator {
    private const val statusAction = "com.alehaaaa.nextup.android.trial.INSTALL_STATUS"
    private const val prefsName = "nextup_update_install"
    private const val sessionKey = "session"
    private const val versionKey = "version"
    private val worker = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val mutableStage = MutableStateFlow<InstallStage>(InstallStage.Idle)
    val stage = mutableStage.asStateFlow()
    private var operation: Job? = null
    private var transfer: UpdateTransfer? = null
    private var sessionId: Int? = null

    fun canInstall(context: Context) = runCatching { context.packageManager.canRequestPackageInstalls() }.getOrDefault(false)

    fun reconcile(context: Context) {
        if (stage.value != InstallStage.Idle || operation?.isActive == true || sessionId != null) return
        val prefs = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
        val old = prefs.getInt(sessionKey, -1)
        if (old < 0) return
        if (BuildConfig.VERSION_CODE >= prefs.getInt(versionKey, Int.MAX_VALUE)) {
            clearSession(context, InstallStage.Idle)
        } else {
            // The one-time confirmation Intent may have belonged to the old process.
            // A new explicit Update now abandons only the known old session before retrying.
            mutableStage.value = InstallStage.Error("The previous installation didn’t finish. Check for updates and try again.")
        }
    }

    fun begin(context: Context, release: UpdateResult.Available) {
        if (operation?.isActive == true || stage.value is InstallStage.Confirmation || stage.value is InstallStage.Submitted) return
        val app = context.applicationContext
        if (!canInstall(app)) {
            mutableStage.value = InstallStage.Error("Allow app installs from Nextup, then try again.")
            return
        }
        mutableStage.value = InstallStage.Downloading(0, -1)
        val download = UpdateTransfer().also { transfer = it }
        operation = worker.launch {
            var temp: File? = null
            var owned: Int? = null
            var committed = false
            val installer = app.packageManager.packageInstaller
            try {
                withContext(Dispatchers.IO) {
                    val prefs = app.getSharedPreferences(prefsName, Context.MODE_PRIVATE)
                    val previous = prefs.getInt(sessionKey, -1)
                    if (previous != -1) {
                        runCatching { installer.abandonSession(previous) }
                        prefs.edit().remove(sessionKey).remove(versionKey).apply()
                    }
                    val dir = File(app.cacheDir, "android-update").apply { mkdirs() }
                    dir.listFiles()?.filter { it.name.startsWith("nextup-") }?.forEach { it.delete() }
                    File.createTempFile("nextup-", ".apk", dir).also { temp = it }.let { apk ->
                        runInterruptible {
                            downloadUpdate(release, apk, download) { read, total -> mutableStage.value = InstallStage.Downloading(read, total) }
                            mutableStage.value = InstallStage.Verifying
                            verifyUpdateApk(app, release, apk)
                            if (Thread.currentThread().isInterrupted) throw InterruptedException()
                            owned = stageInstall(installer, apk)
                        }
                    }
                }
                val id = checkNotNull(owned)
                sessionId = id
                withContext(Dispatchers.IO) {
                    check(app.getSharedPreferences(prefsName, Context.MODE_PRIVATE).edit()
                        .putInt(sessionKey, id).putInt(versionKey, release.code).commit())
                }
                mutableStage.value = InstallStage.Submitted
                val intent = Intent(app, UpdateInstallStatusReceiver::class.java).setAction(statusAction)
                val mutable = if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
                val pending = PendingIntent.getBroadcast(app, id, intent, mutable or PendingIntent.FLAG_UPDATE_CURRENT)
                // Android sends the user-confirmation Intent back through this explicit, private callback.
                withContext(Dispatchers.IO) { installer.openSession(id).use { it.commit(pending.intentSender) } }
                committed = true
            } catch (e: CancellationException) {
                mutableStage.value = InstallStage.Idle
                throw e
            } catch (_: InvalidUpdate) {
                mutableStage.value = InstallStage.Error("The update couldn’t be verified. Nothing was installed.")
            } catch (_: Exception) {
                mutableStage.value = InstallStage.Error("Couldn’t complete the update. Check your connection and try again.")
            } finally {
                if (!committed) {
                    (owned ?: sessionId)?.let { runCatching { installer.abandonSession(it) } }
                    sessionId = null
                    app.getSharedPreferences(prefsName, Context.MODE_PRIVATE).edit().remove(sessionKey).remove(versionKey).apply()
                }
                transfer = null
                temp?.delete()
            }
        }
    }

    fun cancel() {
        if (stage.value is InstallStage.Downloading) {
            val current = transfer
            operation?.cancel()
            if (current != null) worker.launch(Dispatchers.IO) { runCatching { current.cancel() } }
        }
    }

    fun resetMessage() {
        if (stage.value is InstallStage.Error || stage.value is InstallStage.Finished) mutableStage.value = InstallStage.Idle
    }

    fun cancelPending(context: Context) {
        if (operation?.isActive == true || stage.value !is InstallStage.Confirmation && stage.value !is InstallStage.Submitted) return
        val id = sessionId ?: return
        if (runCatching { context.packageManager.packageInstaller.abandonSession(id) }.isSuccess)
            clearSession(context, InstallStage.Error("Installation cancelled. You can try again."))
    }

    private fun stageInstall(installer: PackageInstaller, apk: File): Int {
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(APP_ID)
        params.setSize(apk.length())
        if (Build.VERSION.SDK_INT >= 31) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        val session = installer.createSession(params)
        try {
            installer.openSession(session).use {
                it.openWrite("base.apk", 0, apk.length()).use { output ->
                    apk.inputStream().use { input -> input.copyTo(output) }
                    it.fsync(output)
                }
            }
        } catch (e: Exception) {
            runCatching { installer.abandonSession(session) }
            throw e
        }
        return session
    }

    // Only call from the visible update screen; never start installer UI from a background receiver.
    fun openConfirmation(context: Context) {
        val confirmation = mutableStage.value as? InstallStage.Confirmation ?: return
        mutableStage.value = confirmation.copy(presented = true)
        try { context.startActivity(confirmation.intent) }
        catch (_: Exception) {
            sessionId?.let { runCatching { context.packageManager.packageInstaller.abandonSession(it) } }
            clearSession(context, InstallStage.Error("Android couldn’t open its installer on this device."))
        }
    }

    private fun clearSession(context: Context, next: InstallStage) {
        sessionId = null
        context.getSharedPreferences(prefsName, Context.MODE_PRIVATE).edit().remove(sessionKey).remove(versionKey).apply()
        mutableStage.value = next
    }

    @Suppress("DEPRECATION")
    fun receive(context: Context, intent: Intent) {
        val expected = context.getSharedPreferences(prefsName, Context.MODE_PRIVATE).getInt(sessionKey, -1)
        if (intent.action != statusAction || expected < 0 ||
            intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != expected) return
        sessionId = expected
        when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    else intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                if (confirm == null) {
                    runCatching { context.packageManager.packageInstaller.abandonSession(expected) }
                    clearSession(context, InstallStage.Error("Android didn’t supply an install prompt. Please try again."))
                } else mutableStage.value = InstallStage.Confirmation(confirm)
            }
            PackageInstaller.STATUS_SUCCESS -> clearSession(context, InstallStage.Finished)
            PackageInstaller.STATUS_FAILURE_ABORTED ->
                clearSession(context, InstallStage.Error("Installation cancelled. You can try again."))
            PackageInstaller.STATUS_FAILURE_BLOCKED ->
                clearSession(context, InstallStage.Error("Android blocked this update. Check this device’s app install settings."))
            else -> clearSession(context, InstallStage.Error("Android couldn’t install the update. Please try again."))
        }
    }
}

class UpdateInstallStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = UpdateInstallCoordinator.receive(context, intent)
}
