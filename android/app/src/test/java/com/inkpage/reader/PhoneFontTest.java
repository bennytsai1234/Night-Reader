package com.inkpage.reader;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;

import android.graphics.Typeface;

import java.io.File;
import java.nio.file.Files;
import java.util.Map;

import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.annotation.Config;
import org.robolectric.annotation.GraphicsMode;

@RunWith(RobolectricTestRunner.class)
@Config(manifest = Config.NONE)
public class PhoneFontTest {
    @Test
    @Config(sdk = 24)
    public void beforeAndroid12UsesPlatformFallback() {
        assertNull(PhoneFont.INSTANCE.current(null, Typeface.DEFAULT));
    }

    @Test
    @GraphicsMode(GraphicsMode.Mode.NATIVE)
    @Config(sdk = {32, 37})
    public void returnsTheFontUsedForChineseAndSkipsUnchangedData() throws Exception {
        File sample = new File("../../test/fixtures/fonts/mixed_width_test.ttf").getCanonicalFile();
        Typeface face = Typeface.createFromFile(sample);
        Map<String, Object> current = PhoneFont.INSTANCE.current(null, face);
        assertNotNull(current);
        assertEquals(0, current.get("index"));
        if (current.containsKey("path")) {
            assertEquals(sample, new File((String) current.get("path")).getCanonicalFile());
        } else {
            assertArrayEquals(Files.readAllBytes(sample.toPath()), (byte[]) current.get("bytes"));
        }
        String key = (String) current.get("key");
        assertNotNull(key);
        assertEquals(Map.of("key", key), PhoneFont.INSTANCE.current(key, face));
    }
}
