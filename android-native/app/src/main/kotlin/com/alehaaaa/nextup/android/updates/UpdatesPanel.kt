package com.alehaaaa.nextup.android.updates

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.alehaaaa.nextup.android.BuildConfig
import com.alehaaaa.nextup.android.Pill
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun UpdatesPanel(tv: Boolean, updates: AndroidTrialUpdates = remember { AndroidTrialUpdates() }, compact: Boolean = false) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val installer = UpdateInstallCoordinator
    val install by installer.stage.collectAsState()
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateFlow.collectAsState()
    var checking by remember { mutableStateOf(false) }
    var outcome by remember { mutableStateOf<UpdateResult?>(null) }
    var askingToInstall by rememberSaveable { mutableStateOf<Int?>(null) }
    var permissionNote by remember { mutableStateOf<String?>(null) }
    var showManual by rememberSaveable { mutableStateOf(false) }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) {
        val requestedCode = askingToInstall
        askingToInstall = null
        if (requestedCode != null) {
            if (installer.canInstall(context)) {
                checking = true
                scope.launch {
                    try {
                        val checked = updates.check(BuildConfig.VERSION_CODE, Build.VERSION.SDK_INT)
                        outcome = checked
                        if (checked is UpdateResult.Available && checked.code == requestedCode)
                            installer.begin(context, checked)
                    } catch (e: CancellationException) { throw e }
                    catch (_: Exception) { outcome = UpdateResult.Unavailable }
                    finally { checking = false }
                }
            } else permissionNote = "Allow installs from Nextup in Android Settings to update inside the app."
        }
    }
    fun install(release: UpdateResult.Available) {
        permissionNote = null
        showManual = false
        if (installer.canInstall(context)) installer.begin(context, release)
        else {
            askingToInstall = release.code
            try {
                permission.launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.fromParts("package", context.packageName, null)))
            } catch (_: Exception) {
                askingToInstall = null
                showManual = true
                permissionNote = "Android didn’t open the install permission screen. This device may restrict app installs."
            }
        }
    }
    LaunchedEffect(context) { installer.reconcile(context) }
    // A user initiated this update on this screen. Launch the OS prompt here, not from a broadcast
    // or when the app is in the background. The explicit Continue button remains if handoff is delayed.
    LaunchedEffect(install, lifecycle) {
        if (lifecycle == Lifecycle.State.RESUMED && (install as? InstallStage.Confirmation)?.presented == false)
            installer.openConfirmation(context)
    }
    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (!compact) Text("Android Trial updates", style = MaterialTheme.typography.titleLarge)
        Text("Installed: ${BuildConfig.VERSION_NAME}")
        when (val state = install) {
            is InstallStage.Downloading -> {
                val percent = if (state.total > 0) (state.read.toDouble() / state.total).toFloat().coerceIn(0f, 1f) else null
                Text(if (percent == null) "Downloading update…" else "Downloading update… ${(percent * 100).toInt()}%")
                if (percent == null) LinearProgressIndicator(Modifier.fillMaxWidth())
                else LinearProgressIndicator(progress = { percent }, modifier = Modifier.fillMaxWidth())
                Pill("Cancel download", tv) { installer.cancel() }
            }
            InstallStage.Verifying -> Text("Verifying the signed update…")
            InstallStage.Submitted -> {
                Text("Preparing the Android install prompt…")
                Pill("Cancel installation", tv) { installer.cancelPending(context) }
            }
            is InstallStage.Confirmation -> {
                Text("Confirm the update in Android’s installer.")
                Pill("Continue installation", tv) { installer.openConfirmation(context) }
                Pill("Cancel installation", tv) { installer.cancelPending(context) }
            }
            else -> {
                if (state is InstallStage.Error) Text(state.message)
                if (state == InstallStage.Finished) Text("Update installed.")
                permissionNote?.let { Text(it) }
                Pill(if (checking) "Checking…" else "Check for updates", tv) {
                    if (checking) return@Pill
                    checking = true
                    installer.resetMessage()
                    outcome = null
                    permissionNote = null
                    scope.launch {
                        try { outcome = updates.check(BuildConfig.VERSION_CODE, Build.VERSION.SDK_INT) }
                        catch (e: CancellationException) { throw e }
                        catch (_: Exception) { outcome = UpdateResult.Unavailable }
                        finally { checking = false }
                    }
                }
                when (val result = outcome) {
                    null -> Unit
                    UpdateResult.NoRelease -> Text("No Android Trial release has been published yet.")
                    UpdateResult.Current -> Text("You’re up to date.")
                    UpdateResult.UnsupportedDevice -> Text("The new release needs a newer Android version.")
                    UpdateResult.Unavailable -> Text("Couldn’t check the release channel. Try again later.")
                    is UpdateResult.Available -> {
                        Text("Version ${result.name} is available.")
                        Pill("Update now", tv, primary = true) { if (askingToInstall == null) install(result) }
                        Text("Nextup downloads the update. Android asks before installing it.", style = MaterialTheme.typography.bodySmall)
                        if (showManual) {
                            Pill("Open release as a fallback", tv) {
                                runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(result.releasePage.toString()))) }
                            }
                            SelectionContainer { Text(result.releasePage.toString(), style = MaterialTheme.typography.bodySmall) }
                        }
                    }
                }
            }
        }
    }
}
