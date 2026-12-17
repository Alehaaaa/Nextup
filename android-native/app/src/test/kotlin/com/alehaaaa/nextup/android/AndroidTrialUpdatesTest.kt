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
        "minSdk":28,"releasePage":"$page","apkUrl":"$download","sha256":"${"a".repeat(64)}","certificateSha256":"$RELEASE_SIGNER"}
    }""")

    @Test fun comparesNumericBuildCodesAndMinSdk() {
        assertEquals(UpdateResult.Available("0.1.0-alpha04", 4, 28, java.net.URI(page), java.net.URI(download), "a".repeat(64)), readUpdate(feed(), 3, 35))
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

    @Test fun refusesFeedClaimingAnotherSigner() {
        val wrong = feed()
        wrong.getJSONObject("release").put("certificateSha256", "0".repeat(64))
        assertEquals(UpdateResult.Unavailable, readUpdate(wrong, 3, 35))
    }

    @Test fun onlyObeysCanonicalApkUrlsAndKnownAssetRedirects() {
        fun uri(value: String) = java.net.URI(value)
        assertTrue(githubUpdateUrl(uri(download), false))
        assertFalse(githubUpdateUrl(uri(download.replace("alpha04.apk", "alpha03.apk")), false))
        assertFalse(githubUpdateUrl(uri(download + "?anything"), false))
        assertTrue(githubUpdateUrl(uri("https://release-assets.githubusercontent.com/github-production-release-asset-2e65be/123?id=abc"), true))
        assertFalse(githubUpdateUrl(uri("https://release-assets.githubusercontent.com.evil.example/github-production-release-asset-2e65be/123"), true))
        assertFalse(githubUpdateUrl(uri("http://release-assets.githubusercontent.com/github-production-release-asset-2e65be/123"), true))
        assertFalse(githubUpdateUrl(uri("https://user@release-assets.githubusercontent.com/github-production-release-asset-2e65be/123"), true))
    }

    @Test fun verifiesStreamLengthHashAndSizeBeforeInstalling() {
        val payload = "Only a checksum fixture".toByteArray()
        val sha = java.security.MessageDigest.getInstance("SHA-256").digest(payload).joinToString("") { "%02x".format(it) }
        val destination = java.io.ByteArrayOutputStream()
        var received: Long? = null
        assertEquals(payload.size.toLong(), copyAndVerifyUpdate(payload.inputStream(), destination, sha, payload.size.toLong()) { n, _ -> received = n })
        assertArrayEquals(payload, destination.toByteArray())
        assertEquals(payload.size.toLong(), received)
        assertThrows(InvalidUpdate::class.java) {
            copyAndVerifyUpdate(payload.inputStream(), destination, "b".repeat(64), -1) { _, _ -> }
        }
        assertThrows(InvalidUpdate::class.java) {
            copyAndVerifyUpdate(payload.inputStream(), destination, sha, -1, limit = 5) { _, _ -> }
        }
        assertThrows(InvalidUpdate::class.java) {
            copyAndVerifyUpdate(payload.inputStream(), destination, sha, payload.size.toLong() + 1) { _, _ -> }
        }
    }

    @Test fun validatesDownloadedApkPackageVersionSdkAndBothInstalledAndReleaseSignatures() {
        val release = readUpdate(feed(), 3, 35) as UpdateResult.Available
        val current = ApkIdentity(APP_ID, "0.1.0-alpha03", 3, 28, listOf(RELEASE_SIGNER))
        val next = current.copy(name = release.name, code = release.code.toLong())
        requireUpdateIdentity(release, next, current, 35)
        for (apk in listOf(next.copy(id = "wrong.app"), next.copy(code = 3),
            next.copy(name = current.name), next.copy(minSdk = 35),
            next.copy(signers = listOf("0".repeat(64))), next.copy(signers = emptyList()))) {
            assertThrows(InvalidUpdate::class.java) { requireUpdateIdentity(release, apk, current, 35) }
        }
        assertThrows(InvalidUpdate::class.java) {
            requireUpdateIdentity(release, next, current.copy(signers = listOf("0".repeat(64))), 35)
        }
    }

    @Test fun usesOnlyTheAndroidBranchAndHandlesNoRelease() = runBlocking {
        val checker = AndroidTrialUpdates(ProviderTransport {
            assertEquals(releaseFeedUri.path, it.uri.path)
            assertEquals(releaseFeedUri.host, it.uri.host)
            assertTrue(it.uri.query.startsWith("check="))
            assertNull(it.token)
            assertEquals("GET", it.method)
            HttpReply(200, feed().put("release", JSONObject.NULL).toString().toByteArray())
        })
        assertEquals(UpdateResult.NoRelease, checker.check(3, 35))
    }
}

@org.junit.runner.RunWith(org.robolectric.RobolectricTestRunner::class)
@org.robolectric.annotation.Config(sdk = [34])
class UpdateInstallReceiverTest {
    @Test fun onlyOwnPendingInstallCanOfferTheForegroundPrompt() {
        val app = org.robolectric.RuntimeEnvironment.getApplication()
        val prefs = app.getSharedPreferences("nextup_update_install", android.content.Context.MODE_PRIVATE)
        val coordinator = UpdateInstallCoordinator
        coordinator.resetMessage()
        prefs.edit().putInt("session", 713).commit()
        val outside = android.content.Intent(android.content.Intent.ACTION_VIEW, android.net.Uri.parse("package:$APP_ID"))
        fun result(id: Int, status: Int) = android.content.Intent("com.alehaaaa.nextup.android.trial.INSTALL_STATUS")
            .putExtra(android.content.pm.PackageInstaller.EXTRA_SESSION_ID, id)
            .putExtra(android.content.pm.PackageInstaller.EXTRA_STATUS, status)
            .putExtra(android.content.Intent.EXTRA_INTENT, outside)
        val receiver = UpdateInstallStatusReceiver()
        receiver.onReceive(app, result(712, android.content.pm.PackageInstaller.STATUS_PENDING_USER_ACTION))
        assertEquals(InstallStage.Idle, coordinator.stage.value)
        receiver.onReceive(app, result(713, android.content.pm.PackageInstaller.STATUS_PENDING_USER_ACTION))
        val confirm = coordinator.stage.value as InstallStage.Confirmation
        assertEquals(outside, confirm.intent)
        assertFalse(confirm.presented)
        assertNull(org.robolectric.Shadows.shadowOf(app).nextStartedActivity)
        receiver.onReceive(app, result(713, android.content.pm.PackageInstaller.STATUS_FAILURE_ABORTED))
        assertTrue(coordinator.stage.value is InstallStage.Error)
        assertFalse(prefs.contains("session"))
        coordinator.resetMessage()
    }
}
