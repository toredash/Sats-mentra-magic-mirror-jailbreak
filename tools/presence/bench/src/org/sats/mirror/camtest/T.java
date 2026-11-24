package org.sats.mirror.camtest;

import android.app.*;
import android.content.Intent;
import android.graphics.ImageFormat;
import android.hardware.camera2.*;
import android.hardware.camera2.params.*;
import android.media.Image;
import android.media.ImageReader;
import android.os.*;
import android.util.Log;
import android.util.Range;
import java.util.Collections;

/** Camera HAL leak bench. am start-foreground-service -n org.sats.mirror.camtest/.T --es mode stream|single|openclose|session
 *  --es fmt jpeg|yuv|priv --ei w 320 --ei h 240 --ei n 300 --ei fps 5 --ei interval 2000 --ei sessions 1 */
public class T extends Service {
    static final String TAG = "CamTest";
    HandlerThread th; Handler h; PowerManager.WakeLock wl;
    String mode, fmtS; int w, hh, n, fps, interval, sessions, sess, got, fmt; boolean thumb0;
    CameraManager cm; CameraDevice cam; CameraCaptureSession ses; ImageReader rd; boolean busy;

    @Override public IBinder onBind(Intent i) { return null; }

    @Override public int onStartCommand(Intent it, int f, int id) {
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("t", "t", NotificationManager.IMPORTANCE_LOW));
        startForeground(1, new Notification.Builder(this, "t").setSmallIcon(android.R.drawable.ic_menu_camera).setContentTitle("CamTest").build());
        if (busy) { Log.w(TAG, "busy"); return START_NOT_STICKY; }
        busy = true;
        if (th == null) { th = new HandlerThread("ct"); th.start(); h = new Handler(th.getLooper()); }
        wl = getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "camtest");
        wl.acquire(3600_000);
        mode = s(it, "mode", "stream"); fmtS = s(it, "fmt", "jpeg");
        w = it.getIntExtra("w", 320); hh = it.getIntExtra("h", 240); n = it.getIntExtra("n", 100);
        fps = it.getIntExtra("fps", 5); interval = it.getIntExtra("interval", 2000); sessions = it.getIntExtra("sessions", 1); thumb0 = it.getIntExtra("thumb0", 0) == 1;
        fmt = fmtS.equals("yuv") ? ImageFormat.YUV_420_888 : fmtS.equals("priv") ? ImageFormat.PRIVATE : ImageFormat.JPEG;
        cm = getSystemService(CameraManager.class);
        sess = 0;
        Log.i(TAG, "START mode=" + mode + " fmt=" + fmtS + " " + w + "x" + hh + " n=" + n + " fps=" + fps + " interval=" + interval + " sessions=" + sessions + " thumb0=" + thumb0);
        h.post(this::open);
        return START_NOT_STICKY;
    }
    static String s(Intent i, String k, String d) { String v = i.getStringExtra(k); return v == null ? d : v; }

    void open() {
        try {
            String cid = cm.getCameraIdList()[0];
            cm.openCamera(cid, new CameraDevice.StateCallback() {
                public void onOpened(CameraDevice d) { cam = d; afterOpen(); }
                public void onDisconnected(CameraDevice d) { Log.e(TAG, "disconnected"); finish("ERR disconnected"); }
                public void onError(CameraDevice d, int e) { Log.e(TAG, "error " + e); finish("ERR " + e); }
            }, h);
        } catch (Exception e) { finish("ERR open " + e); }
    }

    void afterOpen() {
        if (mode.equals("openclose")) { closeAll(); next(); return; }
        rd = ImageReader.newInstance(w, hh, fmt, 4);
        got = 0;
        rd.setOnImageAvailableListener(r -> {
            Image im = r.acquireNextImage(); if (im == null) return;
            if (got == 0) Log.i(TAG, "first image " + im.getWidth() + "x" + im.getHeight() + " fmt " + im.getFormat()
                    + (im.getFormat() == ImageFormat.JPEG ? " bytes " + im.getPlanes()[0].getBuffer().remaining() : ""));
            im.close(); got++;
            if (mode.equals("stream") && got >= n) { closeAll(); next(); }
            else if (mode.equals("single")) { if (got >= n) { closeAll(); next(); } else h.postDelayed(this::single, interval); }
        }, h);
        try {
            cam.createCaptureSession(new SessionConfiguration(SessionConfiguration.SESSION_REGULAR,
                Collections.singletonList(new OutputConfiguration(rd.getSurface())), h::post,
                new CameraCaptureSession.StateCallback() {
                    public void onConfigured(CameraCaptureSession s) {
                        ses = s;
                        if (mode.equals("session")) { closeAll(); next(); return; }
                        if (mode.equals("stream")) {
                            try { CaptureRequest.Builder b = req(CameraDevice.TEMPLATE_PREVIEW); s.setRepeatingRequest(b.build(), null, h); }
                            catch (Exception e) { finish("ERR rep " + e); }
                        } else single();
                    }
                    public void onConfigureFailed(CameraCaptureSession s) { finish("ERR configure"); }
                }));
        } catch (Exception e) { finish("ERR session " + e); }
    }

    CaptureRequest.Builder req(int tpl) throws CameraAccessException {
        CaptureRequest.Builder b = cam.createCaptureRequest(tpl);
        b.addTarget(rd.getSurface());
        b.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, new Range<>(fps, fps));
        if (thumb0) b.set(CaptureRequest.JPEG_THUMBNAIL_SIZE, new android.util.Size(0, 0));
        return b;
    }

    void single() {
        if (ses == null) return;
        try { ses.capture(req(CameraDevice.TEMPLATE_STILL_CAPTURE).build(), null, h); } catch (Exception e) { finish("ERR cap " + e); }
    }

    void next() {
        sess++;
        if (sess >= sessions) { finish("DONE"); return; }
        h.postDelayed(this::open, 300);
    }

    void closeAll() {
        if (ses != null) { try { ses.close(); } catch (Exception ignored) { } ses = null; }
        if (cam != null) { cam.close(); cam = null; }
        if (rd != null) { rd.close(); rd = null; }
    }

    void finish(String why) {
        closeAll();
        Log.i(TAG, why + " mode=" + mode + " fmt=" + fmtS + " " + w + "x" + hh + " sessions=" + sess + " lastFrames=" + got);
        busy = false;
        if (wl.isHeld()) wl.release();
        stopForeground(true); stopSelf();
    }
}
