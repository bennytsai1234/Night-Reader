package com.inkpage.reader;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;

import android.app.Activity;
import android.app.ActivityManager.TaskDescription;
import android.graphics.drawable.ColorDrawable;
import android.os.Build;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.Robolectric;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.Shadows;
import org.robolectric.annotation.Config;

// 用真正的儲存、讀回與套色路徑，截取 App 送給系統的值。系統如何合成畫面在測試範圍外。
@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE, sdk = {24, 32, 33, 37})
public class WindowColorsTest {
    private static final int PAPER = 0xfffaf4e7;
    private static final int INK = 0xff223349;

    public static class RecordingActivity extends Activity {
        TaskDescription lastTask;

        @Override public void setTaskDescription(TaskDescription task) {
            lastTask = task;
        }
    }

    @Test public void restoringTheWindowAlsoColorsBothSystemBars() {
        try (var controller = Robolectric.buildActivity(RecordingActivity.class).create()) {
            RecordingActivity activity = controller.get();
            checkWindow(activity, "dark", INK);
            checkWindow(activity, "light", PAPER);
        }
    }

    private static void checkWindow(RecordingActivity activity, String mode, int expected) {
        new WindowColors(mode, PAPER, INK).save(activity);
        activity.lastTask = null;
        assertEquals(expected, WindowColors.Companion.load(activity).applyTo(activity));
        ColorDrawable background = (ColorDrawable) Shadows.shadowOf(activity.getWindow())
                .getBackgroundDrawable();
        assertEquals(expected, background.getColor());
        if (Build.VERSION.SDK_INT < 33) {
            assertNull(activity.lastTask);
            return;
        }
        assertNotNull(activity.lastTask);
        assertEquals(expected, activity.lastTask.getPrimaryColor());
        assertEquals(expected, activity.lastTask.getBackgroundColor());
        assertEquals(expected, activity.lastTask.getStatusBarColor());
        assertEquals(expected, activity.lastTask.getNavigationBarColor());
    }
}
