package org.sats.mirror.presence;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.View;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.SeekBar;
import android.widget.TextView;

/** Start/stop, live values, threshold sliders. While visible the service also runs with the screen on ("monitor"). */
public class MainActivity extends Activity {
    static final String EXTRA_AUTOSTART = "autostart";
    private final Handler h = new Handler(Looper.getMainLooper());
    private TextView live;

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        int pad = (int) (16 * getResources().getDisplayMetrics().density);
        LinearLayout col = new LinearLayout(this);
        col.setOrientation(LinearLayout.VERTICAL);
        col.setPadding(pad, pad, pad, pad);

        live = new TextView(this);
        live.setTextSize(18);
        live.setTypeface(android.graphics.Typeface.MONOSPACE);
        col.addView(live);

        LinearLayout row = new LinearLayout(this);
        row.addView(button("Start", v -> startSvc()));
        row.addView(button("Stop", v -> {
            Prefs.set(this, "enabled", 0);   // also disables autostart until Start is pressed again
            stopService(new Intent(this, PresenceService.class));
        }));
        row.addView(button("Test wake in 10 s", v -> {
            PresenceService s = PresenceService.instance;
            if (s != null) h.postDelayed(() -> s.wake("test button"), 10000);
        }));
        col.addView(row);

        for (Object[] p : Prefs.INTS) {
            final String key = (String) p[0];
            final int min = (Integer) p[2], max = (Integer) p[3];
            final TextView label = new TextView(this);
            label.setPadding(0, pad, 0, 0);
            SeekBar sb = new SeekBar(this);
            sb.setMax(max - min);
            int v = Prefs.get(this, key);
            sb.setProgress(v - min);
            label.setText(p[1] + ": " + v);
            sb.setOnSeekBarChangeListener(new SeekBar.OnSeekBarChangeListener() {
                @Override public void onProgressChanged(SeekBar s, int prog, boolean user) {
                    if (!user) return;
                    Prefs.set(MainActivity.this, key, prog + min);
                    label.setText(p[1] + ": " + (prog + min));
                }
                @Override public void onStartTrackingTouch(SeekBar s) { }
                @Override public void onStopTrackingTouch(SeekBar s) {
                    PresenceService s2 = PresenceService.instance;
                    if (s2 != null) s2.update();
                }
            });
            col.addView(label);
            col.addView(sb);
        }
        TextView help = new TextView(this);
        help.setPadding(0, pad, 0, 0);
        help.setText("While this screen is open the camera runs in monitor mode (values only, no wake). "
                + "Grid is 32x24 = 768 blocks. Logcat tag: MirrorPresence.");
        col.addView(help);
        ScrollView sv = new ScrollView(this);
        sv.addView(col);
        setContentView(sv);

        String[] need = {Manifest.permission.CAMERA, Manifest.permission.POST_NOTIFICATIONS};
        boolean missing = false;
        for (String n : need) missing |= checkSelfPermission(n) != PackageManager.PERMISSION_GRANTED;
        if (missing) requestPermissions(need, 1);
        else startSvc();
        if (getIntent().getBooleanExtra(EXTRA_AUTOSTART, false)) {
            Log.i(PresenceService.TAG, "autostart activity: service started, moving to back");
            h.postDelayed(() -> moveTaskToBack(true), 3000);
        }
    }

    /** singleTask: an autostart (e.g. MY_PACKAGE_REPLACED) while the activity already exists lands here, not in onCreate. */
    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        setIntent(i);
        if (i.getBooleanExtra(EXTRA_AUTOSTART, false)) {
            startSvc();
            Log.i(PresenceService.TAG, "autostart activity (existing): moving to back");
            h.postDelayed(() -> moveTaskToBack(true), 3000);
        }
    }

    @Override public void onRequestPermissionsResult(int rc, String[] p, int[] r) {
        if (checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) startSvc();
        else live.setText("Camera permission denied");
    }

    private void startSvc() {
        if (Prefs.get(this, "enabled") != 1) Prefs.set(this, "enabled", 1);
        startForegroundService(new Intent(this, PresenceService.class));
    }

    private Button button(String t, View.OnClickListener l) {
        Button b = new Button(this);
        b.setText(t);
        b.setOnClickListener(l);
        return b;
    }

    private final Runnable tick = new Runnable() {
        @Override public void run() {
            live.setText(String.format("state:   %s%nluma:    %d%nchanged: %d / %d%nhits:    %d%nfps:     %.1f%nwakes:   %d%nlast:    %s",
                    PresenceService.state, PresenceService.liveLuma, PresenceService.liveChanged, PresenceService.NB,
                    PresenceService.liveHits, PresenceService.liveFps, PresenceService.wakeCount, PresenceService.lastEvent));
            h.postDelayed(this, 500);
        }
    };

    @Override protected void onResume() {
        super.onResume();
        PresenceService.monitor = true;
        PresenceService s = PresenceService.instance;
        if (s != null) s.update();
        h.post(tick);
    }

    @Override protected void onPause() {
        super.onPause();
        PresenceService.monitor = false;
        PresenceService s = PresenceService.instance;
        if (s != null) s.update();
        h.removeCallbacks(tick);
    }
}
