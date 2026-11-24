package org.sats.mirror.presence;

import android.graphics.SurfaceTexture;
import android.opengl.EGL14;
import android.opengl.EGLConfig;
import android.opengl.EGLContext;
import android.opengl.EGLDisplay;
import android.opengl.EGLSurface;
import android.opengl.GLES11Ext;
import android.opengl.GLES20;
import android.os.Handler;
import android.view.Surface;

import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.FloatBuffer;

/**
 * GPU path ("stream=2"): the camera renders into a SurfaceTexture (PRIVATE gralloc buffers, the same path a camera
 * preview uses), and a tiny GLES2 pass reduces each frame to a gw x gh grid of block-mean luma that is read back with
 * glReadPixels (3 KB per frame).
 *
 * Why: with a JPEG (BLOB) stream the Android 10 external camera HAL re-encodes every frame with libjpeg and never
 * calls jpeg_destroy_compress(), leaking ~5.5 KB of native heap per frame for the life of the HAL process. With a
 * PRIVATE stream the HAL only decodes the webcam's MJPEG (hardware) and scales with RGA; nothing is encoded. The
 * YUV_420_888 CPU path is not an option on this HAL (the buffers read back as zeros).
 *
 * All methods must be called on the handler thread passed to the constructor (the EGL context is current there).
 */
final class GlLuma implements SurfaceTexture.OnFrameAvailableListener {
    interface Sink { void onFrame(SurfaceTexture st); }

    private static final String VS =
            "attribute vec2 aPos;\n" +
            "uniform mat4 uTex;\n" +
            "varying vec2 vUv;\n" +
            "void main() {\n" +
            "  vUv = (uTex * vec4(aPos * 0.5 + 0.5, 0.0, 1.0)).xy;\n" +
            "  gl_Position = vec4(aPos, 0.0, 1.0);\n" +
            "}\n";
    // 4x4 bilinear taps spread over the block (each tap already averages 2x2 texels) = block mean of ~64 texels
    private static final String FS =
            "#extension GL_OES_EGL_image_external : require\n" +
            "precision mediump float;\n" +
            "uniform samplerExternalOES uCam;\n" +
            "uniform vec2 uStep;\n" +       // block size / 4 in texture coordinates
            "varying vec2 vUv;\n" +
            "void main() {\n" +
            "  vec3 s = vec3(0.0);\n" +
            "  for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++)\n" +
            "    s += texture2D(uCam, vUv + (vec2(float(x), float(y)) - 1.5) * uStep).rgb;\n" +
            "  float l = dot(s / 16.0, vec3(0.299, 0.587, 0.114));\n" +
            "  gl_FragColor = vec4(l, l, l, 1.0);\n" +
            "}\n";

    private final int gw, gh;
    private final Handler h;
    private final Sink sink;
    private EGLDisplay dpy = EGL14.EGL_NO_DISPLAY;
    private EGLContext ctx = EGL14.EGL_NO_CONTEXT;
    private EGLSurface pb = EGL14.EGL_NO_SURFACE;
    private int prog, camTex, fbo, fboTex, aPos, uTex, uStep, uCam;
    private SurfaceTexture st;
    private Surface surface;
    private final float[] texM = new float[16];
    private final ByteBuffer px;
    private final FloatBuffer quad;
    private int w, hh;

    GlLuma(int gw, int gh, Handler h, Sink sink) {
        this.gw = gw; this.gh = gh; this.h = h; this.sink = sink;
        px = ByteBuffer.allocateDirect(gw * gh * 4).order(ByteOrder.nativeOrder());
        quad = ByteBuffer.allocateDirect(8 * 4).order(ByteOrder.nativeOrder()).asFloatBuffer();
        quad.put(new float[] {-1, -1, 1, -1, -1, 1, 1, 1}).position(0);
    }

    /** Creates EGL/GL objects and the camera output Surface of the given size. */
    Surface start(int width, int height) {
        w = width; hh = height;
        dpy = EGL14.eglGetDisplay(EGL14.EGL_DEFAULT_DISPLAY);
        int[] v = new int[2];
        if (!EGL14.eglInitialize(dpy, v, 0, v, 1)) throw new RuntimeException("eglInitialize failed");
        EGLConfig[] cfg = new EGLConfig[1];
        int[] n = new int[1];
        EGL14.eglChooseConfig(dpy, new int[] {
                EGL14.EGL_RENDERABLE_TYPE, EGL14.EGL_OPENGL_ES2_BIT, EGL14.EGL_SURFACE_TYPE, EGL14.EGL_PBUFFER_BIT,
                EGL14.EGL_RED_SIZE, 8, EGL14.EGL_GREEN_SIZE, 8, EGL14.EGL_BLUE_SIZE, 8, EGL14.EGL_ALPHA_SIZE, 8,
                EGL14.EGL_NONE}, 0, cfg, 0, 1, n, 0);
        if (n[0] < 1) throw new RuntimeException("no EGL config");
        ctx = EGL14.eglCreateContext(dpy, cfg[0], EGL14.EGL_NO_CONTEXT,
                new int[] {EGL14.EGL_CONTEXT_CLIENT_VERSION, 2, EGL14.EGL_NONE}, 0);
        pb = EGL14.eglCreatePbufferSurface(dpy, cfg[0], new int[] {EGL14.EGL_WIDTH, 1, EGL14.EGL_HEIGHT, 1, EGL14.EGL_NONE}, 0);
        if (!EGL14.eglMakeCurrent(dpy, pb, pb, ctx)) throw new RuntimeException("eglMakeCurrent failed");

        prog = GLES20.glCreateProgram();
        GLES20.glAttachShader(prog, shader(GLES20.GL_VERTEX_SHADER, VS));
        GLES20.glAttachShader(prog, shader(GLES20.GL_FRAGMENT_SHADER, FS));
        GLES20.glLinkProgram(prog);
        int[] ok = new int[1];
        GLES20.glGetProgramiv(prog, GLES20.GL_LINK_STATUS, ok, 0);
        if (ok[0] == 0) throw new RuntimeException("link: " + GLES20.glGetProgramInfoLog(prog));
        aPos = GLES20.glGetAttribLocation(prog, "aPos");
        uTex = GLES20.glGetUniformLocation(prog, "uTex");
        uStep = GLES20.glGetUniformLocation(prog, "uStep");
        uCam = GLES20.glGetUniformLocation(prog, "uCam");

        int[] t = new int[2];
        GLES20.glGenTextures(2, t, 0);
        camTex = t[0]; fboTex = t[1];
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex);
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_LINEAR);
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_LINEAR);
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_S, GLES20.GL_CLAMP_TO_EDGE);
        GLES20.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES20.GL_TEXTURE_WRAP_T, GLES20.GL_CLAMP_TO_EDGE);
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, fboTex);
        GLES20.glTexImage2D(GLES20.GL_TEXTURE_2D, 0, GLES20.GL_RGBA, gw, gh, 0, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, null);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MIN_FILTER, GLES20.GL_NEAREST);
        GLES20.glTexParameteri(GLES20.GL_TEXTURE_2D, GLES20.GL_TEXTURE_MAG_FILTER, GLES20.GL_NEAREST);
        int[] f = new int[1];
        GLES20.glGenFramebuffers(1, f, 0);
        fbo = f[0];
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo);
        GLES20.glFramebufferTexture2D(GLES20.GL_FRAMEBUFFER, GLES20.GL_COLOR_ATTACHMENT0, GLES20.GL_TEXTURE_2D, fboTex, 0);
        if (GLES20.glCheckFramebufferStatus(GLES20.GL_FRAMEBUFFER) != GLES20.GL_FRAMEBUFFER_COMPLETE)
            throw new RuntimeException("FBO incomplete");

        st = new SurfaceTexture(camTex);
        st.setDefaultBufferSize(width, height);
        st.setOnFrameAvailableListener(this, h);
        surface = new Surface(st);
        return surface;
    }

    @Override public void onFrameAvailable(SurfaceTexture s) {
        if (st == null) return;
        try { st.updateTexImage(); } catch (RuntimeException e) { return; }   // always latch, or the camera stalls
        sink.onFrame(st);
    }

    /** Renders the latched frame to the gw x gh grid; out[] gets block mean luma 0..255 (row 0 = top of the image). */
    void read(float[] out) {
        st.getTransformMatrix(texM);
        GLES20.glBindFramebuffer(GLES20.GL_FRAMEBUFFER, fbo);
        GLES20.glViewport(0, 0, gw, gh);
        GLES20.glUseProgram(prog);
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0);
        GLES20.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, camTex);
        GLES20.glUniform1i(uCam, 0);
        GLES20.glUniformMatrix4fv(uTex, 1, false, texM, 0);
        GLES20.glUniform2f(uStep, 1f / gw / 4f, 1f / gh / 4f);
        GLES20.glVertexAttribPointer(aPos, 2, GLES20.GL_FLOAT, false, 0, quad);
        GLES20.glEnableVertexAttribArray(aPos);
        GLES20.glDrawArrays(GLES20.GL_TRIANGLE_STRIP, 0, 4);
        px.position(0);
        GLES20.glReadPixels(0, 0, gw, gh, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, px);
        // GL rows are bottom-up; the texture matrix maps the camera image upright, so flip rows back
        for (int y = 0; y < gh; y++) for (int x = 0; x < gw; x++)
            out[(gh - 1 - y) * gw + x] = px.get((y * gw + x) * 4) & 0xff;
    }

    void release() {
        if (st != null) { st.setOnFrameAvailableListener(null); st.release(); st = null; }
        if (surface != null) { surface.release(); surface = null; }
        if (dpy != EGL14.EGL_NO_DISPLAY) {
            if (prog != 0) {
                GLES20.glDeleteProgram(prog);
                GLES20.glDeleteTextures(2, new int[] {camTex, fboTex}, 0);
                GLES20.glDeleteFramebuffers(1, new int[] {fbo}, 0);
                prog = 0;
            }
            EGL14.eglMakeCurrent(dpy, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_SURFACE, EGL14.EGL_NO_CONTEXT);
            if (pb != EGL14.EGL_NO_SURFACE) EGL14.eglDestroySurface(dpy, pb);
            if (ctx != EGL14.EGL_NO_CONTEXT) EGL14.eglDestroyContext(dpy, ctx);
            EGL14.eglTerminate(dpy);
        }
        dpy = EGL14.EGL_NO_DISPLAY; ctx = EGL14.EGL_NO_CONTEXT; pb = EGL14.EGL_NO_SURFACE;
    }

    private static int shader(int type, String src) {
        int s = GLES20.glCreateShader(type);
        GLES20.glShaderSource(s, src);
        GLES20.glCompileShader(s);
        int[] ok = new int[1];
        GLES20.glGetShaderiv(s, GLES20.GL_COMPILE_STATUS, ok, 0);
        if (ok[0] == 0) throw new RuntimeException("shader: " + GLES20.glGetShaderInfoLog(s));
        return s;
    }
}
