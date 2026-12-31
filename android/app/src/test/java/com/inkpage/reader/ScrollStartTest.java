package com.inkpage.reader;

import static android.view.MotionEvent.*;
import static org.junit.Assert.*;

import java.util.ArrayList;
import java.util.List;
import org.junit.Test;

public class ScrollStartTest {
    private final List<ScrollStart.Request> requests = new ArrayList<>();
    private final List<Long> applied = new ArrayList<>();
    private final ScrollStart start = new ScrollStart(requests::add, applied::add);

    private void drag() {
        start.onTouch(ACTION_DOWN, true, 42);
        start.watch(42);
        start.onTouch(ACTION_MOVE, true, 42);
    }

    @Test public void onlyConfirmedScrollAppliesOneTimeline() {
        drag();
        start.onTouch(ACTION_MOVE, true, 42);
        requests.get(0).deliver(42, 51000000, Long.MAX_VALUE);
        assertTrue(applied.isEmpty());
        start.firstScroll(51000);
        start.firstScroll(51000);
        start.onTouch(ACTION_MOVE, true, 42);
        requests.get(0).deliver(43, 51000000, Long.MAX_VALUE);
        assertEquals(2, requests.size());
        assertEquals(List.of(42L), applied);
    }

    @Test public void onlyTheTouchedReaderCanAskForAClock() {
        start.onTouch(ACTION_DOWN, true, 45);
        start.watch(42);
        start.onTouch(ACTION_MOVE, true, 45);
        assertTrue(requests.isEmpty());
        start.watch(45);
        start.onTouch(ACTION_MOVE, true, 45);
        requests.get(0).deliver(8, 51000000, Long.MAX_VALUE);
        requests.get(1).deliver(9, 59300000, Long.MAX_VALUE);
        assertEquals(2, requests.size());
        start.firstScroll(59300);
        assertEquals(List.of(9L), applied);
    }

    @Test public void tapStylusAndSecondFingerNeverStartPacing() {
        start.onTouch(ACTION_DOWN, true, 42);
        start.onTouch(ACTION_UP, true, 42);
        start.onTouch(ACTION_DOWN, false, 42);
        start.onTouch(ACTION_MOVE, false, 42);
        start.onTouch(ACTION_DOWN, true, 42);
        start.onTouch(ACTION_POINTER_DOWN, false, 42);
        start.onTouch(ACTION_POINTER_UP, false, 42);
        start.onTouch(ACTION_MOVE, true, 42);
        assertTrue(requests.isEmpty());
    }

    @Test public void endedOrInterruptedMovesCannotAffectLaterFrames() {
        for (int action : new int[]{ACTION_UP, ACTION_CANCEL, ACTION_POINTER_DOWN}) {
            drag();
            start.onTouch(action, true, 42);
            requests.get(requests.size() - 1).deliver(17, 51000000, Long.MAX_VALUE);
        }
        drag();
        start.cancel();
        requests.get(3).deliver(22, 51000000, Long.MAX_VALUE);
        start.firstScroll(51000);
        assertTrue(applied.isEmpty());
    }

    @Test public void dropIfFrameOrGestureChangedAfterClockDelivery() {
        drag();
        requests.get(0).deliver(5, 51000000, Long.MAX_VALUE);
        start.firstScroll(59300);
        start.onTouch(ACTION_MOVE, true, 42);
        assertEquals(2, requests.size());
        start.cancel();
        start.firstScroll(51000);
        assertTrue(applied.isEmpty());
    }

    @Test public void previousTouchCannotConsumeNewRequest() {
        drag();
        drag();
        requests.get(0).deliver(7, 51000000, Long.MAX_VALUE);
        requests.get(1).deliver(8, 51000000, Long.MAX_VALUE);
        start.firstScroll(50999);
        assertEquals(List.of(8L), applied);
    }

    @Test public void noRetryAfterDeadlineOrInvalidId() {
        drag();
        requests.get(0).deliver(1, 51000000, System.nanoTime() - 1);
        start.firstScroll(51000);
        start.onTouch(ACTION_MOVE, true, 42);
        drag();
        requests.get(2).deliver(-1, 51000000, Long.MAX_VALUE);
        start.firstScroll(51000);
        assertEquals(4, requests.size());
        assertTrue(applied.isEmpty());
    }
}
