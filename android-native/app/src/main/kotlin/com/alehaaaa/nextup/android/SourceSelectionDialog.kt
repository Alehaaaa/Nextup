package com.alehaaaa.nextup.android

import android.net.Uri
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.text.style.TextOverflow
import com.alehaaaa.nextup.android.playback.PlaybackTarget
import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.launch

@Composable
internal fun SourceSelectionDialog(
    target: PlaybackTarget,
    tv: Boolean,
    hub: ProviderHub,
    pickerUnavailable: Boolean,
    onDismiss: () -> Unit,
    onFile: () -> Unit,
    onConnections: () -> Unit,
    onPlay: (Uri) -> Unit,
) {
    val context = LocalContext.current
    val definitions = remember(context) { InstalledProviders(context) }
    val client = remember { TitleSources() }
    val query = remember(target) { SourceQuery.from(target.key) }
    var status by remember(target) { mutableStateOf("Checking enabled sources…") }
    var streams by remember(target) { mutableStateOf<List<TitleSource>>(emptyList()) }
    var checking by remember(target) { mutableStateOf(false) }
    var ready by remember(target) { mutableStateOf<List<Pair<ConnectionSlot, CloudFile>>>(emptyList()) }
    var active by remember(target) { mutableStateOf<Int?>(null) }
    var hasPersonalAllDebrid by remember(target) { mutableStateOf(false) }
    var sentHashes by remember(target) { mutableStateOf(emptySet<String>()) }
    var submittedItems by remember(target) { mutableStateOf<Map<String, CloudItem>>(emptyMap()) }
    var confirmSend by remember(target) { mutableStateOf<TitleSource.Magnet?>(null) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(hub) {
        hasPersonalAllDebrid = sourceAttempt { hub.key(ConnectionSlot.ALL_DEBRID) != null } == true
    }
    LaunchedEffect(query, definitions) {
        if (query == null) {
            status = "This title has no supported IMDb title or episode ID."
            return@LaunchedEffect
        }
        try {
            val definition = definitions.readEnabled("torrentio")
            if (definition == null) status = "No supported provider is enabled. Install Torrentio in Settings → Providers."
            else {
                streams = client.fetch(definition, query)
                status = if (streams.isEmpty()) "Torrentio didn’t return a compatible source for this title."
                    else "Choose a direct stream or check for a matching file already in your debrid library. Checking your library won’t add anything to your account."
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            status = "Torrentio couldn’t load sources. You can still choose a local file."
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Sources") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(status)
                if (pickerUnavailable) Text("This device has no video file picker.")
                if (checking) Text("Checking your personal debrid library…")
                LazyColumn(Modifier.heightIn(max = if (tv) 250.dp else 310.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    itemsIndexed(streams) { index, source ->
                        val kind = if (source is TitleSource.Direct) "Direct" else "Torrent"
                        SourceButton("$kind · ${source.label}", tv, !checking) {
                            when (source) {
                                is TitleSource.Direct -> onPlay(Uri.parse(source.url.toASCIIString()))
                                is TitleSource.Magnet -> if (query != null) {
                                    active = index
                                    ready = emptyList()
                                    checking = true
                                    scope.launch {
                                        val matches = mutableListOf<Pair<ConnectionSlot, CloudFile>>()
                                        for (slot in listOf(ConnectionSlot.ALL_DEBRID, ConnectionSlot.REAL_DEBRID, ConnectionSlot.TORBOX)) {
                                            val item = sourceAttempt {
                                                val acknowledged = if (slot == ConnectionSlot.ALL_DEBRID) submittedItems[source.hash] else null
                                                if (acknowledged != null) {
                                                    if (hub.submittedPersonalAllDebridIsReady(acknowledged)) acknowledged else null
                                                } else if (hub.key(slot) == null) null
                                                else hub.ready(slot).singleOrNull { it.infoHash == source.hash }
                                            } ?: continue
                                            val file = sourceAttempt { exactReadyFile(query, hub.files(slot, item)) } ?: continue
                                            matches += slot to file
                                        }
                                        ready = matches
                                        checking = false
                                        status = if (matches.isEmpty())
                                            if (source.hash in submittedItems) "No matching file is ready yet. Choose the source again to recheck."
                                            else "No unambiguous ready file matched in your connected personal debrid libraries."
                                        else "Ready in your debrid library. Choose a file to play."
                                    }
                                }
                            }
                        }
                        if (active == index && !checking && ready.isEmpty() && source is TitleSource.Magnet &&
                            hasPersonalAllDebrid && source.hash !in sentHashes) {
                            SourceButton("Send to my AllDebrid…", tv, true) { confirmSend = source }
                        }
                        if (active == index) itemsReady(ready, tv, !checking) { (slot, file) ->
                            checking = true
                            scope.launch {
                                val link = sourceAttempt { hub.openReadyFile(slot, file) }
                                checking = false
                                if (link != null) onPlay(Uri.parse(link.toASCIIString()))
                                else status = "This debrid file couldn’t be opened. Try again or choose another source."
                            }
                        }
                    }
                }
            }
        },
        confirmButton = { Pill("Choose video file", tv, click = onFile) },
        dismissButton = { Pill("Connections", tv, click = onConnections) },
    )
    confirmSend?.let { source ->
        AlertDialog(
            onDismissRequest = { confirmSend = null },
            title = { Text("Send to your AllDebrid account?") },
            text = { Text("Only the selected torrent will be sent. If it isn’t ready, AllDebrid may queue a download on your account. Only continue if you have the right to access this source.") },
            dismissButton = { Pill("Cancel", tv) { confirmSend = null } },
            confirmButton = { Pill("Send selected source", tv) {
                confirmSend = null
                if (query != null && !checking && source.hash !in sentHashes) {
                    // Once attempted, don't automatically retry an upload whose result may have been lost.
                    sentHashes = sentHashes + source.hash
                    checking = true
                    scope.launch {
                        val submitted = sourceAttempt { hub.sendSelectedToPersonalAllDebrid(source.hash) }
                        val slot = ConnectionSlot.ALL_DEBRID
                        if (submitted != null) submittedItems = submittedItems + (source.hash to submitted.item)
                        val file = if (submitted?.ready == true) sourceAttempt {
                            exactReadyFile(query, hub.files(slot, submitted.item))
                        } else null
                        ready = file?.let { listOf(slot to it) }.orEmpty()
                        status = when {
                            submitted == null -> "AllDebrid didn’t confirm the request. Check your AllDebrid library before sending it again."
                            !submitted.ready -> "AllDebrid accepted the source. Choose the source again here to check if it’s ready, or open your AllDebrid library later."
                            file == null -> "AllDebrid reports this source ready, but no unambiguous video matched this title or episode."
                            else -> "Ready in your AllDebrid library. Choose the file to play."
                        }
                        checking = false
                    }
                }
            } },
        )
    }

}

@Composable
private fun itemsReady(files: List<Pair<ConnectionSlot, CloudFile>>, tv: Boolean, enabled: Boolean, onReady: (Pair<ConnectionSlot, CloudFile>) -> Unit) {
    files.forEach { entry ->
        SourceButton("Play ready file · ${entry.first.label}", tv, enabled) { onReady(entry) }
    }
}


@OptIn(androidx.tv.material3.ExperimentalTvMaterial3Api::class)
@Composable
private fun SourceButton(label: String, tv: Boolean, enabled: Boolean, onClick: () -> Unit) {
    if (tv) androidx.tv.material3.Button(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth()) {
        androidx.tv.material3.Text(label, maxLines = 2, overflow = TextOverflow.Ellipsis)
    } else androidx.compose.material3.OutlinedButton(onClick = onClick, enabled = enabled, modifier = Modifier.fillMaxWidth()) {
        Text(label, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}
