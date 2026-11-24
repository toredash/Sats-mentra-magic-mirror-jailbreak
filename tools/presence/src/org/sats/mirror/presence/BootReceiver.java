package org.sats.mirror.presence;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

/**
 * Autostart. Android 15+ forbids starting a camera-type FGS from BOOT_COMPLETED, and a camera FGS only gets
 * "while-in-use" camera access if it is started while the app is in the foreground. So the receiver brings up
 * MainActivity, which starts the service while it is on top and then moves itself to the back. That
 * background activity start needs the SYSTEM_ALERT_WINDOW appop
 * (appops set org.sats.mirror.presence SYSTEM_ALERT_WINDOW allow).
 * Also hosts adb debug actions (TEST_BOOT, TEST_WAKE, DUMP).
 */
public class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent i) {
        String a = String.valueOf(i.getAction());
        Log.i(PresenceService.TAG, "receiver: " + a);
        if (a.endsWith(".DUMP")) {
            PresenceService s = PresenceService.instance;
            Log.i(PresenceService.TAG, "DUMP: " + (s == null ? "service not running, state=" + PresenceService.state : s.dump()));
            return;
        }
        if (a.endsWith(".SET")) {   // --es key <name> --ei value <n>; reopens the camera
            String k = i.getStringExtra("key");
            Prefs.set(c, k, i.getIntExtra("value", Prefs.get(c, k)));
            Log.i(PresenceService.TAG, "SET " + k + "=" + Prefs.get(c, k));
            PresenceService s = PresenceService.instance;
            if (s != null) s.restartCamera();
            return;
        }
        if (a.endsWith(".TEST_WAKE")) {
            PresenceService s = PresenceService.instance;
            int delay = i.getIntExtra("delay", 0);
            if (s == null) { Log.w(PresenceService.TAG, "TEST_WAKE: service not running"); return; }
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> s.wake("TEST_WAKE"), delay * 1000L);
            return;
        }
        if (Prefs.get(c, "enabled") != 1) { Log.i(PresenceService.TAG, "disabled; not autostarting"); return; }
        if (PresenceService.instance != null) { Log.i(PresenceService.TAG, "already running"); return; }
        Intent act = new Intent(c, MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_NO_ANIMATION)
                .putExtra(MainActivity.EXTRA_AUTOSTART, true);
        try {
            c.startActivity(act);
            Log.i(PresenceService.TAG, "autostart: launched MainActivity (it starts the service and goes to the back)");
        } catch (Exception e) {
            Log.e(PresenceService.TAG, "autostart: activity launch failed: " + e);
        }
    }
}
