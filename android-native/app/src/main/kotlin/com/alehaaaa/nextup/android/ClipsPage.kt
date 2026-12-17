package com.alehaaaa.nextup.android

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.pager.VerticalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.providers.CinemaClip
import com.alehaaaa.nextup.android.providers.CinemaKind
import com.alehaaaa.nextup.android.providers.CinemaTitle
import com.alehaaaa.nextup.android.providers.Cinemeta
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.supervisorScope

private data class ClipItem(val title: CinemaTitle, val clip: CinemaClip)

private suspend fun <T> clipsRequest(block: suspend () -> T): T? = try { block() }
catch (e: CancellationException) { throw e }
catch (_: Exception) { null }

@Composable
internal fun ClipsPage(cinemeta: Cinemeta, tv: Boolean, side: Dp, onTitle: (CinemaTitle) -> Unit) {
    var clips by remember { mutableStateOf<List<ClipItem>>(emptyList()) }
    var busy by remember { mutableStateOf(true) }
    var failed by remember { mutableStateOf(false) }
    var retry by remember { mutableIntStateOf(0) }
    LaunchedEffect(cinemeta, retry) {
        busy = true
        failed = false
        supervisorScope {
            val movies = async { clipsRequest { cinemeta.catalog(CinemaKind.Movie) } }
            val shows = async { clipsRequest { cinemeta.catalog(CinemaKind.Series) } }
            val m = movies.await()
            val s = shows.await()
            var loaded = 0
            val results = ArrayList<ClipItem>()
            for (batch in (m.orEmpty().take(6) + s.orEmpty().take(3)).chunked(3)) {
                batch.map { item -> async { clipsRequest { cinemeta.details(item) } } }.awaitAll().filterNotNull().forEach { title ->
                    loaded++
                    title.clips.take(2).forEach { results += ClipItem(title, it) }
                }
                if (results.isNotEmpty()) clips = results.distinctBy { it.clip.id }
                if (clips.size >= 8) break
            }
            failed = m == null && s == null || loaded == 0 && (m.orEmpty().isNotEmpty() || s.orEmpty().isNotEmpty())
        }
        busy = false
    }
    if (clips.isEmpty()) {
        Column(Modifier.padding(side), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(when {
                busy -> "Finding trailers…"
                failed -> "Couldn’t load clips from Cinemeta."
                else -> "No trailers are listed for these titles."
            })
            if (!busy) Pill("Try again", tv) { retry++ }
        }
        return
    }
    if (tv) {
        LazyRow(contentPadding = PaddingValues(side), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            items(clips, key = { it.clip.id }) { item ->
                ClipCard(item, true, Modifier.width(275.dp)) { onTitle(item.title) }
            }
        }
    } else {
        val pager = rememberPagerState { clips.size }
        VerticalPager(pager, Modifier.fillMaxWidth().height(480.dp), pageSpacing = 12.dp,
            key = { clips[it].clip.id }) { index ->
            clips.getOrNull(index)?.let { item ->
                ClipCard(item, false, Modifier.fillMaxWidth().padding(horizontal = side)) { onTitle(item.title) }
            }
        }
    }
}

@Composable
private fun ClipCard(item: ClipItem, tv: Boolean, modifier: Modifier, details: () -> Unit) {
    val context = LocalContext.current
    var unavailable by remember(item.clip.id) { mutableStateOf(false) }
    Surface(modifier, shape = RoundedCornerShape(18.dp), color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Artwork(item.title.backdrop ?: item.title.poster, Modifier.fillMaxWidth().aspectRatio(16f / 9f).clip(RoundedCornerShape(12.dp)))
            Text(item.title.name, style = MaterialTheme.typography.titleLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(item.clip.label, color = MaterialTheme.colorScheme.onSurfaceVariant)
            Pill("Open in YouTube", tv) {
                val url = Uri.Builder().scheme("https").authority("www.youtube.com").path("watch")
                    .appendQueryParameter("v", item.clip.id).build()
                try { context.startActivity(Intent(Intent.ACTION_VIEW, url)) }
                catch (_: ActivityNotFoundException) { unavailable = true }
                catch (_: SecurityException) { unavailable = true }
            }
            Pill("Title Details", tv) { details() }
            if (unavailable) Text("This device can’t open YouTube links.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}
