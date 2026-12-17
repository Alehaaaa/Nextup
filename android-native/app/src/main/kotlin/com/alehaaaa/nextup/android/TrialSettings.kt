package com.alehaaaa.nextup.android

import android.content.Context
import android.net.Uri
import android.text.format.DateFormat
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.providers.*
import com.alehaaaa.nextup.android.updates.UpdatesPanel
import java.util.Date
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject

internal class AndroidPreferences(context: Context) {
    private val prefs = context.getSharedPreferences("nextup_android_library", Context.MODE_PRIVATE)
    private val flags = mutableStateMapOf<String, Boolean>()
    var welcomed: Boolean
        get() = prefs.getBoolean("welcomed", false)
        set(value) { prefs.edit().putBoolean("welcomed", value).apply() }

    fun flag(key: String, default: Boolean): Boolean = flags[key] ?: prefs.getBoolean(key, default)
    fun set(key: String, value: Boolean) { flags[key] = value; prefs.edit().putBoolean(key, value).apply() }

    fun savedTitles(): List<CinemaTitle> = runCatching {
        JSONArray(prefs.getString("watchlist", "[]") ?: "[]").objects(500).mapNotNull { json ->
            val kind = CinemaKind.entries.firstOrNull { it.path == json.string("type") } ?: return@mapNotNull null
            parseCinemaTitle(kind, json)
        }
    }.getOrDefault(emptyList())

    fun saveTitles(titles: List<CinemaTitle>) {
        val array = JSONArray()
        titles.takeLast(500).forEach {
            array.put(JSONObject().put("id", it.id).put("type", it.kind.path).put("name", it.name)
                .put("releaseInfo", it.year).put("description", it.description).put("poster", it.poster)
                .put("background", it.backdrop).put("genres", JSONArray(it.genres)).put("runtime", it.runtime)
                .put("imdbRating", it.imdb).put("certification", it.certification))
        }
        prefs.edit().putString("watchlist", array.toString()).apply()
    }
}

@Composable
internal fun TrialSettings(section: String?, tv: Boolean, hub: ProviderHub, cinemeta: Cinemeta,
                           preferences: AndroidPreferences, open: (String) -> Unit, welcome: () -> Unit,
                           clips: () -> Unit, changed: () -> Unit, play: (String, Uri) -> Unit) {
    val scope = rememberCoroutineScope()
    Column(Modifier.widthIn(max = 680.dp).fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        when (section) {
            null -> {
                SettingGroup("App") {
                    SettingRow("Home", "Home Rows, Title Details", tv, icon = "Home") { open("Home") }
                    SettingRow("Playback", "Video and player controls", tv, icon = "Playback") { open("Playback") }
                    SettingRow("Sources & Filters", "Playback source selection", tv, icon = "Sources & Filters") { open("Sources & Filters") }
                    SettingRow("Downloads", null, tv, icon = "Downloads") { open("Downloads") }
                    SettingRow("Ratings", "Shown on title pages", tv, icon = "Ratings") { open("Ratings") }
                }
                SettingGroup("Connections") {
                    SettingRow("Connections", "Debrid, trackers, metadata and sync", tv, icon = "Connections") { open("Connections") }
                }
                SettingGroup("Content") {
                    SettingRow("Addons", "Cinemeta installed", tv, icon = "Addons") { open("Addons") }
                    SettingRow("Providers", null, tv, icon = "Search") { open("Providers") }
                }
                SettingGroup("Storage") { SettingRow("Saved Answers and Artwork", null, tv) { open("Storage") } }
                SettingGroup("About") {
                    SettingRow("Version", BuildConfig.VERSION_NAME, tv) { open("About") }
                    UpdatesPanel(tv, compact = true)
                    SettingRow("Trial Access", "30-day private trial", tv) { open("Trial Access") }
                    SettingRow("Welcome", "Show setup again", tv, indicator = "›", click = welcome)
                }
            }
            "Home" -> {
                SettingGroup("Home Rows") {
                    SettingFlag("Spotlight", "homeSpotlight", true, preferences, tv)
                    SettingFlag("Continue Watching", "homeContinue", true, preferences, tv)
                    SettingFlag("Watchlist", "homeWatchlist", true, preferences, tv)
                    SettingFlag("Popular Movies", "homeMovies", true, preferences, tv)
                    SettingFlag("Popular Series", "homeSeries", true, preferences, tv)
                }
                SettingGroup("Quick Access") {
                    SettingFlag("Pin Clips", "pinClips", true, preferences, tv)
                    Hint("Shows Clips next to Settings on Home.")
                    SettingRow("Open Clips", "Trailers from the Cinemeta catalog", tv, icon = "Clips", click = clips)
                }
                SettingGroup("Title Details") {
                    SettingFlag("Hide Spoilers", "hideSpoilers", false, preferences, tv)
                    Hint("Hides episode titles and stills for episodes you haven’t started.")
                }
            }
            "Connections" -> {
                ConnectionsPanel(hub, tv, change = changed, play = play)
                SettingGroup("Trackers") {
                    Hint("Trakt, Simkl and MDBList aren’t connected on Android yet.")
                }
                SettingGroup("Sync") { SettingRow("Nextup Sync", null, tv) { open("Sync") } }
            }
            "Trial Access" -> SettingGroup("Private trial") { TrialInviteForm(hub, tv, changed) }
            "Ratings" -> SettingGroup("Shown on Title Pages") {
                SettingFlag("IMDb", "rating-IMDb", true, preferences, tv)
                SettingFlag("Rotten Tomatoes", "rating-Rotten Tomatoes", true, preferences, tv)
                SettingFlag("Metacritic", "rating-Metacritic", true, preferences, tv)
                Hint("Cinemeta supplies IMDb where available. Connect OMDb for more ratings.")
            }
            "Addons" -> SettingGroup("Installed") {
                Text("Cinemeta", style = MaterialTheme.typography.titleMedium)
                Hint("Built in and enabled. Provides movies, series, search and episode information without an account.")
                Hint("Installing additional add-ons isn’t supported on Android yet.")
            }
            "Providers" -> SettingGroup("Providers") {
                Hint("Cinemeta is preinstalled for catalogs and metadata. Manage your own debrid and metadata services in Connections.")
                SettingRow("Connections", null, tv) { open("Connections") }
            }
            "Storage" -> SettingGroup("Storage") {
                var cleared by remember { mutableStateOf(false) }
                SettingRow("Clear Cinemeta cache", null, tv, indicator = "") {
                    scope.launch { cinemeta.clearCache(); cleared = true }
                }
                Hint(if (cleared) "Cinemeta cache cleared. Your Watchlist and playback positions are kept."
                    else "Nextup keeps recent catalog and episode information for offline browsing.")
            }
            "About" -> SettingGroup("About") {
                UpdatesPanel(tv, compact = true)
                Hint("An unofficial fork of Debrify, not affiliated with the Debrify project.")
            }
            "Playback" -> SettingGroup("Playback") {
                Hint("Android currently plays local videos and compatible ready files from connected debrid accounts. Swift’s autoplay, skip intro, and audio and subtitle preferences aren’t available here yet.")
            }
            "Sources & Filters" -> SettingGroup("Sources & Filters") {
                Hint("Automatic source matching and Swift’s quality, codec, file size and keyword filters aren’t available on Android yet.")
                SettingRow("Connections", null, tv) { open("Connections") }
            }
            "Downloads" -> SettingGroup("Downloads") {
                Hint("Download queues and automatic downloads aren’t available on Android yet. You can play an existing video from your device.")
            }
            "Sync" -> SettingGroup("Nextup Sync") {
                Hint("WebDAV sync isn’t available on Android yet. Your Watchlist and playback positions stay on this device.")
            }
        }
    }
}

@Composable
private fun SettingFlag(label: String, key: String, default: Boolean, prefs: AndroidPreferences, tv: Boolean) {
    val checked = prefs.flag(key, default)
    SettingRow(label, null, tv, indicator = if (checked) "On" else "Off", role = Role.Switch, checked = checked) {
        prefs.set(key, !checked)
    }
}

@Composable
internal fun SettingGroup(title: String, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Text(title, Modifier.padding(start = 4.dp).semantics { heading() }, color = MaterialTheme.colorScheme.onSurfaceVariant,
            style = MaterialTheme.typography.labelLarge)
        Surface(shape = RoundedCornerShape(20.dp), color = MaterialTheme.colorScheme.surfaceContainer,
            contentColor = MaterialTheme.colorScheme.onSurface) {
            Column(Modifier.fillMaxWidth().padding(10.dp), verticalArrangement = Arrangement.spacedBy(4.dp), content = content)
        }
    }
}

@Composable
internal fun SettingRow(title: String, detail: String?, tv: Boolean, indicator: String = "›",
                        modifier: Modifier = Modifier, role: Role = Role.Button, checked: Boolean = false, icon: String? = null, click: () -> Unit) {
    var focused by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(12.dp)
    val color = MaterialTheme.colorScheme.onSurface
    val behavior = if (role == Role.Switch) Modifier.then(
        Modifier.toggleable(value = checked, role = Role.Switch, onValueChange = { click() })) else Modifier.clickable(role = role, onClick = click)
    Row(modifier.fillMaxWidth().heightIn(min = 49.dp).onFocusChanged { focused = it.isFocused }.clip(shape)
        .background(if (tv && focused) MaterialTheme.colorScheme.primary.copy(alpha = .17f) else MaterialTheme.colorScheme.surfaceContainer)
        .border(2.dp, if (tv && focused) MaterialTheme.colorScheme.primary else ColorTransparent, shape)
        .then(behavior).padding(horizontal = 12.dp, vertical = 7.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (icon != null) CompositionLocalProvider(LocalContentColor provides MaterialTheme.colorScheme.primary) { NavMark(icon) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, color = color, style = MaterialTheme.typography.titleMedium)
            if (detail != null) Hint(detail)
        }
        if (indicator.isNotBlank()) Text(indicator, color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelLarge)
    }
}

private val ColorTransparent = androidx.compose.ui.graphics.Color.Transparent

@Composable
private fun Hint(value: String) {
    Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyMedium)
}

@Composable
internal fun TrialWelcome(tv: Boolean, hub: ProviderHub, dismiss: () -> Unit, open: (String) -> Unit, changed: () -> Unit) {
    val startFocus = remember { FocusRequester() }
    val screenInsets = if (tv) Modifier.padding(horizontal = 44.dp, vertical = 23.dp)
        else Modifier.safeDrawingPadding().imePadding().padding(horizontal = 24.dp)
    Surface(Modifier.fillMaxSize(), color = MaterialTheme.colorScheme.background, contentColor = MaterialTheme.colorScheme.onBackground) {
        BoxWithConstraints(Modifier.fillMaxSize().testTag("trialWelcome").then(screenInsets), contentAlignment = Alignment.TopCenter) {
            val spread = maxWidth >= 740.dp && tv
            Column(Modifier.widthIn(max = if (spread) 1040.dp else 500.dp).fillMaxHeight().fillMaxWidth()) {
                Row(Modifier.fillMaxWidth().padding(top = if (tv) 0.dp else 8.dp), horizontalArrangement = Arrangement.End) {
                    if (tv) Pill("Skip", true, click = dismiss) else TextButton(onClick = dismiss) { Text("Skip") }
                }
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()).padding(vertical = 8.dp),
                    verticalArrangement = Arrangement.spacedBy(20.dp)) {
                    if (spread) Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(44.dp)) {
                        WelcomeHeader(Modifier.weight(1f), centered = false)
                        Column(Modifier.weight(1.15f)) { WelcomeOptions(hub, tv, open, changed) }
                    } else {
                        WelcomeHeader(Modifier.fillMaxWidth(), centered = true)
                        WelcomeOptions(hub, tv, open, changed)
                    }
                }
                Surface(color = MaterialTheme.colorScheme.background) {
                    if (tv) {
                        Row(Modifier.fillMaxWidth().padding(top = 12.dp), horizontalArrangement = Arrangement.Center) {
                            Pill("Start Watching", true, Modifier.focusRequester(startFocus).testTag("welcomeStart"), primary = true, click = dismiss)
                        }
                    } else {
                        Button(onClick = dismiss, modifier = Modifier.fillMaxWidth().padding(top = 10.dp, bottom = 10.dp)
                            .heightIn(min = 50.dp).testTag("welcomeStart")) { Text("Start Watching") }
                    }
                }
            }
        }
    }
    LaunchedEffect(tv) { if (tv) { withFrameNanos { }; runCatching { startFocus.requestFocus() } } }
}

@Composable
private fun WelcomeHeader(modifier: Modifier, centered: Boolean) {
    Column(modifier.padding(top = 8.dp), verticalArrangement = Arrangement.spacedBy(12.dp),
        horizontalAlignment = if (centered) Alignment.CenterHorizontally else Alignment.Start) {
        Image(painterResource(R.drawable.nextup_icon), null, Modifier.size(66.dp).clip(RoundedCornerShape(18.dp)))
        Text("Welcome to Nextup", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold,
            modifier = Modifier.semantics { heading() },
            textAlign = if (centered) androidx.compose.ui.text.style.TextAlign.Center else androidx.compose.ui.text.style.TextAlign.Start)
        Text("Browse movies and shows right away. Connect your services now or set them up later in Settings.",
            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge,
            textAlign = if (centered) androidx.compose.ui.text.style.TextAlign.Center else androidx.compose.ui.text.style.TextAlign.Start)
    }
}

@Composable
private fun WelcomeOptions(hub: ProviderHub, tv: Boolean, open: (String) -> Unit, changed: () -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        SettingGroup("Trial Access") {
            Column(Modifier.fillMaxWidth().padding(10.dp)) { TrialInviteForm(hub, tv, changed, collapsed = true) }
        }
        SettingGroup("Optional Setup") {
            SettingRow("Connect your services", "Debrid, TMDB and OMDb", tv, icon = "Connections") { open("Connections") }
            SettingRow("Cinemeta is ready", "Movies, series and search without an account", tv, icon = "Discover") { open("Addons") }
        }
    }
}

@Composable
private fun TrialInviteForm(hub: ProviderHub, tv: Boolean, changed: () -> Unit, collapsed: Boolean = false) {
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var expanded by remember { mutableStateOf(!collapsed) }
    var code by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var activated by remember { mutableStateOf<String?>(null) }
    var status by remember { mutableStateOf<String?>(null) }
    fun expires(receipt: TrialReceipt) = "Trial ends ${DateFormat.getDateFormat(context).format(Date.from(receipt.expiresAt))}."
    LaunchedEffect(hub) {
        if (hub.supportsTrial) {
            try { activated = hub.trialStatus()?.let(::expires) }
            catch (e: CancellationException) { throw e }
            catch (e: ProviderFailure) { status = e.providerMessage() }
        }
    }
    fun activate() {
        if (busy) return
        if (!validInviteFormat(code)) { status = "Enter a valid trial code."; return }
        val entered = code
        busy = true; status = null
        scope.launch {
            try { activated = expires(hub.activateInvite(entered)); code = ""; changed() }
            catch (e: CancellationException) { throw e }
            catch (e: Exception) {
                status = if (e is ProviderFailure && e.kind in setOf(FailureKind.Credentials, FailureKind.Rejected))
                    "That trial code wasn’t accepted." else e.providerMessage()
            }
            finally { busy = false }
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text("30-day private trial", style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurface)
        when {
            activated != null -> Hint(activated.orEmpty())
            !hub.supportsTrial -> Hint("Invite activation isn’t available in this build. You can still browse or connect your own accounts.")
            !expanded -> {
                Hint("Have an invite? Use your private trial code.")
                Pill("Redeem Invite", tv) { expanded = true }
            }
            else -> {
                OutlinedTextField(code, { code = it.take(64).uppercase(java.util.Locale.ROOT); status = null }, label = { Text("Trial code") },
                    enabled = !busy, singleLine = true, visualTransformation = PasswordVisualTransformation(),
                    keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false,
                        keyboardType = androidx.compose.ui.text.input.KeyboardType.Password, imeAction = androidx.compose.ui.text.input.ImeAction.Done),
                    keyboardActions = androidx.compose.foundation.text.KeyboardActions(onDone = { activate() }),
                    isError = status != null, modifier = Modifier.fillMaxWidth().testTag("trialInvite"))
                Pill(if (busy) "Activating…" else "Activate Trial", tv, click = ::activate)
            }
        }
        status?.let { Hint(it) }
    }
}
