package com.alehaaaa.nextup.android

import java.time.Instant
import org.junit.Assert.*
import org.junit.Test

class LibraryRulesTest {
    private fun episode(s: Int, e: Int, aired: Boolean = true) = Episode(EpisodeKey(s, e), "Episode $e", aired)

    @Test fun seasonEightHistoryDoesNotRewindToPilot() {
        val e7 = episode(8, 7)
        val e8 = episode(8, 8)
        assertEquals(e8, nextEpisode(listOf(e8, episode(1, 1), e7), setOf(e7.key), e7.key, null))
    }

    @Test fun exactUnfinishedEpisodeBeatsSelectionFallback() {
        val inProgress = episode(3, 7)
        assertEquals(inProgress, nextEpisode(listOf(episode(1, 1), inProgress), emptySet(), EpisodeKey(3, 6), inProgress.key))
    }

    @Test fun specialsAndFutureEpisodesDoNotAdvanceAutoplay() {
        val last = episode(2, 3)
        assertNull(nextEpisode(listOf(last, episode(0, 12), episode(2, 4, false)), setOf(last.key), last.key, null))
    }

    @Test fun timeLeftIsRoundedUpAndNoPercentageIsShown() {
        assertEquals("32min left", timeRemaining(660, 2580))
        assertEquals("1h 10min left", timeRemaining(100, 4300))
        assertEquals("1min left", timeRemaining(59, 60))
        assertNull(timeRemaining(0, 0))
        assertNull(timeRemaining(100, 100))
    }

    @Test fun trialBoundariesRejectEmptyPartialExpiredAndFutureReceipts() {
        val start = Instant.parse("2026-12-01T00:00:00Z")
        val expiry = start.plusSeconds(30 * 86400)
        assertEquals(TrialState.NotStarted, trialState(null, null, start))
        assertEquals(TrialState.Expired, trialState(start, null, start))
        assertEquals(TrialState.Expired, trialState(start, expiry, start.minusSeconds(1)))
        assertEquals(TrialState.Active, trialState(start, expiry, expiry.minusSeconds(1)))
        assertEquals(TrialState.Expired, trialState(start, expiry, expiry))
    }

    @Test fun invitesAreNotAutoCorrectedToUppercase() {
        assertTrue(validInviteFormat(" ABCDEF "))
        assertFalse(validInviteFormat("AbCDEF"))
        assertFalse(validInviteFormat("ABC1DEF"))
        assertFalse(validInviteFormat("ABCİEF"))
        assertFalse(validInviteFormat("ABCD"))
    }
}
