package com.alehaaaa.nextup.android.sync

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.Pill
import com.alehaaaa.nextup.android.SettingGroup
import java.text.DateFormat
import java.util.Date

@Composable
internal fun NativeSyncSettings(sync: AndroidNextupSync, tv: Boolean) {
    val status by sync.status.collectAsState()
    var preset by rememberSaveable { mutableStateOf(SyncPreset.CloudEurope) }
    var endpoint by rememberSaveable { mutableStateOf("") }
    var username by remember { mutableStateOf("") }
    var password by remember { mutableStateOf("") }
    var folder by rememberSaveable { mutableStateOf("Debrify") }

    SettingGroup("Nextup Sync") {
        Column(Modifier.fillMaxWidth().padding(4.dp), verticalArrangement = Arrangement.spacedBy(9.dp)) {
            if (status.preset != null) {
                Text(status.preset!!.display, style = MaterialTheme.typography.titleMedium)
                status.folder?.let { Text("Folder: $it") }
                status.lastSync?.let { Text("Last checked: ${DateFormat.getDateTimeInstance().format(Date(it))}") }
                if (status.busy) Text("Syncing…")
                else Pill("Sync Now", tv) { sync.syncNow() }
                Pill("Sign Out", tv) { sync.disconnect() }
            } else {
                Text("Use the same account and folder as the Swift app.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (status.busy) Text("Checking your existing Nextup profile…")
                else {
                    SyncPreset.entries.forEach { server ->
                        Pill(server.display, tv, chosen = preset == server) { preset = server }
                    }
                    if (preset == SyncPreset.Custom) OutlinedTextField(endpoint, { endpoint = it.take(1024) },
                        label = { Text("HTTPS server address") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Uri), modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(username, { username = it.take(260) },
                        label = { Text(if (preset == SyncPreset.Custom) "Username" else "Email") }, singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = if (preset == SyncPreset.Custom) KeyboardType.Text else KeyboardType.Email),
                        modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(password, { password = it.take(2048) }, label = { Text("Password or app password") },
                        singleLine = true, visualTransformation = PasswordVisualTransformation(),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password), modifier = Modifier.fillMaxWidth())
                    OutlinedTextField(folder, { folder = it.take(300) }, label = { Text("Folder") },
                        singleLine = true, modifier = Modifier.fillMaxWidth())
                    Pill("Connect", tv) {
                        sync.connect(preset, endpoint, username, folder, password)
                        password = ""
                    }
                }
            }
            status.notice?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant) }
            Text("Syncs Watchlist, playback position, Spotlight and the Clips shortcut with an existing native profile. "
                + "Old local resume points are kept; they join sync when you play again here. "
                + "Provider keys, source filters and other settings are not copied.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
