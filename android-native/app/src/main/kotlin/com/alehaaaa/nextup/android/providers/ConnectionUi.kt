package com.alehaaaa.nextup.android.providers

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.Pill
import com.alehaaaa.nextup.android.SettingGroup
import com.alehaaaa.nextup.android.SettingRow
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private suspend inline fun <T> providerAttempt(block: () -> T): Result<T> = try { Result.success(block()) }
catch (e: CancellationException) { throw e }
catch (e: Exception) { Result.failure(e) }

@Composable
internal fun ConnectionsPanel(hub: ProviderHub, tv: Boolean, change: () -> Unit, play: (String, android.net.Uri) -> Unit) {
    var selected by remember { mutableStateOf<ConnectionSlot?>(null) }
    var secret by remember { mutableStateOf("") }
    var connected by remember { mutableStateOf(emptySet<ConnectionSlot>()) }
    var trialSlots by remember { mutableStateOf(emptySet<ConnectionSlot>()) }
    var note by remember { mutableStateOf<String?>(null) }
    var library by remember { mutableStateOf(emptyList<CloudItem>()) }
    var libraryFor by remember { mutableStateOf<ConnectionSlot?>(null) }
    var selectedFiles by remember { mutableStateOf<CloudItem?>(null) }
    var files by remember { mutableStateOf(emptyList<CloudFile>()) }
    var busy by remember { mutableStateOf(false) }
    var refresh by remember { mutableIntStateOf(0) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(hub, refresh) {
        connected = ConnectionSlot.entries.filter {
            providerAttempt { hub.connected(it) }.getOrDefault(false)
        }.toSet()
        trialSlots = providerAttempt { hub.metadataTrialSlots() }.getOrDefault(emptySet())
    }

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        if (busy) Text("Checking connection…", Modifier.testTag("connectionChecking"))
        note?.let { Text(it, Modifier.testTag("connectionStatus")) }
        val groups = listOf(
            "Debrid" to listOf(ConnectionSlot.ALL_DEBRID, ConnectionSlot.REAL_DEBRID, ConnectionSlot.TORBOX),
            "Metadata" to listOf(ConnectionSlot.TMDB, ConnectionSlot.OMDB),
        )
        groups.forEach { (heading, slots) -> SettingGroup(heading) {
            slots.forEach { slot ->
                val linked = slot in connected
                val trial = slot in trialSlots
                SettingRow(
                    title = when {
                        linked -> "Replace ${slot.label} key"
                        trial -> slot.label
                        else -> "Connect ${slot.label}"
                    },
                    detail = when {
                        linked -> "Connected"
                        trial -> "Trial active · add your own key"
                        else -> null
                    }, tv = tv,
                ) {
                    if (!busy) { selected = slot; secret = "" }
                }
                if (linked) Row(Modifier.padding(horizontal = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    Pill("Disconnect", tv, label = "Disconnect ${slot.label}") {
                        if (busy) return@Pill
                        busy = true
                        scope.launch {
                            try {
                                note = providerAttempt {
                                    hub.disconnect(slot)
                                    "${slot.label} disconnected."
                                }.getOrElse { it.providerMessage() }
                                if (libraryFor == slot) {
                                    library = emptyList(); libraryFor = null; selectedFiles = null; files = emptyList()
                                }
                                refresh++
                                change()
                            } finally { busy = false }
                        }
                    }
                }
                if (linked && slot.debrid() != null) Pill("Ready files", tv, label = "${slot.label} ready files") {
                    if (busy) return@Pill
                    busy = true
                    scope.launch {
                        libraryFor = slot
                        library = emptyList()
                        selectedFiles = null
                        files = emptyList()
                        try {
                            note = providerAttempt {
                                library = hub.ready(slot)
                                if (library.isEmpty()) "No ready items." else "${library.size} ready items."
                            }.getOrElse { it.providerMessage() }
                        } finally { busy = false }
                    }
                }
                if (linked && libraryFor == slot) library.take(20).forEach { item ->
                    Pill(item.name, tv) {
                        if (busy) return@Pill
                        busy = true
                        selectedFiles = item
                        files = emptyList()
                        scope.launch {
                            try {
                                note = providerAttempt {
                                    files = hub.files(slot, item)
                                    if (files.isEmpty()) "No files listed." else "${files.size} files listed."
                                }.getOrElse { it.providerMessage() }
                            } finally { busy = false }
                        }
                    }
                    if (selectedFiles == item) files.take(40).forEach { file ->
                        val playable = file.name.substringAfterLast('.', "").lowercase() in setOf("mp4", "mkv", "webm", "m4v", "ts", "mov", "avi")
                        if (!playable) Text(file.name)
                        else Pill(file.name.substringAfterLast('/'), tv) {
                            if (busy) return@Pill
                            busy = true
                            scope.launch {
                                try {
                                    providerAttempt { hub.openReadyFile(slot, file) }.fold(onSuccess = {
                                        play(file.name.substringAfterLast('/'), android.net.Uri.parse(it.toString()))
                                    }, onFailure = { note = it.providerMessage() })
                                } finally { busy = false }
                            }
                        }
                    }
                }
            }
        } }
        Text("Personal keys stay on this device. Checking a connection doesn’t upload or delete any files.",
            style = MaterialTheme.typography.bodySmall)
    }

    selected?.let { slot ->
        AlertDialog(
            onDismissRequest = { selected = null; secret = "" },
            title = { Text("${slot.label} connection") },
            text = {
                OutlinedTextField(secret, { secret = it.take(2048) }, singleLine = true,
                    modifier = Modifier.fillMaxWidth().testTag("connectionCredential"),
                    label = { Text(when (slot) {
                        ConnectionSlot.TMDB -> "API Read Access Token"
                        else -> "API key or token"
                    }) },
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                    visualTransformation = PasswordVisualTransformation())
            },
            confirmButton = {
                Pill("Check and save", tv) {
                    if (secret.isBlank() || busy) return@Pill
                    val entered = secret
                    secret = ""
                    selected = null
                    busy = true
                    note = null
                    scope.launch {
                        try {
                            note = providerAttempt {
                                val account = hub.connect(slot, entered)
                                if (account?.premium == false) "${slot.label} connected. A premium plan isn’t active."
                                else "${slot.label} connected."
                            }.getOrElse { it.providerMessage() }
                            refresh++
                            change()
                        } finally { busy = false }
                    }
                }
            },
            dismissButton = { Pill("Cancel", tv) { selected = null; secret = "" } },
        )
    }
}

@Composable
internal fun LiveCatalogPanel(hub: ProviderHub, tv: Boolean, query: String?, connectionChange: Int) {
    var items by remember { mutableStateOf(emptyList<CatalogEntry>()) }
    var selected by remember { mutableStateOf<CatalogEntry?>(null) }
    var detail by remember { mutableStateOf<CatalogDetails?>(null) }
    var scores by remember { mutableStateOf(emptyList<ScoreValue>()) }
    var season by remember { mutableStateOf<Int?>(null) }
    var episodes by remember { mutableStateOf(emptyList<EpisodeInfo>()) }
    var catalogStatus by remember { mutableStateOf<String?>(null) }
    var detailStatus by remember { mutableStateOf<String?>(null) }
    var seasonStatus by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(query, hub, connectionChange) {
        items = emptyList()
        selected = null
        catalogStatus = if (query?.isBlank() == true) "Search for a film or series on TMDB." else "Loading TMDB…"
        if (query?.isBlank() == true) return@LaunchedEffect
        if (query != null) delay(275)
        val loaded = providerAttempt {
            val session = hub.metadataSession() ?: throw ProviderFailure(FailureKind.Credentials)
            if (query == null) session.client.trending(session.token) else session.client.search(query, session.token)
        }
        items = loaded.getOrDefault(emptyList())
        catalogStatus = loaded.fold({ if (it.isEmpty()) "No matching titles." else null }, { it.providerMessage() })
    }
    LaunchedEffect(selected, hub, connectionChange) {
        detail = null
        scores = emptyList()
        season = null
        episodes = emptyList()
        detailStatus = null
        val title = selected ?: return@LaunchedEffect
        detailStatus = "Loading title…"
        val data = providerAttempt {
            val session = hub.metadataSession() ?: throw ProviderFailure(FailureKind.Credentials)
            session.client.details(title, session.token)
        }
        detail = data.getOrNull()
        detailStatus = data.exceptionOrNull()?.providerMessage()
        season = detail?.seasons?.firstOrNull { it > 0 } ?: detail?.seasons?.firstOrNull()
        detail?.imdbId?.let { imdb -> scores = providerAttempt { hub.ratings(imdb) }.getOrDefault(emptyList()) }
    }
    LaunchedEffect(detail?.entry, season, connectionChange) {
        episodes = emptyList()
        seasonStatus = null
        val current = detail?.entry ?: return@LaunchedEffect
        val number = season ?: return@LaunchedEffect
        seasonStatus = "Loading episodes…"
        val data = providerAttempt {
            val session = hub.metadataSession() ?: throw ProviderFailure(FailureKind.Credentials)
            session.client.episodes(current.id, number, session.token)
        }
        episodes = data.getOrDefault(emptyList())
        seasonStatus = data.fold({ if (it.isEmpty()) "No episodes listed." else null }, { it.providerMessage() })
    }

    Column(verticalArrangement = Arrangement.spacedBy(9.dp), modifier = Modifier.testTag("liveCatalog")) {
        Text(if (query == null) "Trending on TMDB" else "TMDB results", style = MaterialTheme.typography.titleMedium)
        catalogStatus?.let { Text(it) }
        val selection = selected
        if (selection == null) {
            items.take(20).forEach { entry ->
                val label = listOfNotNull(entry.title, entry.year).joinToString(" · ")
                Pill(label, tv) { selected = entry }
            }
        } else {
            Pill("Back to results", tv) { selected = null }
            Text(selection.title, style = MaterialTheme.typography.headlineSmall)
            detailStatus?.let { Text(it) }
            detail?.let { value ->
                val entry = value.entry
                listOfNotNull(entry.year, value.genres.joinToString(" · ").takeIf(String::isNotBlank)).joinToString(" · ")
                    .takeIf(String::isNotBlank)?.let { Text(it) }
                if (scores.isNotEmpty()) Text(scores.joinToString("   ") { "${it.name} ${it.display}" })
                else entry.vote?.let { Text("TMDB $it / 10") }
                entry.synopsis?.let { Text(it) }
                if (value.seasons.isNotEmpty()) {
                    Text("Seasons", style = MaterialTheme.typography.titleMedium)
                    value.seasons.take(12).chunked(if (tv) 5 else 3).forEach { row ->
                        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                            row.forEach { number -> Pill(if (number == 0) "Specials" else "Season $number", tv, chosen = season == number) { season = number } }
                        }
                    }
                    seasonStatus?.let { Text(it) }
                    episodes.take(40).forEach { Text("E${it.number} · ${it.title}") }
                }
            }
        }
    }
}
