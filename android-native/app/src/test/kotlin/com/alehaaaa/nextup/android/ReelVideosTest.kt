package com.alehaaaa.nextup.android

import com.alehaaaa.nextup.android.providers.*
import org.junit.Assert.*
import org.junit.Test
import org.json.JSONObject

class ReelVideosTest {
    @Test fun bestUsesRealSceneBeforeOfficialTrailerButRejectsTalk() {
        val featurette = ReelVideo("featuretted", "Behind the Scenes", "Clip", true)
        val teaser = ReelVideo("filmovietez", "Teaser", "Teaser", true)
        val trailer = ReelVideo("trailer0134", "Official Trailer", "Trailer", true)
        val scene = ReelVideo("clipvid0100", "The Arrival", "Clip", false)
        val officialScene = ReelVideo("clipvid0101", "The Reunion", "Clip", true)
        assertEquals(officialScene, bestReelVideo(listOf(featurette, teaser, trailer, scene, officialScene)))
        assertEquals(trailer, bestReelVideo(listOf(featurette, teaser, trailer)))
    }

    @Test fun validatesIdSiteAndKeepsOrderedMix() {
        val json = JSONObject("""{"results":[{"site":"YouTube","type":"Clip","key":"clipvid0100","name":"Real scene"},{"site":"Vimeo","type":"Clip","key":"clipvid0101","name":"Other site"},{"site":"YouTube","type":"Clip","key":"../evil","name":"Bad ID"}]}""")
        assertEquals(listOf("clipvid0100"), parseReelVideos(json).map { it.id })
        assertEquals(listOf(1, 4, 2, 5, 3), alternateReelKinds(listOf(1, 2, 3), listOf(4, 5)))
    }

    @Test fun officialPlayerHasNativeApplicationOriginAndControls() {
        val html = reelPlayerHtml("clipvid0100", "https://com.alehaaaa.nextup.android.trial")
        assertTrue(html.contains("https://www.youtube.com/iframe_api"))
        assertTrue(html.contains("origin:'https://com.alehaaaa.nextup.android.trial'"))
        assertTrue(html.contains("controls:1"))
        assertTrue(html.contains("onAutoplayBlocked"))
        assertThrows(IllegalArgumentException::class.java) {
            reelPlayerHtml("';javascript", "https://com.alehaaaa.nextup.android.trial")
        }
    }
}
