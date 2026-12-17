package com.alehaaaa.nextup.android

import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.supervisorScope
import java.time.LocalDate
import java.time.Period
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle

internal sealed interface MetadataPage {
    val index: Long
    data class Title(val media: CinemaTitle, override val index: Long) : MetadataPage
    data class Person(val person: TmdbPersonRef, override val index: Long) : MetadataPage
}

private suspend fun <T> metadataRequest(load: suspend () -> T): T? = try { load() }
catch (e: CancellationException) { throw e }
catch (_: Exception) { null }

private data class MetadataLookup<T>(val value: T?, val failed: Boolean = false)
private suspend fun <T> lookup(load: suspend () -> T?): MetadataLookup<T> = try { MetadataLookup(load()) }
catch (e: CancellationException) { throw e }
catch (_: Exception) { MetadataLookup(null, failed = true) }

internal data class TitleEnhancements(
    val loading: Boolean = true,
    val noConnection: Boolean = false,
    val failed: Boolean = false,
    val credits: TmdbTitleCredits? = null,
    val related: List<CinemaTitle> = emptyList(),
)

internal class PeopleMetadataCache {
    private val titles = LinkedHashMap<Pair<String, Int>, TitleEnhancements>(16, .75f, true)
    private val people = LinkedHashMap<Pair<Int, Int>, Pair<TmdbPerson, List<CinemaTitle>>>(16, .75f, true)

    fun title(key: String, epoch: Int) = titles[key to epoch]
    fun person(id: Int, epoch: Int) = people[id to epoch]
    fun putTitle(key: String, epoch: Int, data: TitleEnhancements) { put(titles, key to epoch, data) }
    fun putPerson(id: Int, epoch: Int, data: Pair<TmdbPerson, List<CinemaTitle>>) { put(people, id to epoch, data) }

    private fun <K, V> put(map: LinkedHashMap<K, V>, key: K, value: V) {
        map[key] = value
        if (map.size > 16) map.remove(map.keys.first())
    }
}

/** Exact cross-provider identity only. Limit parallel lookups and never infer IMDb IDs from a title string. */
internal suspend fun loadLinkedTitles(
    entries: List<CatalogEntry>,
    lookup: suspend (CatalogEntry) -> String?,
    excludeKey: String? = null,
    limit: Int = 12,
): List<CinemaTitle> = supervisorScope {
    val titles = mutableListOf<CinemaTitle>()
    for (batch in entries.distinctBy { it.kind to it.id }.take(18).chunked(4)) {
        val mapped = batch.map { entry ->
            async {
                metadataRequest { lookup(entry) }?.takeIf(::isImdbId)?.let(entry::asCinemaTitle)
            }
        }.awaitAll()
        titles += mapped.filterNotNull().filter { it.key != excludeKey }
        if (titles.distinctBy { it.key }.size >= limit) break
    }
    titles.distinctBy { it.key }.take(limit)
}

@Composable
internal fun TitlePeopleSections(
    item: CinemaTitle,
    providers: ProviderHub,
    connectionChange: Int,
    cache: PeopleMetadataCache,
    returnFocus: String?,
    tv: Boolean,
    side: Dp,
    onPerson: (TmdbPersonRef, String) -> Unit,
    onTitle: (CinemaTitle, String) -> Unit,
    onConnect: () -> Unit,
) {
    var retry by remember { mutableIntStateOf(0) }
    val cached = remember(item.key, connectionChange) { cache.title(item.key, connectionChange) }
    val data by produceState(cached ?: TitleEnhancements(), item.key, providers, connectionChange, retry) {
        if (retry == 0 && cached != null) {
            value = cached
            return@produceState
        }
        value = (cached ?: TitleEnhancements()).copy(loading = true, failed = false)
        val account = lookup { providers.metadataSession() }
        val session = account.value
        if (session == null) {
            value = TitleEnhancements(loading = false, noConnection = !account.failed, failed = account.failed)
            return@produceState
        }
        val client = session.client
        val token = session.token
        val linked = lookup { client.findImdb(item.id, item.kind.tmdbKind, token) }
        val found = linked.value
        if (found == null) {
            value = TitleEnhancements(loading = false, failed = linked.failed)
            return@produceState
        }
        supervisorScope {
            val creditCall = async { lookup { client.titleCredits(found, token) } }
            val relatedCall = async {
                val recommendations = lookup { client.related(found, token) }
                val first = loadLinkedTitles(recommendations.value.orEmpty(), { client.imdbId(it, token) }, item.key)
                if (first.isNotEmpty()) MetadataLookup(first)
                else {
                    val similar = lookup { client.related(found, token, similar = true) }
                    MetadataLookup(loadLinkedTitles(similar.value.orEmpty(), { client.imdbId(it, token) }, item.key),
                        failed = recommendations.failed && similar.failed)
                }
            }
            val credits = creditCall.await()
            // Credits can be visible without waiting for a rail of cross-provider ID lookups.
            value = TitleEnhancements(credits = credits.value)
            val related = relatedCall.await()
            val loaded = TitleEnhancements(loading = false, failed = credits.failed || related.failed,
                credits = credits.value, related = related.value.orEmpty())
            if (!loaded.failed || loaded.credits != null || loaded.related.isNotEmpty())
                cache.putTitle(item.key, connectionChange, loaded)
            value = loaded
        }
    }
    Column(Modifier.fillMaxWidth().testTag("titlePeopleSections"), verticalArrangement = Arrangement.spacedBy(14.dp)) {
        data.credits?.cast?.takeIf { it.isNotEmpty() }?.let {
            MetadataHeading("Cast", side)
            PeopleRail(it, "cast", tv, side, returnFocus, onPerson)
        }
        data.credits?.crew?.takeIf { it.isNotEmpty() }?.let {
            MetadataHeading("Crew", side)
            PeopleRail(it, "crew", tv, side, returnFocus, onPerson)
        }
        if (data.related.isNotEmpty()) {
            MetadataHeading("More Like This", side)
            LinkedTitleRail(data.related, tv, side, returnFocus, onTitle)
        }
        when {
            data.noConnection -> Column(Modifier.padding(horizontal = side), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Connect TMDB to see cast, crew and related titles.", style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                Pill("TMDB Connections", tv, click = onConnect)
            }
            data.failed -> Column(Modifier.padding(horizontal = side), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text("Some title information couldn’t load.", style = MaterialTheme.typography.bodyMedium)
                Pill("Retry title information", tv) { retry++ }
            }
            data.loading -> Text("Loading credits and more titles…", Modifier.padding(horizontal = side),
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
internal fun PersonPage(
    ref: TmdbPersonRef,
    providers: ProviderHub,
    connectionChange: Int,
    cache: PeopleMetadataCache,
    returnFocus: String?,
    tv: Boolean,
    side: Dp,
    navigateBack: () -> Unit,
    onTitle: (CinemaTitle, String) -> Unit,
    backControl: @Composable (Modifier) -> Unit,
) {
    var retry by remember { mutableIntStateOf(0) }
    var bioExpanded by rememberSaveable { mutableStateOf(false) }
    val cached = remember(ref.id, connectionChange) { cache.person(ref.id, connectionChange) }
    var person by remember(ref.id, connectionChange, retry) { mutableStateOf(cached?.first) }
    var titles by remember(ref.id, connectionChange, retry) { mutableStateOf(cached?.second.orEmpty()) }
    var loading by remember(ref.id, connectionChange, retry) { mutableStateOf(cached == null || retry > 0) }
    var failed by remember(ref.id, connectionChange, retry) { mutableStateOf(false) }
    val focus = remember { FocusRequester() }
    LaunchedEffect(tv, ref.id) {
        if (tv && returnFocus == null) {
            withFrameNanos { }
            runCatching { focus.requestFocus() }
        }
    }
    LaunchedEffect(ref.id, providers, connectionChange, retry) {
        if (retry == 0 && cached != null) return@LaunchedEffect
        val session = metadataRequest { providers.metadataSession() }
        if (session == null) {
            loading = false
            failed = true
            return@LaunchedEffect
        }
        val loaded = metadataRequest { session.client.personDetails(ref, session.token) }
        if (loaded == null) failed = true
        else {
            person = loaded
            titles = loadLinkedTitles(loaded.knownFor, { session.client.imdbId(it, session.token) })
            cache.putPerson(ref.id, connectionChange, loaded to titles)
        }
        loading = false
    }
    val profile = person?.ref ?: ref
    val knownForDepartment = person?.department
    LazyColumn(
        Modifier.fillMaxSize().statusBarsPadding().testTag("personPage"),
        contentPadding = PaddingValues(top = if (tv) 20.dp else 12.dp, bottom = 28.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        item("person-back") {
            Box(Modifier.padding(horizontal = side)) { backControl(if (tv) Modifier.focusRequester(focus) else Modifier) }
        }
        item("person-header") {
            BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = side)) {
                val wide = maxWidth >= 620.dp
                if (wide) Row(horizontalArrangement = Arrangement.spacedBy(24.dp), verticalAlignment = Alignment.CenterVertically) {
                    PersonPortrait(profile, Modifier.size(if (tv) 180.dp else 152.dp))
                    PersonHeading(profile, knownForDepartment, person, centered = false)
                } else Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    PersonPortrait(profile, Modifier.size(124.dp))
                    PersonHeading(profile, knownForDepartment, person, centered = true)
                }
            }
        }
        person?.biography?.let { text ->
            item("person-bio") {
                Column(Modifier.padding(horizontal = side), verticalArrangement = Arrangement.spacedBy(7.dp)) {
                    Text("Biography", Modifier.semantics { heading() }, style = MaterialTheme.typography.titleLarge)
                    Text(text, style = MaterialTheme.typography.bodyLarge,
                        maxLines = if (bioExpanded) Int.MAX_VALUE else 5, overflow = TextOverflow.Ellipsis)
                    if (text.length > 240) Pill(if (bioExpanded) "Show Less" else "Read More", tv) { bioExpanded = !bioExpanded }
                }
            }
        }
        if (titles.isNotEmpty()) {
            item("known-for-heading") { MetadataHeading("Known For", side) }
            item("known-for") { LinkedTitleRail(titles, tv, side, returnFocus, onTitle) }
        }
        if (loading || failed) item("person-state") {
            Column(Modifier.padding(horizontal = side), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(if (loading) "Loading person information…" else "Couldn’t load the full profile.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (failed) {
                    Pill("Retry profile", tv) { retry++ }
                    // Leave the existing identity visible even when the network is down.
                    Pill("Back to title", tv, click = navigateBack)
                }
            }
        }
    }
}

@Composable
private fun PersonHeading(ref: TmdbPersonRef, department: String?, details: TmdbPerson?, centered: Boolean) {
    val alignment = if (centered) Alignment.CenterHorizontally else Alignment.Start
    val textAlign = if (centered) androidx.compose.ui.text.style.TextAlign.Center else androidx.compose.ui.text.style.TextAlign.Start
    Column(horizontalAlignment = alignment, verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(ref.name, Modifier.semantics { heading() }, style = MaterialTheme.typography.headlineLarge, textAlign = textAlign)
        department?.let { Text(it, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = textAlign) }
        details?.let {
            val birthday = it.birthday
            val death = it.deathday
            val age = birthday?.let { birth -> personAge(birth, death ?: LocalDate.now()) }
            val dates = when {
                death != null -> "Died ${readableDate(death)}" + (age?.let { " · Age $it" } ?: "")
                birthday != null -> "Born ${readableDate(birthday)}" + (age?.let { " · Age $it" } ?: "")
                else -> null
            }
            dates?.let { value -> Text(value, textAlign = textAlign) }
            it.birthplace?.let { value -> Text(value, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = textAlign) }
        }
    }
}

internal fun personAge(birth: LocalDate, at: LocalDate): Int? =
    if (at.isBefore(birth)) null else Period.between(birth, at).years

private fun readableDate(date: LocalDate) = date.format(DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM))

@Composable
private fun PersonPortrait(person: TmdbPersonRef, modifier: Modifier) {
    Box(modifier.clip(CircleShape), contentAlignment = Alignment.Center) {
        Artwork(person.portrait, Modifier.matchParentSize())
        if (person.portrait == null) {
            val initials = person.name.split(Regex("\\s+")).filter(String::isNotBlank).take(2)
                .joinToString("") { it.take(1) }.uppercase()
            Text(initials, style = MaterialTheme.typography.titleLarge, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun MetadataHeading(text: String, side: Dp) =
    Text(text, Modifier.padding(horizontal = side).semantics { heading() }, style = MaterialTheme.typography.titleLarge)

@Composable
private fun PeopleRail(people: List<TmdbPersonRef>, type: String, tv: Boolean, side: Dp, returnFocus: String?, onPerson: (TmdbPersonRef, String) -> Unit) {
    LazyRow(contentPadding = PaddingValues(horizontal = side, vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(people, key = { it.id }) { person ->
            val tag = "$type-person-${person.id}"
            MetadataCard(if (tv) 168.dp else 110.dp, tv, listOfNotNull(person.name, person.role).joinToString(", "),
                Modifier.testTag(tag), restoreFocus = tag == returnFocus, onClick = { onPerson(person, tag) }) {
                PersonPortrait(person, Modifier.fillMaxWidth().aspectRatio(1f))
                Text(person.name, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                person.role?.let { role -> Text(role, style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis) }
            }
        }
    }
}

@Composable
private fun LinkedTitleRail(titles: List<CinemaTitle>, tv: Boolean, side: Dp, returnFocus: String?, onTitle: (CinemaTitle, String) -> Unit) {
    LazyRow(contentPadding = PaddingValues(horizontal = side, vertical = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        items(titles, key = { it.key }) { title ->
            val tag = "linked-title-${title.key}"
            MetadataCard(if (tv) 164.dp else 114.dp, tv, title.name,
                Modifier.testTag(tag), restoreFocus = tag == returnFocus, onClick = { onTitle(title, tag) }) {
                Artwork(title.poster ?: title.backdrop, Modifier.fillMaxWidth().aspectRatio(2f / 3f).clip(RoundedCornerShape(10.dp)))
                Text(title.name, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (title.year.isNotBlank()) Text(title.year, style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun MetadataCard(width: Dp, tv: Boolean, description: String, modifier: Modifier,
                         restoreFocus: Boolean, onClick: () -> Unit, content: @Composable ColumnScope.() -> Unit) {
    val focus = remember { FocusRequester() }
    LaunchedEffect(tv, restoreFocus) {
        if (tv && restoreFocus) {
            withFrameNanos { }
            runCatching { focus.requestFocus() }
        }
    }
    val shape = RoundedCornerShape(12.dp)
    var focused by remember { mutableStateOf(false) }
    Column(modifier.width(width).focusRequester(focus).onFocusChanged { focused = it.isFocused }
        .clip(shape).border(2.dp, if (focused && tv) MaterialTheme.colorScheme.primary else Color.Transparent, shape)
        .clickable(role = Role.Button, onClick = onClick).semantics(mergeDescendants = true) { contentDescription = description }
        .padding(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp), content = content)
}
