package com.alehaaaa.nextup.android.providers

import android.content.Context
import android.util.AtomicFile
import java.io.File
import java.net.URI
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private const val HOST = "gitlab.com"
private const val BASE = "https://gitlab.com/mediacontent/search-engines/-/raw/main/"
private const val MAX_BYTES = 262_144
private val pathPattern = Regex("torrents/([A-Za-z0-9_-]{1,100})\\.yaml")

internal data class ProviderListing(val id: String, val name: String)
internal data class InstalledDefinition(val provider: ProviderListing, val enabled: Boolean, val capabilities: String)

internal class ProvidersCatalog(
    private val transport: ProviderTransport = HttpsProviderTransport(setOf(HOST)),
) {
    suspend fun catalog(): List<ProviderListing> = parseProviderCatalog(fetch("torrents/metadata.yaml"))

    suspend fun definition(entry: ProviderListing): String {
        require(safeProviderId(entry.id))
        return fetch("torrents/${entry.id}.yaml").also { parseProviderDefinition(entry.id, it) }
    }

    private suspend fun fetch(path: String): String {
        val result = transport.execute(HttpCall(URI(BASE + path), maximumBytes = MAX_BYTES))
        if (result.code !in 200..299) throw ProviderFailure(FailureKind.Unavailable)
        if (result.bytes.isEmpty() || result.bytes.size > MAX_BYTES) throw ProviderFailure(FailureKind.InvalidResponse)
        return result.bytes.toString(Charsets.UTF_8)
    }
}

private fun safeProviderId(id: String) = pathPattern.matches("torrents/$id.yaml")

/** Read only the scalar registry format used by the shared Swift catalog. No YAML objects or aliases. */
internal fun parseProviderCatalog(yaml: String): List<ProviderListing> {
    val result = linkedMapOf<String, ProviderListing>()
    var inEngines = false
    var startedEntry = false
    var fields = linkedMapOf<String, String?>()
    fun save() {
        val name = fields["name"]?.takeIf { it.isNotBlank() && it.length <= 120 } ?: return
        val id = fields["path"]?.let { pathPattern.matchEntire(it)?.groupValues?.get(1) } ?: return
        if (result.size < 200) result.putIfAbsent(id, ProviderListing(id, name))
    }
    for (line in yaml.trimStart('\uFEFF').lineSequence()) {
        val field = line.trim()
        if (field.isEmpty() || field.startsWith("#")) continue
        if (!line.first().isWhitespace() && !field.startsWith("- ")) {
            if (inEngines) { save(); break }
            inEngines = field.substringBefore('#').trim() == "engines:"
            continue
        }
        if (!inEngines) continue
        val current = if (field.startsWith("- ")) {
            save()
            startedEntry = true
            fields = linkedMapOf()
            field.removePrefix("- ")
        } else field
        if (!startedEntry) continue
        val key = current.substringBefore(':')
        if (key in setOf("name", "path")) fields[key] =
            if (fields.containsKey(key)) null else yamlScalar(current.substringAfter(':', ""))
    }
    if (inEngines) save()
    if (!inEngines) throw ProviderFailure(FailureKind.InvalidResponse)
    return result.values.toList()
}

internal fun parseProviderDefinition(id: String, yaml: String): Pair<ProviderListing, String> {
    if (!safeProviderId(id) || yaml.isBlank()) throw ProviderFailure(FailureKind.InvalidResponse)
    val root = linkedMapOf<String, String?>()
    var section = ""
    var declaredAddress = false
    val enabledCaps = mutableSetOf<String>()
    for (line in yaml.trimStart('\uFEFF').lineSequence()) {
        val trimmed = line.trim()
        if (trimmed.isEmpty() || trimmed.startsWith("#") || trimmed == "---") continue
        val key = trimmed.substringBefore(':')
        val value = trimmed.substringAfter(':', "")
        if (!line.first().isWhitespace()) {
            section = key
            if (key in setOf("id", "display_name")) {
                if (root.containsKey(key)) throw ProviderFailure(FailureKind.InvalidResponse)
                root[key] = yamlScalar(value)
            }
        } else if (section == "capabilities" && yamlScalar(value) == "true") {
            enabledCaps += key
        } else if (section == "api" && key in setOf("base_url", "urls")) {
            declaredAddress = true
        }
    }
    if (root["id"] != id || !declaredAddress) throw ProviderFailure(FailureKind.InvalidResponse)
    val name = root["display_name"]?.takeIf { it.isNotBlank() && it.length <= 120 } ?: id
    val capabilities = listOf("imdb_search" to "Titles", "keyword_search" to "Keyword search", "series_support" to "Episodes")
        .filter { it.first in enabledCaps }.joinToString(" · ") { it.second }
    return ProviderListing(id, name) to capabilities
}

private fun yamlScalar(value: String): String? {
    val text = value.trim()
    if (text.isEmpty()) return null
    if (text.first() in listOf('\'', '"')) {
        val quote = text.first()
        val end = text.indexOf(quote, 1)
        if (end < 0 || text.substring(end + 1).trim().let { it.isNotEmpty() && !it.startsWith("#") }) return null
        return text.substring(1, end).takeUnless { it.any(Char::isISOControl) }
    }
    if (text.first() in "[{&*!>|") return null
    return text.substringBefore(" #").trim().takeUnless { it.isEmpty() || it.any(Char::isISOControl) }
}

internal class InstalledProviders(private val context: Context) {
    private val directory get() = File(context.filesDir, "provider-definitions")
    private val settings get() = context.getSharedPreferences("provider-definitions", Context.MODE_PRIVATE)

    suspend fun list() = withContext(Dispatchers.IO) {
        synchronized(lock) {
            directory.listFiles().orEmpty().filter {
                it.isFile && it.extension == "yaml" && safeProviderId(it.nameWithoutExtension) && it.length() in 1..MAX_BYTES.toLong()
            }.mapNotNull { file ->
                runCatching {
                    val (provider, caps) = parseProviderDefinition(file.nameWithoutExtension, file.readText())
                    InstalledDefinition(provider, settings.getBoolean(provider.id, true), caps)
                }.getOrNull()
            }.sortedBy { it.provider.name.lowercase() }
        }
    }

    suspend fun readEnabled(id: String): String? = withContext(Dispatchers.IO) {
        require(safeProviderId(id))
        synchronized(lock) {
            val file = File(directory, "$id.yaml")
            file.takeIf { settings.getBoolean(id, true) && it.isFile && it.length() in 1..MAX_BYTES.toLong() }
                ?.readText()
        }
    }

    suspend fun save(entry: ProviderListing, yaml: String) = withContext(Dispatchers.IO) {
        val payload = yaml.toByteArray()
        if (payload.size !in 1..MAX_BYTES) throw ProviderFailure(FailureKind.InvalidResponse)
        parseProviderDefinition(entry.id, yaml)
        synchronized(lock) {
            check(directory.isDirectory || directory.mkdirs())
            val file = AtomicFile(File(directory, "${entry.id}.yaml"))
            val output = file.startWrite()
            try { output.write(payload); file.finishWrite(output) }
            catch (e: Exception) { file.failWrite(output); throw e }
        }
    }

    suspend fun setEnabled(id: String, enabled: Boolean) = withContext(Dispatchers.IO) {
        require(safeProviderId(id))
        synchronized(lock) { check(settings.edit().putBoolean(id, enabled).commit()) }
    }

    suspend fun remove(id: String) = withContext(Dispatchers.IO) {
        require(safeProviderId(id))
        synchronized(lock) {
            AtomicFile(File(directory, "$id.yaml")).delete()
            check(settings.edit().remove(id).commit())
        }
    }

    private companion object { val lock = Any() }
}
