package com.gdmusic.android;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.Looper;
import android.util.Base64;
import android.util.Log;

import java.util.HashSet;
import java.util.Set;

import org.godotengine.godot.Godot;
import org.godotengine.godot.plugin.GodotPlugin;
import org.godotengine.godot.plugin.SignalInfo;
import org.godotengine.godot.plugin.UsedByGodot;

/** Bridges the Godot playback state to the Android foreground service. */
public final class GDMusicBackgroundAudioPlugin extends GodotPlugin {
    private static final int NOTIFICATION_PERMISSION_REQUEST_CODE = 7302;
    private static final int HTTP_CONNECT_TIMEOUT_MS = 8000;
    private static final int HTTP_READ_TIMEOUT_MS = 8000;
    private static final String TAG = "GDMusicBackgroundAudio";
    private static volatile GDMusicBackgroundAudioPlugin instance;

    public GDMusicBackgroundAudioPlugin(Godot godot) {
        super(godot);
        instance = this;
        Log.i(TAG, "Godot plugin initialized");
    }

    @Override
    public String getPluginName() {
        return "GDMusicBackgroundAudio";
    }

    @Override
    public Set<SignalInfo> getPluginSignals() {
        Set<SignalInfo> signals = new HashSet<>();
        signals.add(new SignalInfo("media_control", String.class));
        return signals;
    }

    @UsedByGodot
    public void start(String title, String artist) {
        Log.i(TAG, "start playback service: " + title);
        Context context = getContext();
        if (context == null) {
            Log.w(TAG, "Cannot start playback service: plugin context is null");
            return;
        }

        // Start the foreground service immediately. Requesting POST_NOTIFICATIONS
        // can show a modal permission dialog and must not delay startForeground().
        Intent intent = new Intent(context, GDMusicBackgroundService.class)
                .setAction(GDMusicBackgroundService.ACTION_START)
                .putExtra(GDMusicBackgroundService.EXTRA_TITLE, title)
                .putExtra(GDMusicBackgroundService.EXTRA_ARTIST, artist);
        startServiceCompat(context, intent);
        requestNotificationPermission();
    }

    @UsedByGodot
    public void updateMetadata(String title, String artist) {
        updatePlayback(title, artist, 0, 0, true);
    }

    /** Updates the card metadata and the current playback position. */
    @UsedByGodot
    public void updatePlayback(String title, String artist, int positionSeconds, int durationSeconds, boolean playing) {
        Context context = getContext();
        if (context == null) {
            return;
        }
        Intent intent = new Intent(context, GDMusicBackgroundService.class)
                .setAction(GDMusicBackgroundService.ACTION_UPDATE)
                .putExtra(GDMusicBackgroundService.EXTRA_TITLE, title)
                .putExtra(GDMusicBackgroundService.EXTRA_ARTIST, artist)
                .putExtra(GDMusicBackgroundService.EXTRA_POSITION_SECONDS, Math.max(0, positionSeconds))
                .putExtra(GDMusicBackgroundService.EXTRA_DURATION_SECONDS, Math.max(0, durationSeconds))
                .putExtra(GDMusicBackgroundService.EXTRA_PLAYING, playing);
        startServiceCompat(context, intent);
    }

    /** 把封面（base64 编码的 JPEG）交给前台服务，用于通知栏与锁屏。 */
    @UsedByGodot
    public void updateArtwork(String artworkBase64) {
        Context context = getContext();
        if (context == null || artworkBase64 == null) {
            return;
        }
        Intent intent = new Intent(context, GDMusicBackgroundService.class)
                .setAction(GDMusicBackgroundService.ACTION_ARTWORK)
                .putExtra(GDMusicBackgroundService.EXTRA_ARTWORK, artworkBase64);
        startServiceCompat(context, intent);
    }

    /**
     * 由系统网络栈代发一条 GET（Godot 的 HTTPRequest 在部分机型上连超时都不回调）。
     * 结果通过 {@code media_control} 信号回传，格式 {@code http_result:<请求号>:<base64>}，
     * 失败时是 {@code http_error:<请求号>:<异常类名>}。
     */
    @UsedByGodot
    public void httpGet(String url, String requestId) {
        fetchHttpAsync(url, requestId, "");
    }

    /**
     * 同 {@link #httpGet(String, String)}，但额外带上 Cookie 头。
     * 需要登录态的接口（如 nav）不带头就只能拿到匿名结果。
     */
    @UsedByGodot
    public void httpGetWithCookie(String url, String requestId, String cookie) {
        fetchHttpAsync(url, requestId, cookie);
    }

    @UsedByGodot
    public void pause() {
        sendSimpleAction(GDMusicBackgroundService.ACTION_PAUSE);
    }

    @UsedByGodot
    public void resume() {
        sendSimpleAction(GDMusicBackgroundService.ACTION_RESUME);
    }

    @UsedByGodot
    public void stop() {
        Context context = getContext();
        if (context != null) {
            context.stopService(new Intent(context, GDMusicBackgroundService.class));
        }
    }

    /** Requests the Android 13+ notification permission before the first playback. */
    @UsedByGodot
    public void requestNotificationPermission() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return;
        }
        Activity activity = getActivity();
        if (activity == null || activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                == PackageManager.PERMISSION_GRANTED) {
            return;
        }
        activity.requestPermissions(
                new String[]{android.Manifest.permission.POST_NOTIFICATIONS},
                NOTIFICATION_PERMISSION_REQUEST_CODE
        );
    }

    /** True while a Godot instance with this plugin loaded is alive in this process. */
    public static boolean isAlive() {
        return instance != null;
    }

    /** Delivers notification and headset commands to the active Godot singleton. */
    public static void dispatchMediaControl(String action) {
        GDMusicBackgroundAudioPlugin plugin = instance;
        if (plugin == null || action == null) {
            return;
        }
        try {
            plugin.emitSignal("media_control", action);
        } catch (Throwable error) {
            // 回传失败只应影响这一次请求，不能把异常抛回主线程 Looper 打死整个应用。
            Log.e(TAG, "Unable to emit media_control", error);
        }
    }

    private void sendSimpleAction(String action) {
        Context context = getContext();
        if (context != null) {
            startServiceCompat(context, new Intent(context, GDMusicBackgroundService.class).setAction(action));
        }
    }

    /**
     * 在插件进程内直接起后台线程发 GET，结果经 media_control 信号回传。
     *
     * 这里刻意不走 GDMusicBackgroundService：startForegroundService 之后必须在
     * 5 秒内 startForeground，而 onStartCommand 要等 Godot 主线程空闲才派发。
     * 启动阶段主线程正在加载场景，网络请求会在服务被拉起的瞬间就把进程拖进
     * ForegroundServiceDidNotStartInTimeException。网络与前台播放服务无关，
     * 不该共用同一条启动路径。
     */
    private static void fetchHttpAsync(final String url, final String requestId, final String cookie) {
        if (url == null || requestId == null) {
            return;
        }
        Thread worker = new Thread(new Runnable() {
            @Override
            public void run() {
                String resultAction;
                try {
                    java.net.HttpURLConnection connection =
                            (java.net.HttpURLConnection) new java.net.URL(url).openConnection();
                    connection.setRequestMethod("GET");
                    connection.setConnectTimeout(HTTP_CONNECT_TIMEOUT_MS);
                    connection.setReadTimeout(HTTP_READ_TIMEOUT_MS);
                    connection.setRequestProperty("User-Agent",
                            "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Mobile Safari/537.36");
                    connection.setRequestProperty("Referer", "https://www.bilibili.com/");
                    // 需要登录态的接口（如 nav）靠这个头识别身份，不传就永远返回未登录。
                    if (cookie != null && !cookie.isEmpty()) {
                        connection.setRequestProperty("Cookie", cookie);
                    }
                    int status = connection.getResponseCode();
                    java.io.InputStream stream = (status >= 200 && status < 300)
                            ? connection.getInputStream()
                            : connection.getErrorStream();
                    // 必须按字节读：封面是 JPEG/PNG，按行读文本会把二进制内容拆坏。
                    java.io.ByteArrayOutputStream buffer = new java.io.ByteArrayOutputStream();
                    if (stream != null) {
                        byte[] chunk = new byte[8192];
                        int read;
                        while ((read = stream.read(chunk)) != -1) {
                            buffer.write(chunk, 0, read);
                        }
                        stream.close();
                    }
                    // 响应头要在 disconnect 之前抓：扫码登录的凭据（SESSDATA 等）只出现在 Set-Cookie 里。
                    String encodedHeaders = Base64.encodeToString(
                            serializeResponseHeaders(connection).getBytes(java.nio.charset.StandardCharsets.UTF_8),
                            Base64.NO_WRAP);
                    connection.disconnect();
                    String encoded = Base64.encodeToString(buffer.toByteArray(), Base64.NO_WRAP);
                    resultAction = "http_result:" + requestId + ":" + encoded + ":" + encodedHeaders;
                } catch (Exception error) {
                    resultAction = "http_error:" + requestId + ":" + error.getClass().getSimpleName();
                }
                final String finalAction = resultAction;
                new Handler(Looper.getMainLooper()).post(new Runnable() {
                    @Override
                    public void run() {
                        dispatchMediaControl(finalAction);
                    }
                });
            }
        }, "gdmusic-http");
        worker.start();
    }

    /**
     * 把响应头拼成每行一条 `Name: value` 的文本，供 Godot 侧解析 Set-Cookie。
     * 扫码登录拿不到 body 里的凭据，只能靠这里带回去。
     */
    private static String serializeResponseHeaders(java.net.HttpURLConnection connection) {
        StringBuilder builder = new StringBuilder();
        java.util.Map<String, java.util.List<String>> fields = connection.getHeaderFields();
        if (fields == null) {
            return "";
        }
        for (java.util.Map.Entry<String, java.util.List<String>> entry : fields.entrySet()) {
            String name = entry.getKey();
            java.util.List<String> values = entry.getValue();
            // getHeaderFields 第一项的 key 是 null（对应状态行），跳过。
            if (name == null || values == null) {
                continue;
            }
            for (String value : values) {
                builder.append(name).append(": ").append(value).append('\n');
            }
        }
        return builder.toString();
    }

    private static void startServiceCompat(Context context, Intent intent) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent);
            } else {
                context.startService(intent);
            }
        } catch (IllegalStateException | SecurityException error) {
            // Android can reject a background service start after the app is restricted.
            // Keep playback alive in Godot and leave the failure visible in logcat.
            Log.e(TAG, "Unable to start background playback service: " + intent.getAction(), error);
        }
    }

    @Override
    public void onMainDestroy() {
        if (instance == this) {
            instance = null;
        }
        super.onMainDestroy();
    }
}
