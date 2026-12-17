package com.alehaaaa.nextup.android.updates

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.BuildConfig
import com.alehaaaa.nextup.android.Pill
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun UpdatesPanel(tv: Boolean, updates: AndroidTrialUpdates = remember { AndroidTrialUpdates() }, compact: Boolean = false) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var checking by remember { mutableStateOf(false) }
    var noBrowser by remember { mutableStateOf(false) }
    var outcome by remember { mutableStateOf<UpdateResult?>(null) }
    Column(verticalArrangement = Arrangement.spacedBy(7.dp)) {
        if (!compact) Text("Android Trial updates", style = MaterialTheme.typography.titleLarge)
        Text("Installed: ${BuildConfig.VERSION_NAME}")
        Pill(if (checking) "Checking…" else "Check for updates", tv) {
            if (checking) return@Pill
            checking = true
            outcome = null
            noBrowser = false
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
                Pill("Open GitHub release", tv) {
                    try {
                        context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(result.releasePage.toString())))
                    } catch (_: ActivityNotFoundException) {
                        noBrowser = true
                    } catch (_: SecurityException) {
                        noBrowser = true
                    }
                }
                if (tv || noBrowser) SelectionContainer { Text(result.releasePage.toString()) }
                Text("Download the APK from the release. Android will ask before installing.", style = MaterialTheme.typography.bodySmall)
            }
        }
    }
}
