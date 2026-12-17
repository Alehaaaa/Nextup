package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.providers.HttpReply
import com.alehaaaa.nextup.android.providers.ProviderTransport
import com.alehaaaa.nextup.android.updates.*
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

class AndroidTrialUpdatesTest {
    private val page = "https://github.com/Alehaaaa/Nextup/releases/tag/android-trial-v0.1.0-alpha04"
    private val download = "https://github.com/Alehaaaa/Nextup/releases/download/android-trial-v0.1.0-alpha04/Nextup-Android-Trial-0.1.0-alpha04.apk"
    private fun feed(): JSONObject = JSONObject("""{
      "schema":1,"channel":"android-trial","applicationId":"com.alehaaaa.nextup.android.trial",
      "release":{"tag":"android-trial-v0.1.0-alpha04","versionName":"0.1.0-alpha04","versionCode":4,
        "minSdk":28,"releasePage":"$page","apkUrl":"$download","sha256":"${"a".repeat(64)}"}
    }""")

    @Test fun comparesNumericBuildCodesAndMinSdk() {
        assertEquals(UpdateResult.Available("0.1.0-alpha04", 4, java.net.URI(page)), readUpdate(feed(), 3, 35))
        assertEquals(UpdateResult.Current, readUpdate(feed(), 4, 35))
        assertEquals(UpdateResult.Current, readUpdate(feed(), 100, 35))
        assertEquals(UpdateResult.UnsupportedDevice, readUpdate(feed(), 3, 27))
    }

    @Test fun rejectsWrongChannelFeedTagOrAsset() {
        assertEquals(UpdateResult.Unavailable, readUpdate(feed().put("channel", "mac-trial"), 3, 35))
        val mismatched = feed()
        mismatched.getJSONObject("release").put("tag", "native-build-4")
        assertEquals(UpdateResult.Unavailable, readUpdate(mismatched, 3, 35))
        val redirected = feed()
        redirected.getJSONObject("release").put("apkUrl", "https://elsewhere.example/signed.apk")
        assertEquals(UpdateResult.Unavailable, readUpdate(redirected, 3, 35))
    }

    @Test fun usesOnlyTheAndroidBranchAndHandlesNoRelease() = runBlocking {
        val checker = AndroidTrialUpdates(ProviderTransport {
            assertEquals(releaseFeedUri, it.uri)
            assertNull(it.token)
            assertEquals("GET", it.method)
            HttpReply(200, feed().put("release", JSONObject.NULL).toString().toByteArray())
        })
        assertEquals(UpdateResult.NoRelease, checker.check(3, 35))
    }
}
