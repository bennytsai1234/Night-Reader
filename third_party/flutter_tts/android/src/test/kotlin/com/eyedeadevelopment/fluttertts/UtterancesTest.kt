package com.eyedeadevelopment.fluttertts

import org.junit.Assert.*
import org.junit.Test

class UtterancesTest {
    private val speech = Utterances()

    @Test fun replacingWithoutCallbacksDropsOldText() {
        repeat(1000) { speech.submit(it.toString(), "句子$it", append = false) { true } }
        repeat(999) { assertNull(speech[it.toString()]) }
        assertFalse(speech.finish("998"))
        assertEquals("句子999", speech["999"])
        assertTrue(speech.finish("999"))
        assertNull(speech["999"])
        assertFalse(speech.finish("999"))
    }

    @Test fun stopOrEngineChangeInvalidatesAllCallbacks() {
        speech.submit("a", "甲", append = false) { true }
        speech.submit("b", "乙", append = true) { true }
        speech.clear()
        assertNull(speech["a"])
        assertNull(speech["b"])
        assertFalse(speech.finish("b"))
    }

    @Test fun queuedTextStaysAvailableUntilItsOwnTerminalEvent() {
        speech.submit("a", "甲", append = false) { true }
        speech.submit("b", "乙", append = true) { true }
        assertEquals("甲", speech["a"])
        assertFalse(speech.finish("a"))
        assertNull(speech["a"])
        assertEquals("乙", speech["b"])
        assertTrue(speech.finish("b"))
    }

    @Test fun pauseUsesOnlyTheCurrentRangeAndCanResumeTwice() {
        speech.submit("a", "短", false) { true }
        speech.submit("b", "換到較長的一句", false) { true }
        assertNull(speech.start("a"))
        assertFalse(speech.progress("a", 0, 1))
        assertFalse(speech.progress("b", 0, 99))
        assertTrue(speech.progress("b", 2, 4))
        speech.clear(pause = true)
        speech.submit("c", "換到較長的一句", false) { assertEquals("較長的一句", it); true }
        assertEquals(true, speech.start("c"))
        assertTrue(speech.progress("c", 2, 3))
        speech.clear(pause = true)
        speech.submit("d", "換到較長的一句", false) { assertEquals("的一句", it); true }
        speech.clear()
        speech.submit("e", "換到較長的一句", false) { assertEquals("換到較長的一句", it); true }
    }

    @Test fun rejectionPreservesOnlyTextNotAlreadyFlushedBySilence() {
        speech.submit("a", "甲", false) { true }
        assertFalse(speech.submit("b", "乙", false) { false })
        assertEquals("甲", speech["a"])
        speech.flushQueue()
        assertFalse(speech.submit("c", "丙", true) { false })
        assertNull(speech["a"])
    }

    @Test fun silenceBeforeResumePreservesThePausedOffset() {
        speech.submit("a", "前後", false) { true }
        speech.progress("a", 1, 2)
        assertTrue(speech.clear(pause = true))
        assertFalse(speech.clear(pause = true))
        speech.flushQueue()
        speech.submit("b", "前後", true) { assertEquals("後", it); true }
        assertEquals(true, speech.start("b"))
    }

    @Test fun lastCompletionDropsQueuedTextEvenIfAnEarlierCallbackIsMissing() {
        speech.submit("a", "甲", false) { true }
        speech.submit("b", "乙", true) { true }
        assertTrue(speech.finish("b"))
        assertNull(speech.start("a"))
        assertFalse(speech.progress("a", 0, 1))
    }
}
