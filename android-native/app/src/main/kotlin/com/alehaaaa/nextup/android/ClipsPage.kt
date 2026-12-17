package com.alehaaaa.nextup.android

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.launch
import kotlinx.coroutines.supervisorScope

internal data class ClipItem(val title: CinemaTitle, val clip: ReelVideo)

private suspend fun <T> clipsRequest(block: suspend () -> T): T? = try { block() }
catch (e: CancellationException) { throw e }
catch (_: Exception) { null }

internal typealias ReelEmbed = @Composable (String, Modifier, Int, ((Int) -> Unit)?, (ReelPlayback) -> Unit) -> Unit
private val youtubeEmbed: ReelEmbed = { id, modifier, command, swipe, playback ->
    YouTubeReelPlayer(id, modifier, command, swipe, playback)
}

@Composable
internal fun ClipsPage(cinemeta: Cinemeta, tv: Boolean, side: Dp, providers: ProviderHub,
                       onBack: () -> Unit, onTitle: (CinemaTitle) -> Unit,
                       isSaved: (CinemaTitle) -> Boolean, toggleSaved: (CinemaTitle) -> Unit, embed: ReelEmbed = youtubeEmbed) {
    var candidates by remember { mutableStateOf<List<CinemaTitle>>(emptyList()) }
    var clips by remember { mutableStateOf<List<ClipItem>>(emptyList()) }
    var busy by remember { mutableStateOf(true) }
    var retry by remember { mutableIntStateOf(0) }
    var examined by remember { mutableIntStateOf(0) }
    var tvIndex by remember { mutableIntStateOf(0) }
    val pager = rememberPagerState { clips.size }
    val index = if (tv) tvIndex else pager.settledPage
    val scope = rememberCoroutineScope()
    val backFocus = remember { FocusRequester() }
    LaunchedEffect(tv) { if (tv) { withFrameNanos { }; runCatching { backFocus.requestFocus() } } }
    LaunchedEffect(cinemeta, retry) {
        busy = true
        examined = 0
        supervisorScope {
            val movie = async { clipsRequest { cinemeta.catalog(CinemaKind.Movie) }.orEmpty() }
            val series = async { clipsRequest { cinemeta.catalog(CinemaKind.Series) }.orEmpty() }
            candidates = alternateReelKinds(movie.await(), series.await())
        }
        busy = false
    }
    LaunchedEffect(candidates, index) {
        if (candidates.isEmpty() || examined >= candidates.size || index + 3 < clips.size) return@LaunchedEffect
        val session = clipsRequest { providers.metadataSession() }
        busy = true
        try {
            // Load in bounded concurrent batches; preserve candidate order so movies and series
            // alternate. Continue past titles without clips as needed.
            while (examined < candidates.size && (clips.isEmpty() || index + 3 >= clips.size)) {
                val batch = candidates.drop(examined).take(4)
                val found = supervisorScope { batch.map { candidate ->
                    async {
                        val video = session?.let { access -> clipsRequest {
                            access.client.findImdb(candidate.id, candidate.kind.tmdbKind, access.token)?.let {
                                bestReelVideo(access.client.clipVideos(it, access.token))
                            }
                        } }
                        if (video != null) ClipItem(candidate, video)
                        else clipsRequest { cinemeta.details(candidate) }?.let { title ->
                            title.clips.firstOrNull { isYouTubeReelId(it.id) }?.let {
                                ClipItem(title, ReelVideo(it.id, it.label, "Trailer", false))
                            }
                        }
                    }
                }.awaitAll().filterNotNull() }
                examined += batch.size
                clips = (clips + found).distinctBy { it.clip.id }
            }
        } finally { busy = false }
    }
    fun move(delta: Int) {
        if (clips.isEmpty()) return
        val next = (index + delta).coerceIn(0, clips.lastIndex)
        if (tv) tvIndex = next else scope.launch { pager.animateScrollToPage(next) }
    }
    val stepKeys = if (!tv) Modifier else Modifier.onPreviewKeyEvent { event ->
        when (event.key) {
            Key.DirectionUp -> if (event.type == KeyEventType.KeyDown && index > 0) { move(-1); true } else false
            Key.DirectionDown -> if (event.type == KeyEventType.KeyDown && index < clips.lastIndex) { move(1); true } else false
            else -> false
        }
    }
    Column(Modifier.fillMaxSize().testTag("reelsPage").then(if (tv) Modifier else Modifier.statusBarsPadding())
        .background(MaterialTheme.colorScheme.background).padding(horizontal = side, vertical = 6.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Pill("Back", tv, (if (tv) Modifier.focusRequester(backFocus) else Modifier).then(stepKeys), click = onBack)
            Text("Clips", style = MaterialTheme.typography.titleLarge, modifier = Modifier.weight(1f))
            if (clips.isNotEmpty()) Text("${index + 1} / ${clips.size}", style = MaterialTheme.typography.labelLarge)
        }
        if (clips.isEmpty()) {
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.Center) {
                Text(if (busy) "Finding clips…" else "No clips could be loaded right now.", style = MaterialTheme.typography.titleMedium)
                if (!busy) Pill("Try again", tv) { candidates = emptyList(); retry++ }
            }
        } else if (tv) {
            clips.getOrNull(tvIndex)?.let { item ->
                key(item.clip.id) { ReelPage(item, true, true, stepKeys, Modifier.weight(1f), null, onTitle, providers, isSaved(item.title), toggleSaved, embed) }
            }
        } else {
            VerticalPager(pager, Modifier.weight(1f).fillMaxWidth(), key = { clips[it].clip.id }) { page ->
                clips.getOrNull(page)?.let { item ->
                    ReelPage(item, !pager.isScrollInProgress && pager.settledPage == page, false,
                        Modifier, Modifier.fillMaxSize(), ::move, onTitle, providers, isSaved(item.title), toggleSaved, embed)
                }
            }
        }
        if (clips.isNotEmpty()) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(if (tv) "Use ↑ / ↓ for more clips" else "Swipe for more", modifier = Modifier.weight(1f),
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.labelMedium)
                if (index > 0) Pill("Previous", tv, stepKeys, small = true) { move(-1) }
                if (index < clips.lastIndex) Pill("Next", tv, stepKeys, small = true) { move(1) }
            }
        }
    }
}

@Composable
private fun ReelPage(item: ClipItem, active: Boolean, tv: Boolean, navigation: Modifier, modifier: Modifier,
                     onSwipe: ((Int) -> Unit)?, onTitle: (CinemaTitle) -> Unit, providers: ProviderHub,
                     saved: Boolean, toggleSaved: (CinemaTitle) -> Unit, embed: ReelEmbed) {
    val context = LocalContext.current
    var playback by remember(item.clip.id, active) { mutableStateOf(ReelPlayback.Loading) }
    var toggle by remember(item.clip.id, active) { mutableIntStateOf(0) }
    var retry by remember(item.clip.id) { mutableIntStateOf(0) }
    var noHandler by remember(item.clip.id) { mutableStateOf(false) }
    var ratings by remember(item.title.id) { mutableStateOf(emptyList<ScoreValue>()) }
    LaunchedEffect(item.title.id, active) {
        if (active && ratings.isEmpty()) ratings = clipsRequest { providers.ratings(item.title.id) }.orEmpty()
    }
    val ratingLabel = ratings.take(3).joinToString("  •  ") { "${it.name} ${it.display}" }
        .ifBlank { item.title.imdb?.let { "IMDb $it" }.orEmpty() }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(6.dp)) {
        Box(Modifier.fillMaxWidth().weight(1f).background(Color.Black), contentAlignment = Alignment.Center) {
            if (active && playback != ReelPlayback.Failed) {
                key(retry) {
                    embed(item.clip.id, Modifier.fillMaxSize(), toggle, onSwipe) { playback = it }
                }
            } else Artwork(item.title.backdrop ?: item.title.poster, Modifier.matchParentSize())
        }
        Text(item.title.name, style = MaterialTheme.typography.titleLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(listOf(item.title.year, item.clip.name).filter(String::isNotBlank).joinToString(" · "), style = MaterialTheme.typography.bodyMedium, maxLines = 1, overflow = TextOverflow.Ellipsis,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
        if (ratingLabel.isNotBlank()) Text(ratingLabel, style = MaterialTheme.typography.labelMedium,
            maxLines = 1, overflow = TextOverflow.Ellipsis)
        if (item.title.description.isNotBlank()) Text(item.title.description, style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Pill(if (item.title.kind == CinemaKind.Movie) "View Movie" else "View Series", tv, navigation) { onTitle(item.title) }
            if (active && playback in setOf(ReelPlayback.Ready, ReelPlayback.Playing)) {
                Pill(if (playback == ReelPlayback.Playing) "Pause" else "Play", tv, navigation) { toggle++ }
            }
            if (active && playback == ReelPlayback.Failed) {
                Pill("Open in YouTube", tv, navigation) {
                    val url = Uri.Builder().scheme("https").authority("www.youtube.com").path("watch")
                        .appendQueryParameter("v", item.clip.id).build()
                    try { context.startActivity(Intent(Intent.ACTION_VIEW, url)) }
                    catch (_: ActivityNotFoundException) { noHandler = true }
                    catch (_: SecurityException) { noHandler = true }
                }
            }
        }
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Pill(if (saved) "Saved to watchlist" else "Watchlist", tv, navigation, chosen = saved, small = true) { toggleSaved(item.title) }
            Pill("Share", tv, navigation, small = true) {
                val url = Uri.Builder().scheme("https").authority("www.imdb.com").appendPath("title").appendPath(item.title.id).build()
                val share = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, url.toString())
                try { context.startActivity(Intent.createChooser(share, null)) }
                catch (_: ActivityNotFoundException) { }
                catch (_: SecurityException) { }
            }
        }
        if (active && playback == ReelPlayback.Failed) {
            Text(if (noHandler) "This device can’t open YouTube links." else "This clip couldn’t play here.",
                style = MaterialTheme.typography.labelMedium)
            Pill("Try player again", tv, navigation, small = true) { playback = ReelPlayback.Loading; retry++ }
        }
    }
}
