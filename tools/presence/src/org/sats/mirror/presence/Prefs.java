package org.sats.mirror.presence;

import android.content.Context;
import android.content.SharedPreferences;

/** All tunables. Stored in SharedPreferences "presence"; edited from MainActivity. */
final class Prefs {
    static final String FILE = "presence";

    // key, label, min, max, default
    static final Object[][] INTS = {
        {"enabled",     "Enabled (1/0)",                              0,   1,   1},
        {"darkLuma",    "Dark below mean luma (0-255)",               0, 120,  30},
        {"blockDelta",  "Block change threshold (luma levels)",       3,  80,  18},
        {"minBlocks",   "Changed blocks for a hit (of 768)",          1, 200,  10},
        {"maxPct",      "Ignore if more than % blocks change (light)",10, 100,  60},
        {"hits",        "Consecutive hits needed",                    1,  10,   2},
        {"ignoreSec",   "Ignore after screen off (s)",                0,  60,  15},
        {"fps",         "Analysed frames per second",                 1,  10,   5},
        {"bgPermille",  "Background adapt rate (per mille/frame)",    1, 300,  50},
        {"minWidth",    "Min camera width (px)",                    128,1280, 320},
        {"stream",      "Stream: 2 GPU (no HAL leak), 1 JPEG, 0 YUV",  0,   2,   2},
        {"cooldownSec", "Cooldown after a wake (s)",                  0, 120,  10},
    };

    static SharedPreferences sp(Context c) {
        return c.getSharedPreferences(FILE, Context.MODE_PRIVATE);
    }

    static int get(Context c, String key) {
        for (Object[] r : INTS) if (r[0].equals(key)) return sp(c).getInt(key, (Integer) r[4]);
        throw new IllegalArgumentException(key);
    }

    static void set(Context c, String key, int v) {
        sp(c).edit().putInt(key, v).apply();
    }
}
