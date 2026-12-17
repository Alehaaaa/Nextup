package com.alehaaaa.nextup.android

import android.app.UiModeManager
import android.content.res.Configuration
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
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
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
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
import androidx.compose.ui.layout.ContentScale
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
internal fun NextupAppUi(tv: Boolean, storeOverride: ResumeStore? = null,
                        fixtureFactory: FixtureEngineFactory = DefaultFixtureFactory, providerOverride: ProviderHub? = null) {
    val context = LocalContext.current
    val store = remember(context, storeOverride) { storeOverride ?: PreferenceResumeStore(context) }
    val providers = remember(context, providerOverride) { providerOverride ?: ProviderHub.production(context) }
    MaterialTheme(colorScheme = darkColorScheme(primary = Tint, background = Ink, onBackground = Paper, surface = Ink, onSurface = Paper)) {
        if (tv) TelevisionTheme(colorScheme = televisionColors(primary = Tint)) { NextupPreview(true, store, fixtureFactory, providers) }
        else NextupPreview(false, store, fixtureFactory, providers)
    }
}

private val DefaultFixtureFactory = FixtureEngineFactory { context, events -> PlatformFixtureEngine(context, events) }

private data class Title(val id: String, val name: String, val year: String, val kind: String, val length: String, val genres: String, val ratings: List<Score>, val description: String, val art: Int)
private data class Score(val provider: String, val value: String, val icon: Int)
private fun previewScores(imdb: String, rottenTomatoes: String, metacritic: String) = listOf(
    Score("IMDb", imdb, R.drawable.rating_imdb),
    Score("Rotten Tomatoes", rottenTomatoes, R.drawable.rating_rt),
    Score("Metacritic", metacritic, R.drawable.rating_meta),
)
private val titles = listOf(
    Title("signal", "Signal Coast", "2026", "Series", "2 Seasons", "Mystery · Thriller", previewScores("8.3", "87%", "76"), "A lighthouse keeper picks up a radio signal from a ship that vanished years ago.", R.drawable.preview_signal),
    Title("orbit", "Low Orbit", "2025", "Movie", "1h 42m", "Sci-fi · Drama", previewScores("7.8", "81%", "71"), "Two engineers have one night to bring a research satellite home.", R.drawable.preview_orbit),
    Title("road", "The River Road", "2026", "Movie", "1h 29m", "Drama · Adventure", previewScores("7.5", "79%", "66"), "Following a lost map changes a quiet summer.", R.drawable.preview_road),
    Title("night", "Night Crossing", "2025", "Series", "1 Season", "Thriller · Drama", previewScores("8.1", "85%", "74"), "A stranger boards the last train out of the city.", R.drawable.preview_night),
)
private val phoneDestinations = listOf("Home", "Discover", "Search", "Downloads", "Settings")
private val televisionDestinations = listOf("Home", "Discover", "Downloads", "Settings")

@Composable
private fun NextupPreview(tv: Boolean, resume: ResumeStore, fixtureFactory: FixtureEngineFactory, providers: ProviderHub) {
    var route by rememberSaveable { mutableStateOf("Home") }
    var id by rememberSaveable { mutableStateOf<String?>(null) }
    var focusKey by rememberSaveable { mutableStateOf("") }
    var page by rememberSaveable { mutableIntStateOf(0) }
    var query by rememberSaveable { mutableStateOf("") }
    var saved by rememberSaveable { mutableStateOf(arrayListOf<String>()) }
    var active by remember { mutableStateOf<PlaybackTarget?>(null) }
    var sources by remember { mutableStateOf<PlaybackTarget?>(null) }
    var connectionChange by remember { mutableIntStateOf(0) }
    var liveTmdb by remember { mutableStateOf(false) }
    LaunchedEffect(providers, connectionChange) {
        liveTmdb = try { providers.connected(ConnectionSlot.TMDB) } catch (_: ProviderFailure) { false }
    }
    val title = titles.firstOrNull { it.id == id }
    val heroFocus = remember { FocusRequester() }
    val detailFocus = remember { FocusRequester() }
    val searchFocus = remember { FocusRequester() }
    val settingsFocus = remember { FocusRequester() }
    val spotlightInfoFocus = remember { FocusRequester() }
    val railFocus = remember { FocusRequester() }
    val homeState = rememberLazyListState()
    fun open(item: Title, key: String) { focusKey = key; id = item.id }
    fun toggle(item: Title) {
        saved = ArrayList(if (item.id in saved) saved.filterNot { it == item.id } else saved + item.id)
    }
    fun target(item: Title, key: PlaybackKey? = null): PlaybackTarget {
        val mediaKey = key ?: resume.latest(item.id) ?: when (item.id) {
            "signal" -> PlaybackKey(item.id, 2, 5)
            "night" -> PlaybackKey(item.id, 1, 3)
            else -> PlaybackKey(item.id)
        }
        val label = mediaKey.season?.let { "S$it E${mediaKey.episode}" }
        return PlaybackTarget(mediaKey, item.name, label)
    }
    active?.let { playing ->
        FixturePlayer(playing, tv, resume, fixtureFactory, onExit = { active = null })
        return
    }
    BackHandler(title != null || route != "Home") {
        if (title != null) id = null else { route = "Home"; focusKey = "" }
    }
    sources?.let { entry ->
        val sourceFocus = remember { FocusRequester() }
        AlertDialog(onDismissRequest = { sources = null }, title = { Text("Sources") },
            text = { Text("This preview uses a bundled test clip. No provider account is connected.") },
            confirmButton = {
                Pill("Play offline clip", tv, if (tv) Modifier.focusRequester(sourceFocus) else Modifier) {
                    sources = null
                    active = entry
                }
                LaunchedEffect(tv) { if (tv) { withFrameNanos { }; sourceFocus.requestFocus() } }
            },
            dismissButton = { Pill("Cancel", tv) { sources = null } })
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
        val nav = if (title == null && !tv) 90.dp else 18.dp
        val side = if (tv) 44.dp else 20.dp
        if (title != null) {
            key(title.id) {
                var season by rememberSaveable { mutableIntStateOf(target(title).key.season ?: 1) }
                LazyColumn(contentPadding = PaddingValues(bottom = nav)) {
                    item {
                        Hero(title, tv, detailsHeight, panoramic = tv || landscape, details = true, page = 0, saved = title.id in saved,
                            play = { active = target(title) }, save = { toggle(title) },
                            info = { sources = target(title) }, back = { id = null },
                            primaryFocus = if (tv) Modifier.focusRequester(detailFocus) else Modifier)
                    }
                    if (title.kind == "Series") {
                        item { Section("Episodes", side) }
                        item {
                            Row(Modifier.fillMaxWidth().padding(horizontal = side), horizontalArrangement = Arrangement.spacedBy(9.dp)) {
                                listOf(1, 2).take(if (title.id == "signal") 2 else 1).forEach { number ->
                                    Pill("Season $number", tv, chosen = season == number) { season = number }
                                }
                            }
                        }
                        item { FixtureEpisodeRail(title, season, tv, side) { episode ->
                            active = target(title, PlaybackKey(title.id, season, episode))
                        } }
                    }
                    item { Section("More Like This", side) }
                    item { MediaRail("related", titles.filterNot { it.id == id }, tv, side, false, saved, "", railFocus, { open(it, "") }, ::toggle) }
                }
            }
        } else if (route == "Home") {
            LazyColumn(state = homeState, contentPadding = PaddingValues(bottom = nav)) {
                item(key = "spotlight") {
                    if (tv) {
                        Hero(titles[page], true, heroHeight, true, false, page, titles[page].id in saved,
                            play = { active = target(titles[page]) },
                            save = { toggle(titles[page]) }, info = { open(titles[page], "spotlight") },
                            primaryFocus = Modifier.focusRequester(heroFocus), infoFocus = Modifier.focusRequester(spotlightInfoFocus),
                            previous = { page = (page + titles.lastIndex) % titles.size },
                            next = { page = (page + 1) % titles.size }, openArt = { open(titles[page], "spotlight") })
                    } else {
                        val pager = rememberPagerState(initialPage = page) { titles.size }
                        val scope = rememberCoroutineScope()
                        LaunchedEffect(pager) { snapshotFlow { pager.settledPage }.collect { page = it } }
                        HorizontalPager(state = pager) { p ->
                            val item = titles[p]
                            Hero(item, false, heroHeight, landscape, false, p, item.id in saved,
                                play = { active = target(item) },
                                save = { toggle(item) }, info = { open(item, "spotlight") }, openArt = { open(item, "spotlight") },
                                previous = { if (p > 0) scope.launch { pager.animateScrollToPage(p - 1) } },
                                next = { if (p < titles.lastIndex) scope.launch { pager.animateScrollToPage(p + 1) } })
                        }
                    }
                }
                item(key = "resume") {
                    Section("Continue Watching", side)
                    val items = titles.sortedByDescending { resume.read(target(it).key) > 0 }.let { ordered ->
                        ordered.filter { resume.read(target(it).key) > 0 } + listOf(titles[0], titles[3], titles[1]).filter { resume.read(target(it).key) == 0L }
                    }
                    val progress = items.mapNotNull { item ->
                        val entry = target(item)
                        val position = resume.read(entry.key).takeIf { it > 0 } ?: return@mapNotNull null
                        val left = ((45_000 - position).coerceAtLeast(0) + 999) / 1000
                        item.id to (listOfNotNull(entry.episodeLabel, "$left sec left").joinToString(" · ") to
                            (position / 45_000f).coerceIn(0f, 1f))
                    }.toMap()
                    MediaRail("resume", items, tv, side, true, saved, focusKey, railFocus,
                        { open(it, "resume-${it.id}") }, ::toggle, progress)
                }
                if (saved.isNotEmpty()) item(key = "watchlist") {
                    Section("Watchlist", side)
                    MediaRail("watchlist", titles.filter { it.id in saved }, tv, side, false, saved, focusKey, railFocus, { open(it, "watchlist-${it.id}") }, ::toggle)
                }
                item(key = "discover") {
                    Section("Discover", side)
                    MediaRail("discover", titles.drop(1) + titles.first(), tv, side, false, saved, focusKey, railFocus, { open(it, "discover-${it.id}") }, ::toggle)
                }
            }
        } else {
            LazyColumn(Modifier.testTag("route-$route"), contentPadding = PaddingValues(top = if (tv) 86.dp else 52.dp, bottom = nav)) {
                item { Section(route, side) }
                when (route) {
                    "Search", "Discover" -> {
                        if (route == "Search") item {
                            OutlinedTextField(query, { query = it }, label = { Text("Search titles") }, singleLine = true, modifier = Modifier.fillMaxWidth().padding(side))
                        }
                        if (liveTmdb) item("live-tmdb") {
                            Box(Modifier.padding(horizontal = side, vertical = 10.dp)) {
                                LiveCatalogPanel(providers, tv, query.takeIf { route == "Search" }, connectionChange)
                            }
                        } else {
                            val results = if (route == "Search") titles.filter { it.name.contains(query.trim(), ignoreCase = true) } else titles
                            if (results.isEmpty()) item { Text("No matching titles", Modifier.padding(side)) }
                            else item { MediaRail(route, results, tv, side, false, saved, focusKey, railFocus, { open(it, "$route-${it.id}") }, ::toggle) }
                            item { Text("Connect TMDB in Settings to use the live catalog.", Modifier.padding(side), color = Muted) }
                        }
                    }
                    "Downloads" -> item { Text("No offline titles in this preview.", Modifier.padding(side)) }
                    "Settings" -> {
                        item {
                            Box(Modifier.padding(horizontal = side, vertical = 10.dp)) { UpdatesPanel(tv) }
                        }
                        item {
                        Box(Modifier.padding(horizontal = side, vertical = 10.dp)) {
                            ConnectionsPanel(providers, tv) { connectionChange++ }
                        }
                        }
                    }
                }
            }
        }
        if (title == null) {
            if (tv) {
                Row(Modifier.align(Alignment.TopStart).padding(start = 44.dp, top = 19.dp), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Image(painterResource(R.drawable.nextup_icon), null, Modifier.size(31.dp).clip(RoundedCornerShape(8.dp)))
                    Spacer(Modifier.width(6.dp))
                    televisionDestinations.forEach { destination ->
                        val destinationFocus = if (destination == "Settings") Modifier.focusRequester(settingsFocus)
                            .focusProperties { right = searchFocus } else Modifier
                        Pill(destination, true, modifier = destinationFocus, chosen = destination == route, small = true) {
                            route = destination
                            focusKey = ""
                        }
                    }
                }
                Box(Modifier.align(Alignment.TopEnd).padding(end = 44.dp, top = 16.dp)) {
                    SearchAction(chosen = route == "Search", modifier = Modifier.focusRequester(searchFocus)
                        .focusProperties { left = settingsFocus }) {
                        route = "Search"
                        focusKey = ""
                    }
                }
            }
            else {
                NavigationBar(Modifier.align(Alignment.BottomCenter), containerColor = Ink.copy(alpha = .97f), tonalElevation = 0.dp) {
                    phoneDestinations.forEach { destination ->
                        NavigationBarItem(selected = destination == route, onClick = { route = destination; focusKey = "" },
                            icon = { NavMark(destination) }, label = { Text(destination, maxLines = 1, fontSize = 10.sp) },
                            colors = NavigationBarItemDefaults.colors(indicatorColor = Color(0xFF3B2D58), selectedIconColor = Tint, selectedTextColor = Paper, unselectedIconColor = Muted, unselectedTextColor = Muted))
                    }
                }
            }
        }
    }
    LaunchedEffect(tv, id, route, focusKey) {
        if (!tv) return@LaunchedEffect
        withFrameNanos { }
        when {
            title != null -> runCatching { detailFocus.requestFocus() }
            focusKey.isNotEmpty() && focusKey != "spotlight" -> {
                if (!runCatching { railFocus.requestFocus() }.getOrDefault(false) && route == "Home") {
                    val index = when {
                        focusKey.startsWith("resume-") -> 1
                        focusKey.startsWith("watchlist-") -> 2
                        else -> if (saved.isEmpty()) 2 else 3
                    }
                    if (index < homeState.layoutInfo.totalItemsCount) homeState.scrollToItem(index)
                    withFrameNanos { }
                    runCatching { railFocus.requestFocus() }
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
                 back: (() -> Unit)? = null, previous: (() -> Unit)? = null, next: (() -> Unit)? = null, openArt: (() -> Unit)? = null) {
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
            Image(painterResource(item.art), null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop,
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
                Pill("▶  Play", tv, modifier = primaryFocus.then(playKeys).width(112.dp), primary = true, label = "Play", click = play)
                Pill(if (saved) "✓" else "+", tv, modifier = saveKeys.width(48.dp), label = if (saved) "Remove from watchlist" else "Add to watchlist", click = save)
                Pill(if (details) "⋯" else "ⓘ", tv, modifier = infoFocus.then(infoKeys).width(48.dp),
                    label = if (details) "Sources" else "${item.name} details", click = info)
            }
            if (!details) Box(Modifier.fillMaxWidth().padding(top = 4.dp, bottom = if (tv) 6.dp else 0.dp), contentAlignment = Alignment.Center) {
                Row(Modifier.testTag("spotlightDots").semantics {
                    contentDescription = "Spotlight title ${page + 1} of ${titles.size}"
                    customActions = listOfNotNull(
                        previous?.takeIf { tv || page > 0 }?.let { CustomAccessibilityAction("Previous Spotlight title") { it(); true } },
                        next?.takeIf { tv || page < titles.lastIndex }?.let { CustomAccessibilityAction("Next Spotlight title") { it(); true } })
                }, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    titles.indices.forEach { p ->
                        Box(Modifier.size(width = if (p == page) 14.dp else 5.dp, height = 5.dp).clip(CircleShape).background(if (p == page) Paper else Muted.copy(alpha = .42f)))
                    }
                }
            }
        }
        if (back != null) Box(Modifier.align(Alignment.TopStart).statusBarsPadding().padding(start = if (tv) 44.dp else 16.dp, top = 10.dp)) {
            BackAction(tv, back)
        }
    }
}

@Composable
private fun HeroMetadata(item: Title, inlineGenres: Boolean, centered: Boolean) {
    Column(verticalArrangement = Arrangement.spacedBy(3.dp),
        horizontalAlignment = if (centered) Alignment.CenterHorizontally else Alignment.Start) {
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Text("${item.year}  ·  ${item.length}", color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text("16+", Modifier.testTag("heroCertification").border(1.dp, Muted.copy(alpha = .45f), RoundedCornerShape(4.dp))
                .padding(horizontal = 4.dp), color = Muted, fontSize = 11.sp, maxLines = 1)
            if (inlineGenres) {
                Text("·", Modifier.clearAndSetSemantics {}, color = Muted, fontSize = 13.sp)
                Text(item.genres, Modifier.testTag("heroGenres"), color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
        if (!inlineGenres) Text(item.genres, Modifier.testTag("heroGenres"), color = Muted, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun BackAction(tv: Boolean, click: () -> Unit) {
    val surface = Modifier.size(if (tv) 44.dp else 48.dp).semantics { contentDescription = "Back" }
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
private fun SearchAction(chosen: Boolean, modifier: Modifier, click: () -> Unit) {
    TvAction(modifier.size(42.dp).semantics { contentDescription = "Search"; selected = chosen },
        background = if (chosen) Color(0xFF463761) else Glass, foreground = Paper, click = click) {
        CompositionLocalProvider(LocalContentColor provides androidx.tv.material3.LocalContentColor.current) { NavMark("Search") }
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
                      saved: List<String>, focusKey: String, focus: FocusRequester, open: (Title) -> Unit, toggle: (Title) -> Unit,
                      fixtureProgress: Map<String, Pair<String, Float>> = emptyMap()) {
    LazyRow(contentPadding = PaddingValues(start = side, end = side, top = 2.dp, bottom = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(items, key = { it.id }) { item ->
            val isSaved = item.id in saved
            val progress = key == "resume"
            val info = fixtureProgress[item.id]?.first ?: if (progress) when (item.id) { "signal" -> "S2 E5 · 32 min left"; "night" -> "S1 E3 · 18 min left"; else -> "41 min left" } else item.year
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
                    Image(painterResource(item.art), null, Modifier.matchParentSize(), contentScale = ContentScale.Crop)
                    if (isSaved) Text("▮", Modifier.align(Alignment.BottomEnd).padding(end = 8.dp, bottom = if (progress) 9.dp else 4.dp).clearAndSetSemantics {}, color = Paper, fontSize = 15.sp)
                    if (progress) {
                        Box(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(4.dp).background(Color(0x99534C62))) {
                            Box(Modifier.fillMaxWidth(fixtureProgress[item.id]?.second ?: when (item.id) { "night" -> .62f; "orbit" -> .59f; else -> .26f }).fillMaxHeight().background(Tint))
                        }
                    }
                }
                Text(item.name, Modifier.padding(top = 6.dp, start = 2.dp, end = 2.dp), fontWeight = FontWeight.SemiBold, color = Paper, fontSize = 13.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(info, Modifier.padding(start = 2.dp, bottom = 5.dp).clearAndSetSemantics {}, color = Muted, fontSize = 12.sp, maxLines = 1)
            }
        }
    }
}

@Composable
private fun FixtureEpisodeRail(title: Title, season: Int, tv: Boolean, side: androidx.compose.ui.unit.Dp, play: (Int) -> Unit) {
    val episodeNumbers = when {
        title.id == "signal" && season == 2 -> listOf(5, 6)
        title.id == "night" -> listOf(3, 4)
        else -> listOf(1, 2)
    }
    LazyRow(contentPadding = PaddingValues(start = side, end = side, top = 2.dp, bottom = 16.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(episodeNumbers, key = { it }) { episode ->
            val shape = RoundedCornerShape(10.dp)
            var focused by remember { mutableStateOf(false) }
            val label = "Play season $season episode $episode"
            Column(Modifier.width(if (tv) 224.dp else 171.dp).onFocusChanged { focused = it.isFocused }
                .clip(shape).border(2.dp, if (tv && focused) Tint else Color.Transparent, shape)
                .clickable(role = Role.Button) { play(episode) }.semantics { contentDescription = label }) {
                Image(painterResource(title.art), null, Modifier.fillMaxWidth().aspectRatio(1.78f).clip(shape),
                    contentScale = ContentScale.Crop)
                Text("Episode $episode", Modifier.padding(5.dp).clearAndSetSemantics {}, color = Paper, fontSize = 13.sp)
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
private fun NavMark(destination: String) {
    val color = LocalContentColor.current
    androidx.compose.foundation.Canvas(Modifier.size(22.dp).clearAndSetSemantics {}) {
        val unit = size.width / 24f
        fun line(a: Int, b: Int, c: Int, d: Int) = drawLine(color, Offset(a * unit, b * unit), Offset(c * unit, d * unit), 1.8f * unit)
        when (destination) {
            "Home" -> { line(3,11,12,3); line(12,3,21,11); line(5,10,5,21); line(19,10,19,21); line(5,21,19,21); line(10,21,10,15); line(14,21,14,15); line(10,15,14,15) }
            "Discover" -> { drawCircle(color, 8.5f * unit, style = Stroke(1.7f * unit)); line(16,8,14,14); line(14,14,8,16); line(8,16,10,10); line(10,10,16,8) }
            "Search" -> { drawCircle(color, 6.2f * unit, Offset(10 * unit, 10 * unit), style = Stroke(1.8f * unit)); line(15,15,21,21) }
            "Downloads" -> { line(12,3,12,16); line(7,11,12,16); line(12,16,17,11); line(4,20,20,20) }
            "Settings" -> { drawCircle(color, 7f * unit, style = Stroke(1.7f * unit)); drawCircle(color, 2.5f * unit, style = Stroke(1.5f * unit)); line(12,1,12,5); line(12,19,12,23); line(1,12,5,12); line(19,12,23,12) }
            else -> { line(12,2,21,7); line(21,7,21,17); line(21,17,12,22); line(12,22,3,17); line(3,17,3,7); line(3,7,12,2); line(8,12,11,15); line(11,15,16,9) }
        }
    }
}
