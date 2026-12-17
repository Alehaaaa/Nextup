package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.core.*
import java.net.URI
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class TrialProtocolTest {
    private val validSeed = """{"version":1,"allDebrid":"fakeFixtureCredential","omdb":"fixtureKey","tmdb":"abc.def.ghi"}""".toByteArray()

    @Test fun parityWithSwiftUsesV2NoSecretsInString() {
        val response = TrialProtocol(URI("https://trial.example/"), object : TrialTransport {
            override fun postJson(endpoint: URI, body: ByteArray, maximumResponseBytes: Int): TrialHttpResponse {
                assertEquals("https://trial.example/v2/activate", endpoint.toString())
                assertEquals(4096, maximumResponseBytes)
                val json = JSONObject(body.toString(Charsets.UTF_8))
                assertEquals("FIXTURE", json.getString("code"))
                assertTrue(json.getBoolean("wantsTMDB"))
                return TrialHttpResponse(200, validSeed)
            }
        }).redeem(" FIXTURE ")
        assertTrue(response is ActivationResult.Seed)
        assertFalse(response.toString().contains("fakeFixtureCredential"))
    }

    @Test fun mixedCaseAndMalformedInvitesDoNotCallNetwork() {
        val protocol = TrialProtocol(URI("https://trial.example"), object : TrialTransport {
            override fun postJson(endpoint: URI, body: ByteArray, maximumResponseBytes: Int): TrialHttpResponse =
                throw AssertionError("A malformed invite must never reach the transport")
        })
        assertSame(ActivationResult.BadInvite, protocol.redeem("badINVITE"))
    }

    @Test fun rejectRedirectsOversizedAndMalformedBodies() {
        assertSame(ActivationResult.Unavailable, parseTrialReply(302, validSeed))
        assertSame(ActivationResult.Unavailable, parseTrialReply(200, ByteArray(4097)))
        assertSame(ActivationResult.Unavailable, parseTrialReply(200, """{"version":1}""".toByteArray()))
        assertSame(ActivationResult.BadInvite, parseTrialReply(401, validSeed))
    }

    @Test fun activationOriginCannotContainCredentialsOrOverridePath() {
        listOf("http://trial.example", "https://name@trial.example", "https://trial.example:8443",
            "https://trial.example/path", "https://trial.example/?x=1", "https://trial.example/#x").forEach {
            assertThrows(IllegalArgumentException::class.java) { requireActivationOrigin(URI(it)) }
        }
    }
}
