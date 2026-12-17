package com.alehaaaa.nextup.android.providers

import androidx.compose.foundation.layout.*
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.Pill
import com.alehaaaa.nextup.android.SettingGroup
import com.alehaaaa.nextup.android.SettingRow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

@Composable
internal fun ProvidersCatalogPanel(tv: Boolean) {
    val context = LocalContext.current.applicationContext
    val storage = remember(context) { InstalledProviders(context) }
    val catalog = remember { ProvidersCatalog() }
    val scope = rememberCoroutineScope()
    var installed by remember { mutableStateOf(emptyList<InstalledDefinition>()) }
    var available by remember { mutableStateOf(emptyList<ProviderListing>()) }
    var query by remember { mutableStateOf("") }
    var refresh by remember { mutableIntStateOf(0) }
    var loading by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var active by remember { mutableStateOf(false) }
    var selected by remember { mutableStateOf<ProviderListing?>(null) }
    var message by remember { mutableStateOf("") }

    LaunchedEffect(storage) { installed = storage.list() }
    LaunchedEffect(refresh) {
        loading = true
        failed = false
        try { available = catalog.catalog() }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { failed = true }
        finally { loading = false }
    }

    fun change(action: suspend () -> String) {
        if (active) return
        active = true
        scope.launch {
            try { message = action(); installed = storage.list() }
            catch (e: CancellationException) { throw e }
            catch (_: Exception) { message = "Couldn’t save this provider. Check the connection and try again." }
            finally { active = false }
        }
    }

    SettingGroup("Installed") {
        if (installed.isEmpty()) Text("No providers installed.")
        installed.forEach { row ->
            Row(Modifier.fillMaxWidth(), verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                SettingRow(row.provider.name, row.capabilities.ifBlank { null }, tv, indicator = if (row.enabled) "On" else "Off",
                    modifier = Modifier.weight(1f), role = Role.Switch, checked = row.enabled) {
                    change {
                        storage.setEnabled(row.provider.id, !row.enabled)
                        if (row.enabled) "Provider disabled." else "Provider enabled."
                    }
                }
                Pill("Manage", tv, small = true, label = "Manage ${row.provider.name}") {
                    if (!active) selected = row.provider
                }
            }
        }
        Text("Torrentio sources appear under Play when installed and enabled. Other provider definitions can be managed here, but don’t supply playback sources yet.")
    }
    SettingGroup("Available") {
        Text("Live catalog shared with Swift.")
        OutlinedTextField(query, { query = it.take(100) }, label = { Text("Search providers") },
            singleLine = true, modifier = Modifier.fillMaxWidth())
        if (loading) Text("Loading providers…")
        if (failed) Text("Couldn’t load the providers catalog.")
        if (!loading) Pill(if (failed) "Retry" else "Refresh", tv) { refresh++ }
        val filtered = available.filter {
            it.name.contains(query.trim(), ignoreCase = true) || it.id.contains(query.trim(), ignoreCase = true)
        }
        if (!loading && !failed && filtered.isEmpty()) Text("No matching providers.")
        filtered.forEach { entry ->
            val exists = installed.any { it.provider.id == entry.id }
            SettingRow(entry.name, if (exists) "Installed" else null, tv,
                indicator = if (exists) "Manage" else "Get") {
                if (!active) selected = entry
            }
        }
        if (active) Text("Saving provider…")
        if (message.isNotBlank()) Text(message)
    }
    selected?.let { entry ->
        val exists = installed.any { it.provider.id == entry.id }
        val published = available.firstOrNull { it.id == entry.id }
        AlertDialog(onDismissRequest = { selected = null },
            title = { Text(entry.name) },
            text = { Text("Provider definitions are downloaded from the catalog shared with Swift and saved on this device.") },
            confirmButton = {
                if (published != null) Pill(if (exists) "Update" else "Install", tv) {
                    selected = null
                    change {
                        storage.save(published, catalog.definition(published))
                        if (exists) "Provider updated." else "Provider installed."
                    }
                }
            },
            dismissButton = {
                Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (exists) Pill("Remove", tv) {
                        selected = null
                        change { storage.remove(entry.id); "Provider removed." }
                    }
                    Pill("Cancel", tv) { selected = null }
                }
            })
    }
}
