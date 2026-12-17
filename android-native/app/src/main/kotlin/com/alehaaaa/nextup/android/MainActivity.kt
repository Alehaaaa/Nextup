package com.alehaaaa.nextup.android

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import com.alehaaaa.nextup.android.sync.AndroidNextupSync
import com.alehaaaa.nextup.android.sync.LocalNextupSync
import android.app.UiModeManager
import android.content.res.Configuration
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import android.net.Uri
import androidx.compose.ui.layout.ContentScale
import coil.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.delay
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.layout.layout
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalContext
import com.alehaaaa.nextup.android.playback.*
import com.alehaaaa.nextup.android.providers.*
import com.alehaaaa.nextup.android.updates.UpdatesPanel
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlinx.coroutines.launch
import androidx.tv.material3.MaterialTheme as TelevisionTheme
import androidx.tv.material3.darkColorScheme as televisionColors
import androidx.tv.material3.Surface as TvSurface
import androidx.tv.material3.ClickableSurfaceDefaults as TvActionDefaults
import androidx.tv.material3.ExperimentalTvMaterial3Api

private val Ink = Color(0xFF101116)
private val Paper = Color(0xFFF8F6FB)
private val Muted = Color(0xFFC3C1CB)
private val Tint = Color(0xFFD5BFFF)
private val Glass = Color(0xCC292935)

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val tv = getSystemService(UiModeManager::class.java).currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        if (!tv) enableEdgeToEdge()
        setContent { NextupAppUi(tv) }
    }
}

@Composable
internal fun NextupAppUi(tv: Boolean, providerOverride: ProviderHub? = null, catalogOverride: Cinemeta? = null,
                         showWelcome: Boolean? = null) {
    val context = LocalContext.current
    val providers = remember(context, providerOverride) { providerOverride ?: ProviderHub.production(context) }
    val cinemeta = remember(context, catalogOverride) { catalogOverride ?: Cinemeta.production(context) }
    val settings = remember(context) { AndroidPreferences(context) }
    val resume = remember(context) { PreferenceResumeStore(context) }
    val resumeStore: ResumeStore = resume
    val sync = remember(context, settings, resume) {
        AndroidNextupSync(context, object : LocalNextupSync {
            override fun watchlist() = settings.savedTitles()
            override fun setWatchlist(items: List<CinemaTitle>) = settings.saveTitles(items)
            override fun setFlag(flag: String, value: Boolean) = settings.setFromSync(flag, value)
            override val resume: ResumeStore = resumeStore
        })
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    DisposableEffect(sync, lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            when (event) {
                Lifecycle.Event.ON_RESUME -> sync.foreground(true)
                Lifecycle.Event.ON_PAUSE -> sync.foreground(false)
                else -> Unit
            }
        }
        lifecycle.addObserver(observer)
        sync.foreground(lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED))
        onDispose { lifecycle.removeObserver(observer); sync.foreground(false) }
    }
    DisposableEffect(sync, settings) {
        settings.onFlagEdited = sync::recordFlag
        onDispose { settings.onFlagEdited = null; sync.close() }
    }
    MaterialTheme(colorScheme = darkColorScheme(primary = Tint, background = Ink, onBackground = Paper, surface = Ink,
        onSurface = Paper, onSurfaceVariant = Muted, surfaceContainer = Color(0xFF202029))) {
        Surface(color = Ink, contentColor = Paper) {
            if (tv) TelevisionTheme(colorScheme = televisionColors(primary = Tint)) {
                NextupLibrary(true, providers, cinemeta, settings, resume, sync, showWelcome)
            } else NextupLibrary(false, providers, cinemeta, settings, resume, sync, showWelcome)
        }
    }
}

private data class Title(val media: CinemaTitle, val ratings: List<Score> = emptyList()) {
    val id get() = media.key
    val name get() = media.name
    val year get() = media.year
    val length get() = media.episodes.map { it.season }.distinct().count { it > 0 }.let {
        if (it > 0) "$it " + if (it == 1) "Season" else "Seasons" else media.runtime.orEmpty()
    }
    val genres get() = media.genres.joinToString(" · ")
    val description get() = media.description
}
private data class Score(val provider: String, val value: String, val icon: Int)
private val phoneDestinations = listOf("Home", "Discover", "Search", "Downloads")
private val televisionDestinations = listOf("Home", "Discover", "Downloads")

private suspend fun <T> attempt(block: suspend () -> T): T? = try { block() }
catch (e: CancellationException) { throw e }
catch (_: Exception) { null }

@Composable
private fun NextupLibrary(tv: Boolean, providers: ProviderHub, cinemeta: Cinemeta,
                          settings: AndroidPreferences, resume: ResumeStore, sync: AndroidNextupSync, showWelcome: Boolean?) {
    var route by rememberSaveable { mutableStateOf("Home") }
    var subsection by rememberSaveable { mutableStateOf<String?>(null) }
    var welcome by rememberSaveable { mutableStateOf(showWelcome ?: !settings.welcomed) }
    val detailPages = remember { mutableStateListOf<MetadataPage>() }
    val detailState = rememberSaveableStateHolder()
    val peopleCache = remember { PeopleMetadataCache() }
    val detailReturnFocus = remember { mutableStateMapOf<Long, String>() }
    var nextDetailId by rememberSaveable { mutableLongStateOf(0) }
    val detailPage = detailPages.lastOrNull()
    val selected = (detailPage as? MetadataPage.Title)?.media
    val personPage = detailPage as? MetadataPage.Person
    var detailed by remember { mutableStateOf<CinemaTitle?>(null) }
    var metaFailed by remember { mutableStateOf(false) }
    var extraScores by remember { mutableStateOf<List<ScoreValue>>(emptyList()) }
    var focusKey by rememberSaveable { mutableStateOf("") }
    var page by rememberSaveable { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    var savedItems by remember { mutableStateOf(settings.savedTitles()) }
    val syncView by sync.status.collectAsState()
    LaunchedEffect(syncView.localRevision) { savedItems = settings.savedTitles() }
    var movies by remember { mutableStateOf<List<CinemaTitle>>(emptyList()) }
    var shows by remember { mutableStateOf<List<CinemaTitle>>(emptyList()) }
    var loads by remember { mutableIntStateOf(0) }
    var connectionChange by remember { mutableIntStateOf(0) }
    var liveTmdb by remember { mutableStateOf(false) }
    var browsingTmdb by rememberSaveable { mutableStateOf(false) }
    var underlyingRoute by rememberSaveable { mutableStateOf("Home") }
    val clipsPinned = settings.flag("pinClips", true)
    var loading by remember { mutableStateOf(true) }
    var catalogFailed by remember { mutableStateOf(false) }
    var searchItems by remember { mutableStateOf<List<CinemaTitle>>(emptyList()) }
    var searching by remember { mutableStateOf(false) }
    var searchFailed by remember { mutableStateOf(false) }
    var pendingSource by remember { mutableStateOf<PlaybackTarget?>(null) }
    var picking by remember { mutableStateOf<PlaybackTarget?>(null) }
    var playing by remember { mutableStateOf<Pair<PlaybackTarget, Uri>?>(null) }
    var sourceError by remember { mutableStateOf(false) }
    val pickFile = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val target = picking
        picking = null
        if (uri != null && target != null) {
            pendingSource = null
            playing = target to uri
        }
    }
    LaunchedEffect(cinemeta, loads) {
        loading = true
        catalogFailed = false
        supervisorScope {
            val m = async { attempt { cinemeta.catalog(CinemaKind.Movie) } }
            val t = async { attempt { cinemeta.catalog(CinemaKind.Series) } }
            val movieResult = m.await()
            val showResult = t.await()
            movieResult?.let { movies = it }
            showResult?.let { shows = it }
            catalogFailed = movieResult == null || showResult == null
        }
        loading = false
    }
    LaunchedEffect(route, query, cinemeta) {
        searchItems = emptyList(); searchFailed = false
        searching = route == "Search" && query.isNotBlank()
        if (!searching) return@LaunchedEffect
        delay(300)
        supervisorScope {
            val m = async { attempt { cinemeta.catalog(CinemaKind.Movie, query) } }
            val t = async { attempt { cinemeta.catalog(CinemaKind.Series, query) } }
            val a = m.await(); val b = t.await()
            searchItems = a.orEmpty() + b.orEmpty()
            searchFailed = a == null || b == null
        }
        searching = false
    }
    LaunchedEffect(providers, connectionChange) {
        liveTmdb = attempt { providers.metadataSession() != null } ?: false
    }
    LaunchedEffect(selected?.key, cinemeta, loads) {
        val item = selected ?: return@LaunchedEffect
        detailed = null; metaFailed = false
        detailed = attempt { cinemeta.details(item) }
        metaFailed = detailed == null
    }
    LaunchedEffect(selected?.key, providers, connectionChange) {
        extraScores = emptyList()
        selected?.let { extraScores = attempt { providers.ratings(it.id) }.orEmpty() }
    }
    fun display(item: CinemaTitle, extra: List<ScoreValue> = emptyList()): Title {
        val values = extra.associate { it.name to it.display }
        val ordered = listOfNotNull(
            (values["IMDb"] ?: item.imdb)?.let { Score("IMDb", it, R.drawable.rating_imdb) },
            values["Rotten Tomatoes"]?.let { Score("Rotten Tomatoes", it, R.drawable.rating_rt) },
            values["Metacritic"]?.let { Score("Metacritic", it, R.drawable.rating_meta) },
        )
        return Title(item, ordered.filter { settings.flag("rating-${it.provider}", true) })
    }

    val title = selected?.let { item -> display(detailed?.takeIf { it.key == item.key } ?: item, extraScores) }
    val spotlight = (shows.take(3) + movies.take(3)).map { display(it) }
    val saved = savedItems.map { it.key }
    val heroFocus = remember { FocusRequester() }
    val detailFocus = remember { FocusRequester() }
    val searchFocus = remember { FocusRequester() }
    val settingsFocus = remember { FocusRequester() }
    val spotlightInfoFocus = remember { FocusRequester() }
    val railFocus = remember { FocusRequester() }
    val homeState = rememberLazyListState()
    fun closeDetails() {
        detailPages.removeLastOrNull()?.let {
            detailState.removeState(it.index)
            detailReturnFocus.remove(it.index)
        }
    }
    fun clearDetails() { while (detailPages.isNotEmpty()) closeDetails() }
    fun open(item: Title, key: String) {
        clearDetails()
        focusKey = key
        extraScores = emptyList()
        detailed = null
        metaFailed = false
        detailPages += MetadataPage.Title(item.media, ++nextDetailId)
    }
    fun rememberReturnFocus(tag: String) {
        detailPage?.let { detailReturnFocus[it.index] = tag }
    }
    fun openLinkedTitle(item: CinemaTitle, returnTag: String) {
        rememberReturnFocus(returnTag)
        extraScores = emptyList()
        detailed = null
        metaFailed = false
        detailPages += MetadataPage.Title(item, ++nextDetailId)
    }
    fun toggle(item: Title) {
        savedItems = if (item.id in saved) savedItems.filterNot { it.key == item.id } else savedItems + item.media
        settings.saveTitles(savedItems)
        sync.recordWatchlist(item.media, savedItems.any { it.key == item.id })
    }
    fun source(item: Title, episode: CinemaEpisode? = null) {
        val resumeKey = resume.latest(item.id)
        if (item.media.kind == CinemaKind.Series && episode == null && resumeKey == null) {
            if (selected == null) open(item, "spotlight")
            return
        }
        val key = episode?.let { PlaybackKey(item.id, it.season, it.number) } ?: resumeKey ?: PlaybackKey(item.id)
        pendingSource = PlaybackTarget(key, item.name, key.season?.let { "S$it E${key.episode}" }, media = item.media)
    }
    fun go(destination: String, section: String? = null) {
        if (destination in setOf("Settings", "Clips") && route in phoneDestinations) underlyingRoute = route
        clearDetails()
        route = destination; subsection = section; browsingTmdb = false; focusKey = ""
    }
    fun closePanel() { go(underlyingRoute) }
    fun finishWelcome(section: String? = null) {
        settings.welcomed = true; welcome = false
        if (section != null) go("Settings", section)
    }
    playing?.let { (target, uri) ->
        val factory = remember(uri) { PlaybackEngineFactory { context, events -> PlatformMediaEngine(context, events, uri) } }
        PlayerScreen(target, tv, resume, factory, onProgress = sync::recordProgress, onExit = { playing = null })
        return
    }
    if (welcome) {
        BackHandler { finishWelcome() }
        TrialWelcome(tv, providers, dismiss = { finishWelcome() }, open = { finishWelcome(it) }) { connectionChange++ }
        return
    }
    BackHandler(detailPage != null || route != "Home") {
        when {
            detailPage != null -> closeDetails()
            subsection != null -> subsection = null
            route in setOf("Settings", "Clips") -> closePanel()
            else -> go("Home")
        }
    }
    pendingSource?.let { target ->
        SourceSelectionDialog(
            target, tv, providers, sourceError,
            onDismiss = { pendingSource = null; sourceError = false },
            onFile = {
                try { picking = target; pickFile.launch(arrayOf("video/*")) }
                catch (_: android.content.ActivityNotFoundException) { picking = null; sourceError = true }
            },
            onConnections = { pendingSource = null; sourceError = false; go("Settings", "Connections") },
            onPlay = { uri -> pendingSource = null; sourceError = false; playing = target to uri },
        )
    }
    BoxWithConstraints(Modifier.fillMaxSize().background(Ink)) {
        val pageHeight = maxHeight
        val landscape = maxWidth > maxHeight
        val heroHeight = if (tv) (pageHeight * .72f).coerceAtLeast(310.dp)
            else if (landscape) 400.dp else (pageHeight * .80f).coerceAtLeast(475.dp)
        val detailsHeight = when {
            tv -> (pageHeight * .52f).coerceAtLeast(270.dp)
            landscape -> 325.dp
            else -> (pageHeight * .72f).coerceAtLeast(480.dp)
        }
        val panel = route in setOf("Settings", "Clips")
        val showBottomBar = !tv && detailPage == null && !panel &&
            WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current) == 0
        val nav = 22.dp
        val side = if (tv) 44.dp else 20.dp
        Scaffold(
            modifier = Modifier.fillMaxSize().then(if (tv) Modifier else Modifier.imePadding()),
            containerColor = Ink,
            contentWindowInsets = if (tv) WindowInsets(0, 0, 0, 0)
                else WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom + WindowInsetsSides.Horizontal),
            bottomBar = {
                if (showBottomBar) {
                    NavigationBar(Modifier.testTag("bottomNavigation"), containerColor = Ink, tonalElevation = 0.dp) {
                        phoneDestinations.forEach { destination ->
                            NavigationBarItem(selected = destination == route, onClick = { go(destination) },
                                icon = { NavMark(destination) }, label = { Text(destination, maxLines = 1, fontSize = 10.sp) },
                                colors = NavigationBarItemDefaults.colors(indicatorColor = Color(0xFF3B2D58), selectedIconColor = Tint, selectedTextColor = Paper, unselectedIconColor = Muted, unselectedTextColor = Muted))
                        }
                    }
                }
            },
        ) { innerPadding ->
            // The scroll viewport ends above the measured bar. With no bar, Scaffold
            // supplies the remaining system inset instead. Do not guess its height.
            Box(Modifier.fillMaxSize().padding(innerPadding).consumeWindowInsets(innerPadding).clipToBounds()) {
                if (personPage != null) {
                    detailState.SaveableStateProvider(personPage.index) {
                        PersonPage(personPage.person, providers, connectionChange, peopleCache, detailReturnFocus[personPage.index],
                            tv, side, navigateBack = ::closeDetails,
                            onTitle = ::openLinkedTitle, backControl = { modifier -> BackAction(tv, modifier, ::closeDetails) })
                    }
                } else if (title != null && detailPage is MetadataPage.Title) {
                    detailState.SaveableStateProvider(detailPage.index) {
                        val seasons = title.media.episodes.map { it.season }.distinct()
                        var selectedSeason by rememberSaveable { mutableStateOf(resume.latest(title.id)?.season ?: -1) }
                        val season = selectedSeason.takeIf { it in seasons } ?: seasons.firstOrNull { it > 0 } ?: seasons.firstOrNull()
                        val defaultEpisode = chooseCatalogEpisode(title.media.episodes, season, resume.latest(title.id))
                        val detailsContext = LocalContext.current
                        fun playDetails() {
                            if (title.media.kind == CinemaKind.Series && seasons.isNotEmpty() && defaultEpisode == null) {
                                android.widget.Toast.makeText(detailsContext, "No released episodes in this season.", android.widget.Toast.LENGTH_SHORT).show()
                            } else source(title, defaultEpisode)
                        }
                        LazyColumn(Modifier.testTag("titleDetailsPage"), contentPadding = PaddingValues(bottom = nav)) {
                            item {
                                Hero(title, tv, detailsHeight, panoramic = tv || landscape, details = true, page = 0, saved = title.id in saved,
                                    play = ::playDetails, save = { toggle(title) },
                                    info = ::playDetails, back = ::closeDetails,
                                    primaryFocus = if (tv) Modifier.focusRequester(detailFocus) else Modifier)
                            }
                            if (title.media.kind == CinemaKind.Series) {
                                item { Section("Episodes", side) }
                                if (seasons.isNotEmpty()) {
                                    item {
                                        LazyRow(contentPadding = PaddingValues(horizontal = side), horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                                            items(seasons) { number ->
                                                Pill(if (number == 0) "Specials" else "Season $number", tv, chosen = season == number) { selectedSeason = number }
                                            }
                                        }
                                    }
                                    item { CinemaEpisodeRail(title.media.episodes.filter { it.season == season }, title, tv, side, settings.flag("hideSpoilers", false),
                                        watched = { resume.read(PlaybackKey(title.id, it.season, it.number)) > 0 }) { source(title, it) } }
                                } else item {
                                    if (metaFailed) Pill("Retry episode details", tv, Modifier.padding(horizontal = side)) { loads++ }
                                    else Text(if (detailed == null) "Loading episodes…" else "No episodes listed.", Modifier.padding(horizontal = side))
                                }
                            }
                            item(key = "title-people") {
                                TitlePeopleSections(title.media, providers, connectionChange, peopleCache, detailReturnFocus[detailPage.index], tv, side,
                                    onPerson = { person, tag ->
                                        rememberReturnFocus(tag)
                                        detailPages += MetadataPage.Person(person, ++nextDetailId)
                                    },
                                    onTitle = ::openLinkedTitle, onConnect = { go("Settings", "Connections") })
                            }
                        }
                    }
                } else if (route == "Home") {
                    val resumedItems = (syncView.progressTitles + savedItems + movies + shows).distinctBy { it.key }.map { display(it) }.filter { resume.latest(it.id) != null }
                    LazyColumn(state = homeState, contentPadding = PaddingValues(bottom = nav)) {
                        item(key = "spotlight") {
                            if (spotlight.isEmpty() || !settings.flag("homeSpotlight", true)) {
                                if (loading || catalogFailed) Box(Modifier.padding(start = side, end = side, top = 95.dp)) {
                                    if (loading) Text("Loading Cinemeta…")
                                    else Pill("Retry Cinemeta", tv) { loads++ }
                                } else Spacer(Modifier.height(if (tv) 76.dp else 60.dp))
                                return@item
                            }
                            val current = page.coerceIn(0, spotlight.lastIndex)
                            if (tv) {
                                val item = spotlight[current]
                                Hero(item, true, heroHeight, true, false, current, item.id in saved,
                                    play = { source(item) }, save = { toggle(item) }, info = { open(item, "spotlight") },
                                    primaryFocus = Modifier.focusRequester(heroFocus), infoFocus = Modifier.focusRequester(spotlightInfoFocus),
                                    previous = { page = (current + spotlight.lastIndex) % spotlight.size },
                                    next = { page = (current + 1) % spotlight.size }, spotlightCount = spotlight.size)
                            } else {
                                val pager = rememberPagerState(initialPage = current) { spotlight.size }
                                val scope = rememberCoroutineScope()
                                LaunchedEffect(pager) { snapshotFlow { pager.settledPage }.collect { page = it } }
                                HorizontalPager(state = pager) { index ->
                                    spotlight.getOrNull(index)?.let { item ->
                                        Hero(item, false, heroHeight, landscape, false, index, item.id in saved,
                                            play = { source(item) }, save = { toggle(item) }, info = { open(item, "spotlight") }, openArt = { open(item, "spotlight") },
                                            previous = { if (index > 0) scope.launch { pager.animateScrollToPage(index - 1) } },
                                            next = { if (index < spotlight.lastIndex) scope.launch { pager.animateScrollToPage(index + 1) } },
                                            spotlightCount = spotlight.size)
                                    }
                                }
                            }
                        }
                        if (catalogFailed && spotlight.isNotEmpty() && settings.flag("homeSpotlight", true)) item(key = "catalog-retry") {
                            Box(Modifier.padding(start = side, end = side, top = if (spotlight.isEmpty()) 95.dp else 0.dp)) {
                                if (loading) Text("Loading Cinemeta…")
                                else Pill("Retry Cinemeta", tv) { loads++ }
                            }
                        }
                        if (resumedItems.isNotEmpty() && settings.flag("homeContinue", true)) item(key = "resume") {
                            Section("Continue Watching", side)
                            MediaRail("resume", resumedItems, tv, side, true, saved, focusKey, railFocus, { open(it, "resume-${it.id}") }, ::toggle)
                        }
                        if (saved.isNotEmpty() && settings.flag("homeWatchlist", true)) item(key = "watchlist") {
                            Section("Watchlist", side)
                            MediaRail("watchlist", savedItems.map { display(it) }, tv, side, false, saved, focusKey, railFocus, { open(it, "watchlist-${it.id}") }, ::toggle)
                        }
                        if (movies.isNotEmpty() && settings.flag("homeMovies", true)) item(key = "movies") {
                            Section("Popular Movies", side)
                            MediaRail("movies", movies.map { display(it) }, tv, side, false, saved, focusKey, railFocus, { open(it, "movies-${it.id}") }, ::toggle)
                        }
                        if (shows.isNotEmpty() && settings.flag("homeSeries", true)) item(key = "series") {
                            Section("Popular Series", side)
                            MediaRail("series", shows.map { display(it) }, tv, side, false, saved, focusKey, railFocus, { open(it, "series-${it.id}") }, ::toggle)
                        }
                    }
                } else if (route == "Clips") {
                    ClipsPage(cinemeta, tv, side, providers, onBack = ::closePanel,
                        onTitle = { open(display(it), "") }, isSaved = { it.key in saved }, toggleSaved = { toggle(display(it)) })
                } else {
                    LazyColumn(Modifier.testTag("route-$route").fillMaxSize().statusBarsPadding(),
                        contentPadding = PaddingValues(top = if (tv) 76.dp else 14.dp, bottom = nav)) {
                        item {
                            if (subsection != null) Row(Modifier.padding(start = side), verticalAlignment = Alignment.CenterVertically) {
                                BackAction(tv) { subsection = null }
                                Section(subsection.orEmpty(), 12.dp)
                            } else if (panel) Row(Modifier.padding(start = side), verticalAlignment = Alignment.CenterVertically) {
                                BackAction(tv) { closePanel() }
                                Section(route, 12.dp)
                            } else Section(route, side)
                        }
                        when (route) {
                            "Search", "Discover" -> {
                                if (route == "Search") item {
                                    OutlinedTextField(query, { query = it }, label = { Text("Search titles") }, singleLine = true,
                                        modifier = Modifier.fillMaxWidth().padding(side))
                                }
                                if (liveTmdb) item {
                                    Pill(if (browsingTmdb) "Use Cinemeta" else "Use TMDB", tv, Modifier.padding(horizontal = side, vertical = 6.dp)) {
                                        browsingTmdb = !browsingTmdb
                                    }
                                }
                                if (liveTmdb && browsingTmdb) item("live-tmdb") {
                                    Box(Modifier.padding(horizontal = side, vertical = 10.dp)) {
                                        LiveCatalogPanel(providers, tv, query.takeIf { route == "Search" }, connectionChange)
                                    }
                                } else {
                                    val results = if (route == "Search") searchItems else movies + shows
                                    if ((route == "Search" && searching) || (route == "Discover" && loading)) item { Text("Loading Cinemeta…", Modifier.padding(side)) }
                                    if (route == "Search" && query.isNotBlank() && results.isEmpty() && !searching) item {
                                        Text(if (searchFailed) "Couldn’t search Cinemeta. Check your connection." else "No matching titles.", Modifier.padding(side))
                                    }
                                    if (route == "Discover" && !loading && catalogFailed) item { Pill("Retry Cinemeta", tv, Modifier.padding(horizontal = side)) { loads++ } }
                                    CinemaKind.entries.forEach { kind ->
                                        val entries = results.filter { it.kind == kind }
                                        if (entries.isNotEmpty()) item(kind.path) {
                                            Section(kind.label, side)
                                            MediaRail(kind.path, entries.map { display(it) }, tv, side, false, saved, focusKey, railFocus,
                                                { open(it, "${kind.path}-${it.id}") }, ::toggle)
                                        }
                                    }
                                }
                            }
                            "Downloads" -> item { Text("No downloads on this device.", Modifier.padding(side)) }
                            "Settings" -> item {
                                Box(Modifier.padding(horizontal = side, vertical = 10.dp)) {
                                    TrialSettings(subsection, tv, providers, cinemeta, settings, sync, { subsection = it },
                                        { welcome = true }, { go("Clips") }, { connectionChange++ }) { name, uri ->
                                        playing = PlaybackTarget(PlaybackKey("cloud-" + name.hashCode().toUInt()), name, null) to uri
                                    }
                                }
                            }
                        }
                    }
                }
                if (detailPage == null && route != "Clips") {
                    if (tv) {
                        Row(Modifier.align(Alignment.TopStart).padding(start = 44.dp, top = 19.dp), verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Image(painterResource(R.drawable.nextup_icon), null, Modifier.size(31.dp).clip(RoundedCornerShape(8.dp)))
                            Spacer(Modifier.width(6.dp))
                            televisionDestinations.forEach { destination ->
                                Pill(destination, true, chosen = destination == route, small = true) { go(destination) }
                            }
                        }
                        Row(Modifier.align(Alignment.TopEnd).padding(end = 44.dp, top = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (route == "Home" && clipsPinned) ToolbarAction("Clips", true) { go("Clips") }
                            ToolbarAction("Settings", true, Modifier.focusRequester(settingsFocus).focusProperties { right = searchFocus },
                                selected = route == "Settings") { go("Settings") }
                            ToolbarAction("Search", true, Modifier.focusRequester(searchFocus).focusProperties { left = settingsFocus },
                                selected = route == "Search") { go("Search") }
                        }
                    } else if (!panel) {
                        Row(Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(top = 5.dp, end = 16.dp),
                            horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            if (route == "Home" && clipsPinned) ToolbarAction("Clips", false) { go("Clips") }
                            ToolbarAction("Settings", false) { go("Settings") }
                        }
                    }
                }
            }
        }
    }
    LaunchedEffect(tv, detailPage?.index, route, focusKey, spotlight.isNotEmpty(), welcome) {
        if (!tv || welcome || personPage != null) return@LaunchedEffect
        withFrameNanos { }
        when {
            title != null -> if (detailReturnFocus[detailPage?.index] == null) runCatching { detailFocus.requestFocus() } else Unit
            focusKey.isNotEmpty() && focusKey != "spotlight" -> runCatching {
                if (!railFocus.requestFocus() && route == "Home") {
                    val key = focusKey.substringBefore('-')
                    val visible = homeState.layoutInfo.visibleItemsInfo.firstOrNull { it.key == key }
                    visible?.let { homeState.scrollToItem(it.index) }
                    withFrameNanos { }; railFocus.requestFocus()
                }
            }
            route == "Home" -> runCatching {
                if (focusKey == "spotlight") spotlightInfoFocus.requestFocus() else heroFocus.requestFocus()
            }
        }
    }
}

@Composable
private fun Hero(item: Title, tv: Boolean, height: androidx.compose.ui.unit.Dp, panoramic: Boolean, details: Boolean, page: Int, saved: Boolean,
                 play: () -> Unit, save: () -> Unit, info: () -> Unit, primaryFocus: Modifier = Modifier, infoFocus: Modifier = Modifier,
                 back: (() -> Unit)? = null, previous: (() -> Unit)? = null, next: (() -> Unit)? = null, openArt: (() -> Unit)? = null, spotlightCount: Int = 0) {
    val centered = !tv && !panoramic
    val tvBackdropHeight = height * (if (details) .95f else .81f)
    val tvTitleClearance = WindowInsets.statusBars.asPaddingValues().calculateTopPadding() + (if (details) 70.dp else 76.dp)
    val titleInset = when {
        tv -> 0.dp
        panoramic && details -> 67.dp
        panoramic -> 84.dp
        details -> 190.dp
        else -> 240.dp
    }
    Box(Modifier.fillMaxWidth().heightIn(min = height)) {
        val backdrop = if (tv) Modifier.fillMaxWidth().height(tvBackdropHeight).testTag("tvBackdrop") else Modifier.matchParentSize()
        Box(backdrop) {
            Artwork(item.media.backdrop ?: item.media.poster, Modifier.fillMaxSize(),
                alignment = if (panoramic) Alignment.TopCenter else Alignment.CenterEnd)
            if (!centered) Box(Modifier.matchParentSize().background(Brush.horizontalGradient(
                0f to Ink.copy(alpha = .94f), .38f to Ink.copy(alpha = .64f), .77f to Color.Transparent)))
            Box(Modifier.matchParentSize().background(Brush.verticalGradient(
                0f to Ink.copy(alpha = .44f), .22f to Color.Transparent,
                .45f to Ink.copy(alpha = if (tv) .26f else .30f), .78f to Ink.copy(alpha = if (tv) .70f else .92f), 1f to Ink)))
            if (openArt != null && !tv) Box(Modifier.fillMaxWidth().fillMaxHeight(.60f).clickable(onClick = openArt).clearAndSetSemantics {})
        }
        Column(Modifier.fillMaxWidth().heightIn(min = height).padding(start = if (tv) 44.dp else 24.dp, end = if (tv) 44.dp else 24.dp,
            top = titleInset, bottom = if (details) 13.dp else 24.dp),
            verticalArrangement = Arrangement.spacedBy(if (tv) 9.dp else 11.dp, if (tv) Alignment.Top else Alignment.Bottom),
            horizontalAlignment = if (centered) Alignment.CenterHorizontally else Alignment.Start) {
            val titlePosition = if (tv) Modifier.layout { text, constraints ->
                val measured = text.measure(constraints.copy(minHeight = 0))
                val y = ((tvBackdropHeight.toPx() - measured.height) / 2f).toInt()
                    .coerceAtLeast(tvTitleClearance.roundToPx())
                layout(measured.width, y + measured.height) { measured.placeRelative(0, y) }
            } else Modifier
            Text(item.name.uppercase(), titlePosition.testTag("heroTitle").semantics { heading() }, fontSize = if (panoramic) 50.sp else 38.sp,
                lineHeight = if (panoramic) 53.sp else 41.sp, letterSpacing = if (panoramic) 3.sp else 2.sp,
                color = Paper, fontFamily = FontFamily.Serif, fontWeight = FontWeight.Bold, textAlign = if (centered) TextAlign.Center else TextAlign.Start, maxLines = 2)
            HeroMetadata(item, inlineGenres = panoramic, centered = centered)
            RatingsRow(item.ratings)
            Text(item.description, Modifier.widthIn(max = 470.dp).testTag("heroSynopsis"), color = Paper.copy(alpha = .87f), fontSize = 14.sp,
                lineHeight = 20.sp, maxLines = 3, overflow = TextOverflow.Ellipsis, textAlign = if (centered) TextAlign.Center else TextAlign.Start)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val saveFocus = remember { FocusRequester() }
                val playTarget = remember { FocusRequester() }
                val infoTarget = remember { FocusRequester() }
                val remoteSpotlight = tv && !details
                val playKeys = if (remoteSpotlight) Modifier.focusRequester(playTarget).focusProperties { right = saveFocus }
                    .spotlightEdge(Key.DirectionLeft, previous) else Modifier
                val saveKeys = if (remoteSpotlight) Modifier.focusRequester(saveFocus)
                    .focusProperties { left = playTarget; right = infoTarget } else Modifier
                val infoKeys = if (remoteSpotlight) Modifier.focusRequester(infoTarget).focusProperties { left = saveFocus }
                    .spotlightEdge(Key.DirectionRight, next) else Modifier
                Pill("▶  Play", tv, modifier = primaryFocus.then(playKeys).width(112.dp).height(48.dp), primary = true, label = "Play", click = play)
                Pill(if (saved) "✓" else "+", tv, modifier = saveKeys.width(48.dp), label = if (saved) "Remove from watchlist" else "Add to watchlist", click = save)
                Pill(if (details) "⋯" else "ⓘ", tv, modifier = infoFocus.then(infoKeys).width(48.dp),
                    label = if (details) "Sources" else "${item.name} details", click = info)
            }
            if (!details && spotlightCount > 1) Box(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = if (tv) 6.dp else 0.dp), contentAlignment = Alignment.Center) {
                Row(Modifier.testTag("spotlightDots").semantics {
                    contentDescription = "Spotlight title ${page + 1} of $spotlightCount"
                    customActions = listOfNotNull(
                        previous?.takeIf { tv || page > 0 }?.let { CustomAccessibilityAction("Previous Spotlight title") { it(); true } },
                        next?.takeIf { tv || page < spotlightCount - 1 }?.let { CustomAccessibilityAction("Next Spotlight title") { it(); true } })
                }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    (0 until spotlightCount).forEach { p ->
                        Box(Modifier.size(width = if (p == page) 14.dp else 5.dp, height = 5.dp).clip(CircleShape).background(if (p == page) Paper else Muted.copy(alpha = .42f)))
                    }
                }
            }
        }
        if (back != null) Box(Modifier.align(Alignment.TopStart).statusBarsPadding().padding(start = if (tv) 44.dp else 16.dp, top = 10.dp)) {
            BackAction(tv, click = back)
        }
    }
}

@Composable
private fun HeroMetadata(item: Title, inlineGenres: Boolean, centered: Boolean) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp),
        horizontalAlignment = if (centered) Alignment.CenterHorizontally else Alignment.Start) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            val facts = listOf(item.year, item.length).filter(String::isNotBlank).joinToString(" · ")
            if (facts.isNotBlank()) Text(facts, color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            item.media.certification?.let {
                Text(it, Modifier.testTag("heroCertification").border(1.dp, Muted.copy(alpha = .45f), RoundedCornerShape(4.dp))
                    .padding(horizontal = 4.dp), color = Muted, fontSize = 11.sp, maxLines = 1)
            }
            if (inlineGenres && item.genres.isNotBlank()) {
                if (facts.isNotBlank()) Text("·", Modifier.clearAndSetSemantics {}, color = Muted, fontSize = 13.sp)
                Text(item.genres, Modifier.testTag("heroGenres"), color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (!inlineGenres && item.genres.isNotBlank()) Text(item.genres, Modifier.testTag("heroGenres"), color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun BackAction(tv: Boolean, modifier: Modifier = Modifier, click: () -> Unit) {
    val surface = modifier.size(if (tv) 44.dp else 48.dp).semantics { contentDescription = "Back" }
    if (tv) TvAction(surface, Glass, Paper, click) { BackChevron(androidx.tv.material3.LocalContentColor.current) }
    else Box(surface.clip(CircleShape).background(Glass).border(1.dp, Paper.copy(alpha = .12f), CircleShape)
        .clickable(role = Role.Button, onClick = click), contentAlignment = Alignment.Center) { BackChevron(Paper) }
}

@Composable
private fun BackChevron(color: Color) {
    androidx.compose.foundation.Canvas(Modifier.size(24.dp).testTag("backChevron").clearAndSetSemantics {}) {
        val stroke = 2.dp.toPx()
        val left = center.x - 3.dp.toPx()
        val right = center.x + 3.dp.toPx()
        val spread = 6.dp.toPx()
        drawLine(color, Offset(right, center.y - spread), Offset(left, center.y), stroke, cap = androidx.compose.ui.graphics.StrokeCap.Round)
        drawLine(color, Offset(left, center.y), Offset(right, center.y + spread), stroke, cap = androidx.compose.ui.graphics.StrokeCap.Round)
    }
}

// Consume only the outward D-pad key at an edge. Inward, Up and Down stay in the focus system.
private fun Modifier.spotlightEdge(outward: Key, changePage: (() -> Unit)?): Modifier =
    if (changePage == null) this else onPreviewKeyEvent { event ->
        if (event.key != outward) false else {
            if (event.type == KeyEventType.KeyDown && event.nativeKeyEvent.repeatCount == 0) changePage()
            true
        }
    }

@Composable
private fun ToolbarAction(label: String, tv: Boolean, modifier: Modifier = Modifier, selected: Boolean = false, click: () -> Unit) {
    val tap = modifier.size(if (tv) 42.dp else 48.dp).semantics { contentDescription = label; this.selected = selected }
    val background = if (selected) Color(0xFF463761) else Glass
    if (tv) TvAction(tap, background, Paper, click) {
        CompositionLocalProvider(LocalContentColor provides androidx.tv.material3.LocalContentColor.current) { NavMark(label) }
    } else Box(tap.clip(CircleShape).background(background).border(1.dp, Paper.copy(alpha = .14f), CircleShape)
        .clickable(role = Role.Button, onClick = click), contentAlignment = Alignment.Center) {
        CompositionLocalProvider(LocalContentColor provides Paper) { NavMark(label) }
    }
}

@OptIn(ExperimentalTvMaterial3Api::class)
@Composable
private fun TvAction(modifier: Modifier, background: Color, foreground: Color, click: () -> Unit, content: @Composable () -> Unit) {
    TvSurface(onClick = click, modifier = modifier.semantics { role = Role.Button },
        shape = TvActionDefaults.shape(shape = CircleShape),
        scale = TvActionDefaults.scale(focusedScale = 1f, pressedScale = 1f),
        colors = TvActionDefaults.colors(containerColor = background, contentColor = foreground,
            focusedContainerColor = Tint, focusedContentColor = Ink, pressedContainerColor = Tint, pressedContentColor = Ink)) {
        Box(Modifier.align(Alignment.Center), contentAlignment = Alignment.Center) { content() }
    }
}

@Composable
private fun RatingsRow(scores: List<Score>) {
    if (scores.isEmpty()) return
    Row(Modifier.testTag("heroRatings").horizontalScroll(rememberScrollState()),
        horizontalArrangement = Arrangement.spacedBy(16.dp), verticalAlignment = Alignment.CenterVertically) {
        scores.forEach { score ->
            Row(Modifier.clearAndSetSemantics { contentDescription = "${score.provider}: ${score.value}" },
                horizontalArrangement = Arrangement.spacedBy(5.dp), verticalAlignment = Alignment.CenterVertically) {
                Image(painterResource(score.icon), null, Modifier.size(18.dp), contentScale = ContentScale.Fit)
                Text(score.value, color = Paper, fontWeight = FontWeight.Bold, fontSize = 13.sp,
                    style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"))
            }
        }
    }
}

@Composable
private fun Section(name: String, side: androidx.compose.ui.unit.Dp) {
    Text(name, Modifier.padding(start = side, top = 11.dp, bottom = 9.dp).semantics { heading() },
        color = Paper, fontSize = 21.sp, fontWeight = FontWeight.Bold)
}

@Composable
private fun MediaRail(key: String, items: List<Title>, tv: Boolean, side: androidx.compose.ui.unit.Dp, wide: Boolean,
                      saved: List<String>, focusKey: String, focus: FocusRequester, open: (Title) -> Unit, toggle: (Title) -> Unit) {
    LazyRow(contentPadding = PaddingValues(start = side, end = side, top = 2.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items, key = { it.id }) { item ->
            val isSaved = item.id in saved
            val info = item.year
            val w = if (wide) { if (tv) 224.dp else 171.dp } else { if (tv) 140.dp else 118.dp }
            val shape = RoundedCornerShape(10.dp)
            var focused by remember { mutableStateOf(false) }
            val modifier = if (focusKey == "$key-${item.id}") Modifier.focusRequester(focus) else Modifier
            Column(modifier.width(w).onFocusChanged { focused = it.isFocused }.clip(shape)
                .border(2.dp, if (tv && focused) Tint else Color.Transparent, shape)
                .clickable { open(item) }.semantics(mergeDescendants = true) {
                    stateDescription = listOfNotNull(if (isSaved) "On watchlist" else null, info).joinToString(", ")
                    customActions = listOf(CustomAccessibilityAction(if (isSaved) "Remove from watchlist" else "Add to watchlist") { toggle(item); true })
                }) {
                Box(Modifier.fillMaxWidth().aspectRatio(if (wide) 1.78f else .67f).clip(shape)) {
                    Artwork(if (wide) item.media.backdrop ?: item.media.poster else item.media.poster, Modifier.matchParentSize())
                    if (isSaved) Text("▮", Modifier.align(Alignment.BottomEnd).padding(end = 8.dp, bottom = 4.dp).clearAndSetSemantics {}, color = Paper, fontSize = 15.sp)
                }
                Text(item.name, Modifier.padding(top = 6.dp, start = 2.dp, end = 2.dp), fontWeight = FontWeight.SemiBold, color = Paper, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(info, Modifier.padding(start = 2.dp, bottom = 5.dp).clearAndSetSemantics {}, color = Muted, fontSize = 12.sp, maxLines = 1)
            }
        }
    }
}

@Composable
internal fun Artwork(url: String?, modifier: Modifier, alignment: Alignment = Alignment.Center) {
    Box(modifier.background(Color(0xFF242331))) {
        if (url != null) AsyncImage(url, null, Modifier.matchParentSize(), contentScale = ContentScale.Crop, alignment = alignment)
    }
}

@Composable
private fun CinemaEpisodeRail(episodes: List<CinemaEpisode>, title: Title, tv: Boolean, side: androidx.compose.ui.unit.Dp,
                              hideSpoilers: Boolean, watched: (CinemaEpisode) -> Boolean, play: (CinemaEpisode) -> Unit) {
    LazyRow(contentPadding = PaddingValues(start = side, end = side, top = 8.dp, bottom = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(episodes, key = { it.number }) { episode ->
            val shape = RoundedCornerShape(10.dp)
            var focused by remember { mutableStateOf(false) }
            val hidden = hideSpoilers && !watched(episode)
            val label = if (episode.upcoming) "Episode ${episode.number}, upcoming" else "Play season ${episode.season} episode ${episode.number}"
            Column(Modifier.width(if (tv) 224.dp else 171.dp).onFocusChanged { focused = it.isFocused }
                .clip(shape).border(2.dp, if (tv && focused) Tint else Color.Transparent, shape)
                .clickable(enabled = !episode.upcoming, role = Role.Button) { play(episode) }.semantics { contentDescription = label }) {
                Artwork(if (hidden) title.media.backdrop else episode.image ?: title.media.backdrop,
                    Modifier.fillMaxWidth().aspectRatio(1.78f).clip(shape))
                Text(if (hidden) "Episode ${episode.number}" else "${episode.number}. ${episode.name}",
                    Modifier.padding(5.dp), color = Paper, fontSize = 13.sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

@Composable
internal fun Pill(value: String, tv: Boolean, modifier: Modifier = Modifier, primary: Boolean = false, chosen: Boolean = false,
                 small: Boolean = false, label: String? = null, click: () -> Unit) {
    val bg = when { primary -> Paper; chosen -> Color(0xFF463761); else -> Glass }
    val fg = if (primary) Ink else Paper
    val touchSize = if (small) 34.dp else 48.dp
    val horizontal = if (small || label != null && !primary) 9.dp else 14.dp
    val base = modifier.heightIn(min = touchSize).then(if (label == null) Modifier else Modifier.semantics { contentDescription = label })
    val labelModifier = if (label == null) Modifier else Modifier.clearAndSetSemantics {}
    val textSize = if (small) 13.sp else if (label != null && !primary) 22.sp else 15.sp
    if (tv) TvAction(base, bg, fg, click) {
        Text(value, labelModifier.padding(horizontal = horizontal, vertical = 4.dp), fontWeight = FontWeight.SemiBold,
            color = androidx.tv.material3.LocalContentColor.current, fontSize = textSize, maxLines = 1)
    } else Box(base.clip(CircleShape).background(bg).border(1.dp, Color.White.copy(alpha = .12f), CircleShape)
        .clickable(role = Role.Button, onClick = click).padding(horizontal = horizontal, vertical = 4.dp), contentAlignment = Alignment.Center) {
        Text(value, labelModifier, fontWeight = FontWeight.SemiBold, color = fg, fontSize = textSize, maxLines = 1)
    }
}

@Composable
internal fun NavMark(destination: String) {
    val color = LocalContentColor.current
    androidx.compose.foundation.Canvas(Modifier.size(22.dp).clearAndSetSemantics {}) {
        val unit = size.width / 24f
        fun line(a: Int, b: Int, c: Int, d: Int) = drawLine(color, Offset(a * unit, b * unit), Offset(c * unit, d * unit), 1.8f * unit)
        when (destination) {
            "Home" -> { line(3,11,12,3); line(12,3,21,11); line(5,10,5,21); line(19,10,19,21); line(5,21,19,21); line(10,21,10,15); line(14,21,14,15); line(10,15,14,15) }
            "Discover" -> { drawCircle(color, 8.5f * unit, style = Stroke(1.7f * unit)); line(16,8,14,14); line(14,14,8,16); line(8,16,10,10); line(10,10,16,8) }
            "Search" -> { drawCircle(color, 6.2f * unit, Offset(10 * unit, 10 * unit), style = Stroke(1.8f * unit)); line(15,15,21,21) }
            "Downloads" -> { line(12,3,12,16); line(7,11,12,16); line(12,16,17,11); line(4,20,20,20) }
            "Settings" -> {
                drawCircle(color, 7.3f * unit, style = Stroke(1.6f * unit))
                drawCircle(color, 2.7f * unit, style = Stroke(1.6f * unit))
                repeat(8) {
                    val angle = it * Math.PI / 4
                    fun point(r: Float) = center + Offset((kotlin.math.cos(angle) * r).toFloat() * unit, (kotlin.math.sin(angle) * r).toFloat() * unit)
                    drawLine(color, point(7.5f), point(10.3f), 2.7f * unit, cap = androidx.compose.ui.graphics.StrokeCap.Round)
                }
            }
            "Clips", "Playback" -> {
                drawRoundRect(color, Offset(2f * unit, 5f * unit), androidx.compose.ui.geometry.Size(20f * unit, 14f * unit),
                    androidx.compose.ui.geometry.CornerRadius(3f * unit), style = Stroke(1.7f * unit))
                line(10,9,15,12); line(15,12,10,15); line(10,15,10,9)
            }
            "Sources & Filters" -> { line(3,5,21,5); line(6,12,18,12); line(9,19,15,19) }
            "Ratings" -> { line(12,2,15,9); line(15,9,22,9); line(22,9,17,14); line(17,14,19,21); line(19,21,12,17); line(12,17,5,21); line(5,21,7,14); line(7,14,2,9); line(2,9,9,9); line(9,9,12,2) }
            "Connections" -> { drawCircle(color, 4.5f * unit, Offset(8 * unit, 15 * unit), style = Stroke(1.7f * unit)); drawCircle(color, 4.5f * unit, Offset(16 * unit, 9 * unit), style = Stroke(1.7f * unit)); line(8,15,16,9) }
            else -> { line(12,2,21,7); line(21,7,21,17); line(21,17,12,22); line(12,22,3,17); line(3,17,3,7); line(3,7,12,2); line(8,12,11,15); line(11,15,16,9) }
        }
    }
}
