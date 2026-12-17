package com.alehaaaa.nextup.android.providers

import org.json.JSONArray
import org.json.JSONObject
import java.net.URI
import java.time.Instant

internal enum class DebridService(val label: String, val host: String) {
    AllDebrid("AllDebrid", "api.alldebrid.com"),
    RealDebrid("Real-Debrid", "api.real-debrid.com"),
    TorBox("TorBox", "api.torbox.app"),
}
internal data class AccountStatus(val premium: Boolean?, val expires: Instant?)
internal data class AllDebridSubmission(val item: CloudItem, val ready: Boolean)
internal data class CloudItem(val id: String, val name: String, val infoHash: String? = null)
internal class CloudFile(
    val service: DebridService, val itemId: String, val fileId: String, val name: String, val bytes: Long?,
    internal val providerLink: String? = null,
) {
    override fun toString() = "CloudFile([redacted])"
}

/** Account calls. Adding a source is separate from looking up or opening ready files. */
internal class DebridClient(private val transport: ProviderTransport) {
    suspend fun account(service: DebridService, key: String): AccountStatus = when (service) {
        DebridService.AllDebrid -> allDebrid("/v4/user", key).obj("user").let {
            AccountStatus(it.opt("isPremium") as? Boolean, unix(it.optLong("premiumUntil", 0)))
        }
        DebridService.RealDebrid -> read(service, "/rest/1.0/user", key).let {
            if (it.string("username") == null) throw ProviderFailure(FailureKind.InvalidResponse)
            AccountStatus(it.string("type")?.let { type -> type == "premium" }, iso(it.string("expiration")))
        }
        DebridService.TorBox -> torBox("/v1/api/user/me", key).let {
            val user = it.optJSONObject("data") ?: throw ProviderFailure(FailureKind.InvalidResponse)
            AccountStatus((user.opt("plan") as? Number)?.toInt()?.let { plan -> plan > 0 }, iso(user.string("premium_expires_at")))
        }
    }

    suspend fun addSelectedAllDebrid(key: String, hash: String): AllDebridSubmission {
        require(isSourceHash(hash))
        val response = allDebrid("/v4/magnet/upload", key, mapOf("magnets[]" to "magnet:?xt=urn:btih:$hash"))
        val row = response.optJSONArray("magnets")?.takeIf { it.length() == 1 }?.optJSONObject(0)
            ?: throw ProviderFailure(FailureKind.InvalidResponse)
        if (row.optJSONObject("error") != null) throw ProviderFailure(FailureKind.Rejected)
        val returnedHash = row.string("hash")
        if (!hash.equals(returnedHash, ignoreCase = true))
            throw ProviderFailure(FailureKind.InvalidResponse)
        val id = row.opt("id")?.toString()?.takeIf { it.matches(Regex("[1-9][0-9]{0,17}")) }
            ?: throw ProviderFailure(FailureKind.InvalidResponse)
        val ready = row.opt("ready") as? Boolean ?: throw ProviderFailure(FailureKind.InvalidResponse)
        return AllDebridSubmission(CloudItem(id, "Selected source", hash), ready)
    }

    suspend fun submittedAllDebridIsReady(key: String, item: CloudItem): Boolean {
        require(item.id.matches(Regex("[1-9][0-9]{0,17}")) && item.infoHash?.let(::isSourceHash) == true)
        val reply = allDebrid("/v4.1/magnet/status", key, mapOf("id" to item.id))
        val row = reply.rows("magnets").singleOrNull { it.opt("id")?.toString() == item.id }
            ?: throw ProviderFailure(FailureKind.InvalidResponse)
        if (row.string("hash")?.equals(item.infoHash, ignoreCase = true) == false)
            throw ProviderFailure(FailureKind.InvalidResponse)
        return row.optInt("statusCode", -1) == 4
    }

    suspend fun readyLibrary(service: DebridService, key: String): List<CloudItem> = when (service) {
        DebridService.AllDebrid -> allDebrid("/v4.1/magnet/status", key, mapOf("status" to "ready"))
            .rows("magnets").filter { it.optInt("statusCode", 4) == 4 }.mapNotNull { item -> item.listItem("filename") }
        DebridService.RealDebrid -> {
            val result = transport.execute(HttpCall(endpoint(service.host, "/rest/1.0/torrents", mapOf("limit" to "100")),
                token = checkedKey(key)))
            if (result.code !in 200..299) throw when (result.code) {
                401, 403 -> ProviderFailure(FailureKind.Credentials)
                429 -> ProviderFailure(FailureKind.RateLimited)
                else -> ProviderFailure(FailureKind.Unavailable)
            }
            if (result.bytes.size > 1024 * 1024) throw ProviderFailure(FailureKind.InvalidResponse)
            val rows = try { JSONArray(result.bytes.toString(Charsets.UTF_8)) } catch (_: Exception) {
                throw ProviderFailure(FailureKind.InvalidResponse)
            }
            rows.objects().filter { it.string("status") == "downloaded" }.mapNotNull { it.listItem("filename") }
        }
        DebridService.TorBox -> torBox("/v1/api/torrents/mylist", key, mapOf("limit" to "100"))
            .optJSONArray("data")?.objects()?.filter { it.optBoolean("download_finished", false) && it.optBoolean("download_present", true) }
            ?.mapNotNull { it.listItem("name") }.orEmpty()
    }

    suspend fun files(service: DebridService, key: String, item: CloudItem): List<CloudFile> {
        require(item.id.matches(Regex("[A-Za-z0-9_-]{1,128}")))
        return when (service) {
            DebridService.AllDebrid -> {
                require(item.id.toLongOrNull()?.let { it > 0 } == true)
                val response = allDebrid("/v4/magnet/files", key, mapOf("id[]" to item.id))
                val root = response.rows("magnets").firstOrNull { it.opt("id")?.toString() == item.id }
                    ?: throw ProviderFailure(FailureKind.InvalidResponse)
                val files = mutableListOf<CloudFile>()
                fun walk(nodes: JSONArray, parent: String, depth: Int) {
                    if (depth > 10 || files.size >= 300) return
                    for (node in nodes.objects(300)) {
                        if (files.size >= 300) break
                        val name = node.string("n") ?: continue
                        val path = if (parent.isEmpty()) name else "$parent/$name"
                        val children = node.optJSONArray("e")
                        if (children != null) walk(children, path.take(400), depth + 1)
                        else files.add(CloudFile(service, item.id, files.size.toString(), path.take(500),
                            node.optLong("s", -1).takeIf { it >= 0 }, node.string("l")))
                    }
                }
                root.optJSONArray("files")?.let { walk(it, "", 0) }
                files.toList()
            }
            DebridService.RealDebrid -> {
                val row = read(service, "/rest/1.0/torrents/info/${item.id}", key)
                if (row.string("id") != item.id || row.string("status") != "downloaded")
                    throw ProviderFailure(FailureKind.InvalidResponse)
                val selected = row.rows("files").filter { it.optInt("selected") == 1 }.sortedBy { it.optLong("id") }
                val links = row.optJSONArray("links")
                // Do not guess if the provider cannot give a one-to-one pairing.
                val completeMapping = links?.length() == selected.size
                selected.mapIndexedNotNull { index, file ->
                    val id = file.optLong("id", -1).takeIf { it >= 0 } ?: return@mapIndexedNotNull null
                    CloudFile(service, item.id, id.toString(), file.string("path")?.trimStart('/')?.take(500) ?: return@mapIndexedNotNull null,
                        file.optLong("bytes", -1).takeIf { it >= 0 },
                        if (completeMapping) links?.optString(index)?.takeIf(String::isNotBlank) else null)
                }
            }
            DebridService.TorBox -> {
                require(item.id.toLongOrNull()?.let { it > 0 } == true)
                val row = torBox("/v1/api/torrents/mylist", key, mapOf("id" to item.id, "bypass_cache" to "true"))
                    .rows("data").firstOrNull { it.opt("id")?.toString() == item.id }
                    ?: throw ProviderFailure(FailureKind.InvalidResponse)
                if (!row.optBoolean("download_finished", false) || !row.optBoolean("download_present", true))
                    throw ProviderFailure(FailureKind.Rejected)
                row.rows("files").mapNotNull {
                    val id = it.optLong("id", -1).takeIf { id -> id >= 0 } ?: return@mapNotNull null
                    CloudFile(service, item.id, id.toString(), (it.string("name") ?: it.string("short_name"))?.take(500) ?: return@mapNotNull null,
                        it.optLong("size", -1).takeIf { size -> size >= 0 })
                }
            }
        }
    }

    suspend fun resolveFile(key: String, file: CloudFile): URI = when (file.service) {
        DebridService.TorBox -> torBoxDownload(key, file.itemId.toLong(), file.fileId.toLong())
        else -> resolveExistingLink(file.service, key, parsePublicDirect(file.providerLink))
    }

    suspend fun resolveExistingLink(service: DebridService, key: String, alreadyOwnedLink: URI): URI {
        parsePublicDirect(alreadyOwnedLink.toString())
        return when (service) {
            DebridService.AllDebrid -> parsePublicDirect(allDebrid("/v4/link/unlock", key, mapOf("link" to alreadyOwnedLink.toString())).string("link"))
            DebridService.RealDebrid -> parsePublicDirect(transport.json(post(service, "/rest/1.0/unrestrict/link", key,
                mapOf("link" to alreadyOwnedLink.toString()))).string("download"))
            DebridService.TorBox -> throw ProviderFailure(FailureKind.Rejected)
        }
    }

    suspend fun torBoxDownload(key: String, existingTorrent: Long, existingFile: Long): URI {
        require(existingTorrent > 0 && existingFile >= 0)
        val reply = transport.json(HttpCall(endpoint(DebridService.TorBox.host, "/v1/api/torrents/requestdl",
            mapOf("token" to checkedKey(key), "torrent_id" to existingTorrent.toString(), "file_id" to existingFile.toString(), "zip_link" to "false", "redirect" to "false")),
            maximumBytes = 65_536))
        if (!reply.optBoolean("success", false)) throw ProviderFailure(FailureKind.Rejected)
        return parsePublicDirect(reply.string("data"))
    }

    private suspend fun allDebrid(path: String, key: String, values: Map<String, String>? = null): JSONObject {
        val service = DebridService.AllDebrid
        val reply = if (values == null) read(service, path, key) else transport.json(post(service, path, key, values))
        if (reply.string("status") != "success") {
            val code = reply.optJSONObject("error")?.string("code")
            throw ProviderFailure(if (code in setOf("AUTH_BAD_APIKEY", "AUTH_MISSING_APIKEY", "AUTH_BLOCKED")) FailureKind.Credentials else FailureKind.Rejected)
        }
        return reply.obj("data")
    }

    private suspend fun torBox(path: String, key: String, query: Map<String, String> = emptyMap()): JSONObject {
        val reply = transport.json(HttpCall(endpoint(DebridService.TorBox.host, path, query), token = checkedKey(key)))
        if (!reply.optBoolean("success", false)) throw ProviderFailure(FailureKind.Rejected)
        return reply
    }

    private suspend fun read(service: DebridService, path: String, key: String) =
        transport.json(HttpCall(endpoint(service.host, path), token = checkedKey(key)))

    private fun post(service: DebridService, path: String, key: String, values: Map<String, String>) =
        HttpCall(endpoint(service.host, path), "POST", checkedKey(key), form(values).toByteArray(), "application/x-www-form-urlencoded")

    private fun JSONObject.rows(key: String): List<JSONObject> = when (val value = opt(key)) {
        is JSONArray -> value.objects(300)
        is JSONObject -> if (value.has("id")) listOf(value) else value.keys().asSequence().take(300)
            .mapNotNull { value.optJSONObject(it) }.toList()
        else -> emptyList()
    }

    private fun JSONObject.listItem(name: String): CloudItem? {
        val id = when (val value = opt("id")) {
            is Number -> value.toString()
            is String -> value
            else -> return null
        }
        if (!id.matches(Regex("[A-Za-z0-9_-]{1,128}"))) return null
        return CloudItem(id, string(name)?.take(250) ?: return null, string("hash")?.lowercase()?.takeIf(::isSourceHash))
    }

    private fun unix(s: Long) = s.takeIf { it in 1..253_402_300_799 }?.let(Instant::ofEpochSecond)
    private fun iso(s: String?) = s?.let { runCatching { Instant.parse(it) }.getOrNull() }
}
