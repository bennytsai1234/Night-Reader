package com.inkpage.reader;

import android.view.MotionEvent;
import androidx.annotation.Keep;

/** 移動時只記下繪圖時鐘。正文確認開始拖動，才可使用同一拍的編號一次。 */
final class ScrollStart {
    interface Clock { void post(Request request); }
    interface Target { void apply(long id); }

    private final Clock clock;
    private final Target target;
    private boolean tracking;
    private long downTime = -1;
    private boolean moved;
    private long id = -1;
    private long frameStart;
    private long deadline;
    private Request pending;

    static ScrollStart create(Target target) {
        try {
            System.loadLibrary("scroll_start");
            return new ScrollStart(ScrollStart::postVsync, target);
        } catch (UnsatisfiedLinkError unavailable) {
            return null;
        }
    }

    ScrollStart(Clock clock, Target target) {
        this.clock = clock;
        this.target = target;
    }

    void onTouch(int action, boolean singleFinger, long down) {
        if (action == MotionEvent.ACTION_DOWN) {
            cancel();
            if (singleFinger) downTime = down;
        } else if (action != MotionEvent.ACTION_MOVE || !singleFinger) {
            cancel();
        } else if (tracking) {
            moved = true;
            request();
        }
    }

    void watch(long down) {
        if (down >= 0 && down == downTime) tracking = true;
    }

    private void request() {
        if (pending != null) return;
        pending = new Request();
        clock.post(pending);
    }

    void cancel() {
        tracking = false;
        downTime = -1;
        moved = false;
        id = -1;
        pending = null;
    }

    void firstScroll(long startMicros) {
        // Flutter 的時間先加一個週期，Dart 還原後可能有 1 微秒的取整差。
        if (!tracking || startMicros / 1000 < downTime) return;
        long chosen = id;
        cancel();
        if (chosen >= 0 && Math.abs(frameStart / 1000 - startMicros) <= 1
                && System.nanoTime() < deadline) target.apply(chosen);
    }

    @Keep private static native void postVsync(Request request);

    final class Request {
        @Keep void deliver(long vsync, long start, long limit) {
            if (pending != this) return;
            pending = null;
            id = vsync;
            frameStart = start;
            deadline = limit;
            // 取樣可能在下一拍才消化這筆移動。手指停住就不再續約。
            if (moved) {
                moved = false;
                request();
            }
        }
    }
}
