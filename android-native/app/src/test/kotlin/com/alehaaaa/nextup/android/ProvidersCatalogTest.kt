package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.providers.*
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class ProvidersCatalogTest {
    private val catalog = """
        version: "1.0.0"
        engines:
          - name: "First fixture"
            path: "torrents/first-fixture.yaml"
          - path: 'torrents/first-fixture.yaml'
            name: 'Duplicate'
          - name: "Traversal"
            path: "torrents/../outside.yaml"
          - name: "Escaped host"
            path: "torrents/%2Foutside.yaml"
          - name: "Alias"
            path: *not-a-file
          - path: "torrents/second_fixture.yaml" # allowed
            name: Second fixture
    """.trimIndent()
    private val definition = """
        id: first-fixture
        display_name: "First fixture"
        capabilities:
          imdb_search: true
          series_support: false
        api:
          urls:
            imdb: "https://example.test/unused.json"
    """.trimIndent()

    @Test fun parsesSwiftsCatalogFormatAndSkipsUnsafeOrDuplicatePaths() {
        assertEquals(listOf(ProviderListing("first-fixture", "First fixture"), ProviderListing("second_fixture", "Second fixture")),
            parseProviderCatalog(catalog))
    }

    @Test fun fetchesOnlyExactSwiftRegistryAndExplicitDefinitionWithoutCredentials() = runBlocking {
        val calls = mutableListOf<HttpCall>()
        val client = ProvidersCatalog(ProviderTransport {
            calls.add(it)
            HttpReply(200, if (it.uri.path.endsWith("metadata.yaml")) catalog.toByteArray() else definition.toByteArray())
        })
        val entries = client.catalog()
        assertEquals(1, calls.size)
        assertEquals(definition, client.definition(entries.first()))
        assertEquals(listOf(
            "https://gitlab.com/mediacontent/search-engines/-/raw/main/torrents/metadata.yaml",
            "https://gitlab.com/mediacontent/search-engines/-/raw/main/torrents/first-fixture.yaml",
        ), calls.map { it.uri.toString() })
        assertTrue(calls.all { it.token == null && it.payload == null && !it.cinemetaRedirect })
    }

    @Test fun rejectsMismatchedIdAndMissingApi() {
        assertEquals("Titles", parseProviderDefinition("first-fixture", definition).second)
        assertThrows(ProviderFailure::class.java) { parseProviderDefinition("other", definition) }
        assertThrows(ProviderFailure::class.java) { parseProviderDefinition("first-fixture", "id: first-fixture") }
        assertThrows(ProviderFailure::class.java) { parseProviderDefinition("first-fixture", "id: first-fixture\n" + definition) }
    }
}

@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(sdk = [34])
class InstalledProvidersTest {
    @Test fun explicitInstallUpdateToggleAndRemovePersistAcrossStoreInstances() = runBlocking {
        val app = org.robolectric.RuntimeEnvironment.getApplication()
        val entry = ProviderListing("persistence_fixture", "Persistence fixture")
        val store = InstalledProviders(app)
        val definition = "id: ${entry.id}\ndisplay_name: Fixture\napi:\n  urls:\n"
        store.save(entry, definition)
        assertTrue(InstalledProviders(app).list().single { it.provider.id == entry.id }.enabled)
        store.setEnabled(entry.id, false)
        store.save(entry, definition.replace("Fixture", "Updated fixture"))
        val row = InstalledProviders(app).list().single { it.provider.id == entry.id }
        assertFalse(row.enabled)
        assertEquals("Updated fixture", row.provider.name)
        store.remove(entry.id)
        assertFalse(InstalledProviders(app).list().any { it.provider.id == entry.id })
    }
}
