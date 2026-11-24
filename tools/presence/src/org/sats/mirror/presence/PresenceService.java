package org.sats.mirror.presence;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.ServiceInfo;
import android.graphics.ImageFormat;
import android.hardware.camera2.CameraAccessException;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.OutputConfiguration;
import android.hardware.camera2.params.SessionConfiguration;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.util.Log;
import android.util.Range;
import android.util.Size;

import java.nio.ByteBuffer;
import java.util.Collections;

/**
 * Foreground service (type camera). While the screen is off it streams the lowest resolution from the webcam
 * at a low frame rate (by default into a SurfaceTexture, reduced to block means on the GPU, see GlLuma), gates on mean luma (dark room = never wake) and does block-wise frame
 * differencing against a running-average background. N consecutive frames with enough changed blocks
 * wake the screen. The camera is released whenever the screen is on (unless MainActivity is showing,
 * "monitor" mode, where values are only displayed).
 */
public class PresenceService extends Service {
    static final String TAG = "MirrorPresence";
    static final int GW = 32, GH = 24, NB = GW * GH;
    private static final String CH = "presence";
    private static final int NOTIF_ID = 1;

    static volatile PresenceService instance;
    static volatile boolean monitor;           // MainActivity visible: run the camera with the screen on too
    // live values for the UI
    static volatile String state = "stopped";
    static volatile int liveLuma = -1, liveChanged = -1, liveHits;
    static volatile float liveFps;
    static volatile String lastEvent = "";
    static volatile long wakeCount;

    private PowerManager pm;
    private PowerManager.WakeLock cpuLock;
    private HandlerThread thread;
    private Handler h;                         // camera + analysis thread
    private final Handler main = new Handler(Looper.getMainLooper());

    private CameraDevice cam;
    private CameraCaptureSession session;
    private ImageReader reader;
    private GlLuma gl;                         // stream=2: GPU path (SurfaceTexture + block means on the GPU)
    private boolean opening;

    private long screenOffAt, camOpenedAt, lastWakeAt, lastProc, statsAt, lightAt;
    private float[] bg;                        // background block means
    private float bgMean;
    private final float[] cur = new float[NB];
    private byte[] ybuf;
    private int dbgFrames;
    private int hits;
    // stats between periodic log lines
    private int sFrames, sLumaMin = 999, sLumaMax = -1, sChgMax; private long sLumaSum;

    private final BroadcastReceiver screenRx = new BroadcastReceiver() {
        @Override public void onReceive(Context c, Intent i) {
            boolean on = Intent.ACTION_SCREEN_ON.equals(i.getAction());
            Log.i(TAG, "screen " + (on ? "ON" : "OFF"));
            if (!on) screenOffAt = SystemClock.elapsedRealtime();
            update();
        }
    };

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public void onCreate() {
        super.onCreate();
        pm = getSystemService(PowerManager.class);
        cpuLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "MirrorPresence:cpu");
        cpuLock.setReferenceCounted(false);
        thread = new HandlerThread("presence-cam");
        thread.start();
        h = new Handler(thread.getLooper());
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel(CH, "Presence detector", NotificationManager.IMPORTANCE_LOW));
        IntentFilter f = new IntentFilter(Intent.ACTION_SCREEN_OFF);
        f.addAction(Intent.ACTION_SCREEN_ON);
        registerReceiver(screenRx, f);
        screenOffAt = SystemClock.elapsedRealtime();
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        PendingIntent pi = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE);
        Notification n = new Notification.Builder(this, CH)
                .setSmallIcon(android.R.drawable.ic_menu_camera)
                .setContentTitle("Mirror presence detector")
                .setContentText("Wakes the screen on motion (not in the dark)")
                .setContentIntent(pi).setOngoing(true).build();
        try {
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA);
        } catch (Exception e) {      // ForegroundServiceStartNotAllowedException / SecurityException
            Log.e(TAG, "startForeground(camera) refused: " + e);
            state = "FGS refused: " + e.getClass().getSimpleName();
            stopSelf();
            return START_NOT_STICKY;
        }
        instance = this;
        Log.i(TAG, "service started");
        update();
        return START_STICKY;
    }

    @Override public void onDestroy() {
        instance = null;
        try { unregisterReceiver(screenRx); } catch (Exception ignored) { }
        h.post(this::closeCamera);
        thread.quitSafely();
        cpuLock.release();
        state = "stopped";
        Log.i(TAG, "service stopped");
        super.onDestroy();
    }

    /** Open or close the camera according to screen state, monitor mode and the enabled setting. */
    void update() {
        h.post(() -> {
            boolean want = Prefs.get(this, "enabled") == 1 && (!pm.isInteractive() || monitor);
            if (want && cam == null && !opening) openCamera();
            else if (!want && (cam != null || opening)) { closeCamera(); state = "idle (screen on)"; }
        });
    }

    void restartCamera() {
        h.post(() -> { closeCamera(); });
        update();
    }

    private void openCamera() {
        CameraManager cm = getSystemService(CameraManager.class);
        try {
            String[] ids = cm.getCameraIdList();
            if (ids.length == 0) { state = "no camera"; Log.w(TAG, "no camera; retry in 30 s"); h.postDelayed(this::update, 30000); return; }
            String id = ids[0];
            CameraCharacteristics cc = cm.getCameraCharacteristics(id);
            StreamConfigurationMap map = cc.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
            Size best = null;
            Size[] sizes = stream() == 2 ? map.getOutputSizes(android.graphics.SurfaceTexture.class) : map.getOutputSizes(format());
            for (Size s : sizes) {
                if (s.getWidth() < Math.max(GW * 4, Prefs.get(this, "minWidth")) || s.getHeight() < GH * 4) continue;
                if (best == null || (long) s.getWidth() * s.getHeight() < (long) best.getWidth() * best.getHeight()) best = s;
            }
            int fps = Prefs.get(this, "fps");
            Range<Integer> fr = null;
            Range<Integer>[] ranges = cc.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES);
            if (ranges != null) for (Range<Integer> r : ranges) {
                if (r.getUpper() < fps) continue;
                if (fr == null || r.getUpper() < fr.getUpper() || (r.getUpper().equals(fr.getUpper()) && r.getLower() < fr.getLower())) fr = r;
            }
            final Size size = best; final Range<Integer> range = fr;
            Log.i(TAG, "opening camera " + id + " " + size + " fps range " + range);
            opening = true;
            state = "opening camera";
            cm.openCamera(id, new CameraDevice.StateCallback() {
                @Override public void onOpened(CameraDevice d) {
                    opening = false; cam = d; startSession(size, range);
                }
                @Override public void onDisconnected(CameraDevice d) {
                    Log.w(TAG, "camera disconnected (another app took it?); retry in 30 s");
                    opening = false; closeCamera(); state = "camera taken; retrying";
                    h.postDelayed(PresenceService.this::update, 30000);
                }
                @Override public void onError(CameraDevice d, int err) {
                    Log.e(TAG, "camera error " + err + "; retry in 30 s");
                    opening = false; closeCamera(); state = "camera error " + err;
                    h.postDelayed(PresenceService.this::update, 30000);
                }
            }, h);
        } catch (CameraAccessException | SecurityException | IllegalArgumentException e) {
            opening = false;
            state = "camera open failed: " + e.getClass().getSimpleName();
            Log.e(TAG, "camera open failed: " + e + "; retry in 30 s");
            h.postDelayed(this::update, 30000);
        }
    }

    private void startSession(Size size, Range<Integer> range) {
        final android.view.Surface target;
        try {
            if (stream() == 2) {
                gl = new GlLuma(GW, GH, h, st -> onGlFrame());
                target = gl.start(size.getWidth(), size.getHeight());
            } else {
                reader = ImageReader.newInstance(size.getWidth(), size.getHeight(), format(), 3);
                reader.setOnImageAvailableListener(this::onImage, h);
                target = reader.getSurface();
            }
        } catch (RuntimeException e) {
            Log.e(TAG, "output setup failed: " + e + "; retry in 30 s");
            state = "output setup failed"; closeCamera();
            h.postDelayed(this::update, 30000);
            return;
        }
        try {
            SessionConfiguration sc = new SessionConfiguration(SessionConfiguration.SESSION_REGULAR,
                    Collections.singletonList(new OutputConfiguration(target)),
                    h::post, new CameraCaptureSession.StateCallback() {
                @Override public void onConfigured(CameraCaptureSession s) {
                    if (cam == null) { s.close(); return; }
                    session = s;
                    try {
                        CaptureRequest.Builder b = cam.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                        b.addTarget(target);
                        // JPEG stream only: no thumbnail, so the HAL runs its (leaking) libjpeg encoder once per frame, not twice
                        if (stream() == 1) b.set(CaptureRequest.JPEG_THUMBNAIL_SIZE, new Size(0, 0));
                        if (range != null) b.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, range);
                        s.setRepeatingRequest(b.build(), null, h);
                        camOpenedAt = SystemClock.elapsedRealtime();
                        bg = null; hits = 0;
                        cpuLock.acquire();
                        state = "running";
                        Log.i(TAG, "streaming " + size + " @ " + range + " " + (stream() == 2 ? "GPU" : stream() == 1 ? "JPEG" : "YUV"));
                    } catch (CameraAccessException | IllegalStateException e) {
                        Log.e(TAG, "repeating request failed: " + e);
                    }
                }
                @Override public void onConfigureFailed(CameraCaptureSession s) {
                    Log.e(TAG, "session configure failed");
                    state = "session failed";
                }
            });
            cam.createCaptureSession(sc);
        } catch (CameraAccessException | IllegalStateException e) {
            Log.e(TAG, "createCaptureSession failed: " + e);
        }
    }

    private void closeCamera() {
        if (session != null) { try { session.close(); } catch (Exception ignored) { } session = null; }
        if (cam != null) { cam.close(); cam = null; Log.i(TAG, "camera closed"); }
        if (reader != null) { reader.close(); reader = null; }
        if (gl != null) { gl.release(); gl = null; }
        opening = false;
        liveFps = 0;
        if (cpuLock.isHeld()) cpuLock.release();
    }

    // ---------------------------------------------------------------------------------------- analysis
    private void onImage(ImageReader r) {
        Image img = r.acquireLatestImage();
        if (img == null) return;
        long now = SystemClock.elapsedRealtime();
        int fps = Prefs.get(this, "fps");
        if (now - lastProc < 1000 / fps - 30) { img.close(); return; }
        if (lastProc > 0) liveFps = 1000f / Math.max(1, now - lastProc);
        lastProc = now;
        try {
            if (img.getFormat() == ImageFormat.JPEG) jpegBlockMeans(img); else blockMeans(img);
        } finally {
            img.close();
        }
        analyse(now);
    }

    /** 2 = GPU (PRIVATE via SurfaceTexture), 1 = JPEG (BLOB) decoded here, 0 = YUV_420_888. */
    private int stream() { return Prefs.get(this, "stream"); }

    private int format() {
        return stream() == 1 ? ImageFormat.JPEG : stream() == 2 ? ImageFormat.PRIVATE : ImageFormat.YUV_420_888;
    }

    /** GPU path: called on the camera thread for every frame (already latched by GlLuma). */
    private void onGlFrame() {
        long now = SystemClock.elapsedRealtime();
        if (now - lastProc < 1000 / Prefs.get(this, "fps") - 30) return;
        if (lastProc > 0) liveFps = 1000f / Math.max(1, now - lastProc);
        lastProc = now;
        gl.read(cur);
        if (dbgFrames++ % 300 == 0) {
            float m = 0, lo = 255, hi = 0; for (float v : cur) { m += v; lo = Math.min(lo, v); hi = Math.max(hi, v); }
            Log.i(TAG, "GPU frame: block luma mean " + Math.round(m / NB) + " min " + Math.round(lo) + " max " + Math.round(hi));
        }
        analyse(now);
    }

    private final android.graphics.BitmapFactory.Options bmo = new android.graphics.BitmapFactory.Options();
    private int[] px;

    /** JPEG path: decode at 1/2..1/8 scale (libjpeg DCT scaling, cheap), then block means of the luma. */
    private void jpegBlockMeans(Image img) {
        ByteBuffer b = img.getPlanes()[0].getBuffer();
        int len = b.remaining();
        if (ybuf == null || ybuf.length < len) ybuf = new byte[len];
        b.get(ybuf, 0, len);
        int ss = 1;
        while (img.getWidth() / (ss * 2) >= GW * 4 && img.getHeight() / (ss * 2) >= GH * 4) ss *= 2;
        bmo.inSampleSize = ss;
        bmo.inPreferredConfig = android.graphics.Bitmap.Config.ARGB_8888;
        android.graphics.Bitmap bm = android.graphics.BitmapFactory.decodeByteArray(ybuf, 0, len, bmo);
        if (bm == null) { Log.w(TAG, "JPEG decode failed (" + len + " bytes)"); java.util.Arrays.fill(cur, 0); return; }
        int w = bm.getWidth(), hh = bm.getHeight();
        if (px == null || px.length < w * hh) px = new int[w * hh];
        bm.getPixels(px, 0, w, 0, 0, w, hh);
        bm.recycle();
        int bw = w / GW, bh = hh / GH;
        for (int gy = 0; gy < GH; gy++) for (int gx = 0; gx < GW; gx++) {
            int sum = 0, n = 0;
            for (int y = gy * bh; y < gy * bh + bh; y++) for (int x = gx * bw; x < gx * bw + bw; x++) {
                int c = px[y * w + x];
                sum += (77 * ((c >> 16) & 0xff) + 150 * ((c >> 8) & 0xff) + 29 * (c & 0xff)) >> 8; n++;
            }
            cur[gy * GW + gx] = n > 0 ? (float) sum / n : 0;
        }
        if (dbgFrames++ % 100 == 0) Log.i(TAG, "JPEG " + img.getWidth() + "x" + img.getHeight() + " " + len + " bytes -> " + w + "x" + hh);
    }

    /** Fill cur[] with the mean luma of each of the GW x GH blocks (subsampled). */
    private void blockMeans(Image img) {
        Image.Plane p = img.getPlanes()[0];
        ByteBuffer b = p.getBuffer();
        int rs = p.getRowStride(), ps = p.getPixelStride(), w = img.getWidth(), hh = img.getHeight();
        if (ybuf == null || ybuf.length < b.remaining()) ybuf = new byte[b.remaining()];
        int len = b.remaining();
        b.get(ybuf, 0, len);
        if (dbgFrames++ % 100 == 0) {   // raw sanity check of the Y plane now and then
            int mx = 0, nz = 0; long sm = 0;
            for (int i = 0; i < len; i++) { int v = ybuf[i] & 0xff; sm += v; if (v > mx) mx = v; if (v != 0) nz++; }
            Image.Plane u = img.getPlanes()[1];
            Log.i(TAG, "Y plane " + w + "x" + hh + " rs=" + rs + " ps=" + ps + " len=" + len + " mean=" + (sm / Math.max(1, len))
                    + " max=" + mx + " nonzero=" + nz + " U[0]=" + (u.getBuffer().get(0) & 0xff) + " ts=" + img.getTimestamp());
        }
        int bw = w / GW, bh = hh / GH, st = Math.max(1, Math.min(bw, bh) / 5);
        for (int gy = 0; gy < GH; gy++) for (int gx = 0; gx < GW; gx++) {
            int sum = 0, n = 0;
            for (int y = gy * bh; y < gy * bh + bh; y += st) {
                int row = y * rs;
                for (int x = gx * bw; x < gx * bw + bw; x += st) {
                    int idx = row + x * ps;
                    if (idx < len) { sum += ybuf[idx] & 0xff; n++; }
                }
            }
            cur[gy * GW + gx] = n > 0 ? (float) sum / n : 0;
        }
    }

    private void analyse(long now) {
        float mean = 0;
        for (float v : cur) mean += v;
        mean /= NB;
        int luma = Math.round(mean);
        boolean screenOn = pm.isInteractive();
        boolean dark = luma < Prefs.get(this, "darkLuma");

        if (bg == null) { bg = cur.clone(); bgMean = mean; }
        float gain = bgMean > 4 ? mean / bgMean : 1;   // global exposure/AE change (roughly multiplicative) is not motion
        int delta = Prefs.get(this, "blockDelta"), changed = 0;
        for (int i = 0; i < NB; i++) if (Math.abs(cur[i] - bg[i] * gain) > delta) changed++;

        // lighting, not motion: most blocks changed, or the overall brightness moved by more than 30 % (a lamp, AE
        // re-adjusting, light through a covered lens; gain compensation is only approximate when parts are clipped)
        boolean lightChange = changed * 100 > Prefs.get(this, "maxPct") * NB || Math.abs(gain - 1f) > 0.3f;
        if (lightChange) {
            if (now - lightAt > 3000) Log.i(TAG, "light change: changed=" + changed + " luma=" + luma + " gain=" + String.format("%.2f", gain));
            lightAt = now;
        }
        // after a light change (lamp, shadow over the lens, AE overshoot) the background is still settling: the frames
        // that return to the old brightness differ from it in large patches, which is not motion. Settle for 3 s.
        long ignoreUntil = Math.max(Math.max(screenOffAt + Prefs.get(this, "ignoreSec") * 1000L, camOpenedAt + 3000),
                lightAt + 3000);
        boolean warm = now >= ignoreUntil;

        if (warm && !dark && changed >= Prefs.get(this, "minBlocks")) logMask(changed, gain, delta, luma, lightChange);

        // adaptive background: slower where something changed so a person isn't absorbed at once
        float a = Prefs.get(this, "bgPermille") / 1000f;
        if (!warm || lightChange) a = 0.5f;   // settle fast during warm-up and after lights on/off
        for (int i = 0; i < NB; i++) {
            float d = cur[i] - bg[i];
            bg[i] += (Math.abs(cur[i] - bg[i] * gain) > delta ? a * 0.25f : a) * d;
        }
        bgMean += a * (mean - bgMean);

        if (!warm || dark || lightChange) hits = 0;
        else if (changed >= Prefs.get(this, "minBlocks")) {
            hits++;
            Log.i(TAG, "hit " + hits + ": changed=" + changed + " luma=" + luma + " bgLuma=" + Math.round(bgMean) + (screenOn ? " (screen on)" : ""));
        } else hits = 0;

        liveLuma = luma; liveChanged = changed; liveHits = hits;
        state = (screenOn ? "monitor" : "watching") + (dark ? ", DARK" : "") + (!warm ? ", ignoring" : "")
                + (lightChange ? ", light change" : "");

        if (hits >= Prefs.get(this, "hits")) {
            hits = 0;
            if (!screenOn && now - lastWakeAt > Prefs.get(this, "cooldownSec") * 1000L) {
                lastWakeAt = now;
                wake("motion: changed=" + changed + " luma=" + luma);
            } else if (screenOn) {
                lastEvent = "motion (screen already on) changed=" + changed;
            }
        }

        sFrames++; sLumaSum += luma; sLumaMin = Math.min(sLumaMin, luma); sLumaMax = Math.max(sLumaMax, luma);
        sChgMax = Math.max(sChgMax, changed);
        if (now - statsAt >= 30000) {
            if (statsAt > 0) Log.i(TAG, String.format("stats 30s: frames=%d fps=%.1f luma avg=%d min=%d max=%d changedMax=%d %s",
                    sFrames, sFrames / ((now - statsAt) / 1000f), sLumaSum / Math.max(1, sFrames), sLumaMin, sLumaMax, sChgMax, state));
            statsAt = now; sFrames = 0; sLumaSum = 0; sLumaMin = 999; sLumaMax = -1; sChgMax = 0;
        }
    }

    /** Log which blocks changed (no image data): '#' brighter, 'o' darker than the background. */
    private void logMask(int changed, float gain, int delta, int luma, boolean light) {
        StringBuilder sb = new StringBuilder();
        sb.append("mask changed=").append(changed).append(" luma=").append(luma).append(" gain=")
          .append(String.format("%.2f", gain)).append(light ? " (light change)" : "");
        for (int y = 0; y < GH; y++) {
            sb.append("\n  |");
            for (int x = 0; x < GW; x++) {
                float d = cur[y * GW + x] - bg[y * GW + x] * gain;
                sb.append(d > delta ? '#' : d < -delta ? 'o' : '.');
            }
            sb.append('|');
        }
        Log.d(TAG, sb.toString());
    }

    // -------------------------------------------------------------------------------------------- wake
    void wake(String why) {
        wakeCount++;
        lastEvent = "WAKE " + why;
        Log.i(TAG, "WAKE: " + why);
        @SuppressWarnings("deprecation")
        PowerManager.WakeLock wl = pm.newWakeLock(PowerManager.SCREEN_BRIGHT_WAKE_LOCK
                | PowerManager.ACQUIRE_CAUSES_WAKEUP | PowerManager.ON_AFTER_RELEASE, "MirrorPresence:wake");
        wl.acquire(3000);   // ON_AFTER_RELEASE: the normal screen-off timeout runs from the release
        main.postDelayed(() -> {
            if (pm.isInteractive()) { Log.i(TAG, "screen is on (wakelock path)"); return; }
            Log.w(TAG, "wakelock did not turn the screen on (TURN_SCREEN_ON appop?); trying WakeActivity");
            try {
                startActivity(new Intent(this, WakeActivity.class).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
            } catch (Exception e) { Log.e(TAG, "WakeActivity failed: " + e); }
            main.postDelayed(() -> Log.i(TAG, "after WakeActivity: interactive=" + pm.isInteractive()), 1500);
        }, 1500);
    }

    String dump() {
        return "state=" + state + " luma=" + liveLuma + " changed=" + liveChanged + " hits=" + liveHits
                + " fps=" + liveFps + " wakes=" + wakeCount + " interactive=" + pm.isInteractive()
                + " cam=" + (cam != null) + " last=" + lastEvent;
    }
}
