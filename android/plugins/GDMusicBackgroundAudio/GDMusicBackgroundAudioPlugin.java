package com.gdmusic.android;

import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.content.pm.PackageManager;
import android.os.Handler;
import android.os.Looper;
import android.net.LocalSocket;
import android.net.LocalSocketAddress;
import android.util.Base64;
import android.util.Log;

import java.io.BufferedReader;
import java.io.File;
import java.io.IOException;
import java.io.InputStreamReader;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Arrays;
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
    /** 与 assets/scripts/ui/music_app/audio/libmpv_audio_backend.gd 的
     *  MPV_IPC_SOCKET_NAME 必须一致：两边都从 cacheDir 拼这个文件名。 */
    private static final String MPV_IPC_SOCKET_NAME = "mpv-ipc.sock";
    private static final int MPV_IPC_TIMEOUT_MS = 800;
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
        fetchHttpAsync(url, requestId, "", "");
    }

    /**
     * 同 {@link #httpGet(String, String)}，但额外带上 Cookie 头。
     * 需要登录态的接口（如 nav）不带头就只能拿到匿名结果。
     */
    @UsedByGodot
    public void httpGetWithCookie(String url, String requestId, String cookie) {
        fetchHttpAsync(url, requestId, cookie, "");
    }

    /**
     * 同 {@link #httpGet}，但把 headersJson（JSON 对象字符串）里的字段一并下发。
     * B 站搜索等接口对 Referer/User-Agent 敏感，只带 Cookie 不够。
     */
    @UsedByGodot
    public void httpGetWithHeaders(String url, String requestId, String headersJson) {
        fetchHttpAsync(url, requestId, "", headersJson);
    }

    /**
     * 把 mpv 列表每一项的标题/艺人交给前台服务。
     * 息屏后 GDScript 不跑，通知栏只能靠服务按 status 里的 playlist_pos 自己换标题。
     */
    @UsedByGodot
    public void setPlaylistEntries(String[] titles, String[] artists) {
        Context context = getContext();
        if (context == null || titles == null) {
            return;
        }
        Intent intent = new Intent(context, GDMusicBackgroundService.class)
                .setAction(GDMusicBackgroundService.ACTION_PLAYLIST_ENTRIES)
                .putStringArrayListExtra(GDMusicBackgroundService.EXTRA_PLAYLIST_TITLES, new ArrayList<>(Arrays.asList(titles)))
                .putStringArrayListExtra(GDMusicBackgroundService.EXTRA_PLAYLIST_ARTISTS,
                        new ArrayList<>(Arrays.asList(artists == null ? new String[0] : artists)));
        startServiceCompat(context, intent);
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

    /**
     * Delivers notification and headset commands to the active player.
     *
     * 优先走 mpv 自建的 unix socket：息屏/切后台后 Godot 的 GLSurfaceView 会
     * pauseGLThread()，主循环停摆，GodotPlugin.emitSignal（内部是
     * GLSurfaceView.queueEvent）排进去也不会执行 —— 这正是「锁屏点暂停没反应、
     * 切歌不生效」的根因。socket 由 gdmpv 的 native 线程直接跑，不受主循环影响，
     * 而且 mpv 的列表由它自己推进，暂停/切歌都能立刻生效。
     *
     * socket 不在（未编译新库、非 libmpv 后端、桌面平台的 Java 层不存在）时，
     * 退回原来的信号通道。
     */
    public static void dispatchMediaControl(String action) {
        if (action == null) {
            return;
        }
        String mpvCommand = toMpvCommand(action);
        if (mpvCommand != null) {
            final String reply = exchangeMpvCommand(mpvCommand);
            // 只有拿到正常回执才算成功：exchangeMpvCommand 在超时/异常时返回 null，
            // 而 mpv 拒绝执行时回的是 "err:..." 一行。两种都必须退回信号通道，
            // 否则 GDScript 收到 applied 就不会补执行，用户按了键像没反应。
            if (reply != null && !reply.startsWith("err:")) {
                // 命令已经直接落到 mpv 上，但 Godot 侧完全不知道状态变了。
                // 用 applied: 前缀回传一条只读通知，让 GDScript 同步界面而不重复执行。
                // 后台时这个 emitSignal 会淤积在 GLSurfaceView.queueEvent 里，
                // 回前台后统一补发，正好用来恢复界面。
                final GDMusicBackgroundAudioPlugin active = instance;
                if (active != null) {
                    active.emitSignal("media_control", "applied:" + action);
                }
                return;
            }
        }
        GDMusicBackgroundAudioPlugin plugin = instance;
        if (plugin == null) {
            return;
        }
        try {
            plugin.emitSignal("media_control", action);
        } catch (Throwable error) {
            // 回传失败只应影响这一次请求，不能把异常抛回主线程 Looper 打死整个应用。
            Log.e(TAG, "Unable to emit media_control", error);
        }
    }

    /** 把后台服务的动作翻译成 mpv socket 的命令；没有对应命令时返回 null。 */
    private static String toMpvCommand(String action) {
        if (GDMusicBackgroundService.MEDIA_PLAY.equals(action)) {
            return "play";
        }
        if (GDMusicBackgroundService.MEDIA_PAUSE.equals(action)) {
            return "pause";
        }
        if (GDMusicBackgroundService.MEDIA_TOGGLE.equals(action)) {
            return "toggle";
        }
        if (GDMusicBackgroundService.MEDIA_NEXT.equals(action)) {
            return "next";
        }
        if (GDMusicBackgroundService.MEDIA_PREVIOUS.equals(action)) {
            return "prev";
        }
        if (GDMusicBackgroundService.MEDIA_STOP.equals(action)) {
            return "stop";
        }
        if (action.startsWith(GDMusicBackgroundService.MEDIA_SEEK_PREFIX)) {
            try {
                final long millis = Long.parseLong(
                        action.substring(GDMusicBackgroundService.MEDIA_SEEK_PREFIX.length()));
                return "seek:" + (millis / 1000.0);
            } catch (NumberFormatException error) {
                return null;
            }
        }
        // "tick" 等巡检类动作只对 GDScript 有意义，不要在 socket 上发。
        return null;
    }

    /** 查 mpv 状态（JSON 行）；socket 不可用时返回 null。 */
    public static String queryMpvStatus() {
        return exchangeMpvCommand("status");
    }

    /**
     * 连 mpv 的 unix socket 发一条命令，返回它的一行回复；失败返回 null。
     *
     * 每次新建连接：后台命令频率很低（用户按键 + 每秒一次状态轮询），
     * 常连接要处理断线重连与线程安全，不划算。
     */
    private static String exchangeMpvCommand(String command) {
        GDMusicBackgroundAudioPlugin plugin = instance;
        Context context = plugin != null ? plugin.getContext() : null;
        if (context == null) {
            return null;
        }
        final File socketFile = new File(context.getCacheDir(), MPV_IPC_SOCKET_NAME);
        if (!socketFile.exists()) {
            return null;
        }
        LocalSocket socket = new LocalSocket();
        try {
            socket.connect(new LocalSocketAddress(socketFile.getAbsolutePath(),
                    LocalSocketAddress.Namespace.FILESYSTEM));
            socket.setSoTimeout(MPV_IPC_TIMEOUT_MS);
            final OutputStream out = socket.getOutputStream();
            out.write((command + "\n").getBytes(StandardCharsets.UTF_8));
            out.flush();
            final BufferedReader reader = new BufferedReader(
                    new InputStreamReader(socket.getInputStream(), StandardCharsets.UTF_8));
            return reader.readLine();
        } catch (Throwable error) {
            Log.w(TAG, "mpv socket command failed: " + command, error);
            return null;
        } finally {
            try {
                socket.close();
            } catch (IOException ignored) {
                // 关闭失败不影响命令结果。
            }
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
    private static void fetchHttpAsync(final String url, final String requestId, final String cookie,
                                       final String headersJson) {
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
                    // 调用方显式给的头部覆盖上面的默认值（B 站搜索对 Referer 很敏感）。
                    if (headersJson != null && !headersJson.isEmpty()) {
                        try {
                            org.json.JSONObject extra = new org.json.JSONObject(headersJson);
                            java.util.Iterator<String> keys = extra.keys();
                            while (keys.hasNext()) {
                                String name = keys.next();
                                connection.setRequestProperty(name, extra.optString(name, ""));
                            }
                        } catch (Exception ignored) {
                            // 头部 JSON 有问题时退回默认 UA/Referer，不中断请求。
                        }
                    }
                    int status = connection.getResponseCode();
                    java.io.InputStream stream = (status >= 200 && status < 300)
                            ? connection.getInputStream()
                            : connection.getErrorStream();
                    // 显式设置 Accept-Encoding: gzip 之后 HttpURLConnection 不再自动解压，
                    // 压缩字节回传上去会被当成"不是合法 JSON"。这里按响应头自己解。
                    String contentEncoding = connection.getContentEncoding();
                    if (stream != null && contentEncoding != null
                            && contentEncoding.toLowerCase().contains("gzip")) {
                        stream = new java.util.zip.GZIPInputStream(stream);
                    }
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
                    // 协议：http_result:<requestId>:<status>:<b64_body>:<b64_headers>。
                    // status 必须回传：4xx/5xx 的 body 也可能是合法 JSON，只靠 body
                    // 判断成功会让风控页被当成正常数据解析。
                    resultAction = "http_result:" + requestId + ":" + status + ":"
                            + encoded + ":" + encodedHeaders;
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
