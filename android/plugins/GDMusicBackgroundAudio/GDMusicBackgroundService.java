package com.gdmusic.android;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.media.AudioAttributes;
import android.media.AudioFocusRequest;
import android.media.AudioManager;
import android.media.MediaMetadata;
import android.media.session.MediaSession;
import android.media.session.PlaybackState;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Base64;
import android.util.Log;

/** Owns Android's background playback lifetime while Godot remains the decoder. */
public final class GDMusicBackgroundService extends Service {
    private static final long SKIP_THROTTLE_MS = 400L;
    private long lastSkipToNextAt = 0L;
    private static final String TAG = "GDMusicBackgroundService";
    public static final String ACTION_START = "com.gdmusic.android.action.START";
    public static final String ACTION_UPDATE = "com.gdmusic.android.action.UPDATE";
    public static final String ACTION_PAUSE = "com.gdmusic.android.action.PAUSE";
    public static final String ACTION_RESUME = "com.gdmusic.android.action.RESUME";
    public static final String ACTION_MEDIA_PLAY = "com.gdmusic.android.action.MEDIA_PLAY";
    public static final String ACTION_MEDIA_PAUSE = "com.gdmusic.android.action.MEDIA_PAUSE";
    public static final String ACTION_MEDIA_TOGGLE = "com.gdmusic.android.action.MEDIA_TOGGLE";
    public static final String ACTION_MEDIA_NEXT = "com.gdmusic.android.action.MEDIA_NEXT";
    public static final String ACTION_MEDIA_PREVIOUS = "com.gdmusic.android.action.MEDIA_PREVIOUS";
    public static final String ACTION_MEDIA_STOP = "com.gdmusic.android.action.MEDIA_STOP";
    public static final String ACTION_ARTWORK = "com.gdmusic.android.action.ARTWORK";
    public static final String MEDIA_PLAY = "play";
    public static final String MEDIA_PAUSE = "pause";
    public static final String MEDIA_TOGGLE = "toggle";
    public static final String MEDIA_NEXT = "next";
    public static final String MEDIA_PREVIOUS = "previous";
    public static final String MEDIA_STOP = "stop";
    /** 锁屏/通知栏拖进度时回传的动作前缀，格式 `seek_to:<毫秒>`。 */
    public static final String MEDIA_SEEK_PREFIX = "seek_to:";
    public static final String EXTRA_TITLE = "title";
    public static final String EXTRA_ARTIST = "artist";
    /** 把 mpv 列表每一项的标题/艺人推给服务，后台自动切歌后通知栏才能跟着换。 */
    public static final String ACTION_PLAYLIST_ENTRIES = "com.gdmusic.android.action.PLAYLIST_ENTRIES";
    public static final String EXTRA_PLAYLIST_TITLES = "playlist_titles";
    public static final String EXTRA_PLAYLIST_ARTISTS = "playlist_artists";
    public static final String EXTRA_POSITION_SECONDS = "position_seconds";
    public static final String EXTRA_DURATION_SECONDS = "duration_seconds";
    public static final String EXTRA_PLAYING = "playing";
    public static final String EXTRA_ARTWORK = "artwork";
    /** 由 Godot 侧发起的 HTTPS GET：Godot 自带的 HTTPRequest 在部分机型上
     *  连 request_completed 超时都不触发，登录等关键请求改走系统网络栈。 */

    private static final int NOTIFICATION_ID = 7301;
    // Versioned so devices that already created the old LOW-importance
    // channel receive the visible media channel after an app update.
    private static final String CHANNEL_ID = "gdmusic_playback_v2";
    private static final String WAKE_LOCK_TAG = "gd-music:BackgroundPlayback";
    /** 播放中定期刷新 PlaybackState 的时刻，避免系统外推漂移后进度条跳动。 */
    private static final long PLAYBACK_STATE_REFRESH_MS = 1000L;
    /** 暂停期间状态不会自己变化，把轮询降到 5s，避免锁屏后每秒唤醒打 socket。 */
    private static final long PAUSED_STATE_REFRESH_MS = 5000L;

    private PowerManager.WakeLock wakeLock;
    private AudioManager audioManager;
    private AudioFocusRequest audioFocusRequest;
    private AudioManager.OnAudioFocusChangeListener audioFocusListener;
    private MediaSession mediaSession;
    private String title = "gd-music";
    private String artist = "正在播放";
    /** mpv 播放列表顺序的标题/艺人，下标与 mpv 的 playlist-pos 一一对应。 */
    private final java.util.ArrayList<String> playlistTitles = new java.util.ArrayList<>();
    private final java.util.ArrayList<String> playlistArtists = new java.util.ArrayList<>();
    private String playlistTitle = "";
    private long positionMillis;
    private long durationMillis;
    private boolean paused;
    private Bitmap artworkBitmap;
    /** 播放位置基准：以「位置 + 基准时刻」表达，供系统按 1x 速度自行外推。 */
    private long positionBaseMillis;
    private long positionBaseElapsedRealtime;
    // 进度轮询每次都要连 mpv 的 unix socket（阻塞 I/O，最长 800ms 超时）。
    // 挂在主线程会让通知栏每秒卡一下，连续按键还会叠成 ANR，所以单独起一个
    // HandlerThread：主线程只负责发通知/收系统回调。
    private HandlerThread progressThread;
    private Handler progressHandler;
    private final Runnable progressTicker = new Runnable() {
        @Override
        public void run() {
            if (mediaSession == null) {
                return;
            }
            // mpv 才是播放状态的唯一真相：后台自动切歌、锁屏暂停都由它推进，
            // 本地的 paused / positionMillis 只是上一次操作留下的缓存。
            // 不要再 dispatchMediaControl("tick")：后台时那条信号会排在
            // GLSurfaceView.queueEvent 里出不来，只会越积越多。
            refreshFromMpvStatus();
            pushPlaybackState();
            // 暂停时进度不会动，重建通知纯属浪费唤醒；播放/暂停图标由 ACTION 分支刷新。
            if (!paused) {
                updateNotification();
            }
            progressHandler.postDelayed(
                    this,
                    paused ? PAUSED_STATE_REFRESH_MS : PLAYBACK_STATE_REFRESH_MS
            );
        }
    };

    /**
     * 从 mpv 的 socket 读真实播放状态。
     *
     * 息屏后 Godot 主循环停摆，GDScript 不会再 updatePlayback，通知栏进度与
     * 暂停状态只能靠这里刷新；这也让自动切歌后的进度条能跟着往下走。
     */
    private void refreshFromMpvStatus() {
        final String status = GDMusicBackgroundAudioPlugin.queryMpvStatus();
        if (status == null) {
            return;
        }
        final double positionSeconds = extractJsonNumber(status, "position", -1.0);
        final double durationSeconds = extractJsonNumber(status, "duration", -1.0);
        final boolean mpvPaused = extractJsonBoolean(status, "paused", paused);
        if (positionSeconds >= 0.0) {
            positionMillis = Math.round(positionSeconds * 1000.0);
        }
        if (durationSeconds > 0.0) {
            durationMillis = Math.round(durationSeconds * 1000.0);
        }
        // 息屏后 mpv 自己往下切歌，GDScript 不在场，标题只能靠这张表换。
        final int mpvPlaylistPos = (int) extractJsonNumber(status, "playlist_pos", -1.0);
        if (mpvPlaylistPos >= 0 && mpvPlaylistPos < playlistTitles.size()) {
            final String nextTitle = playlistTitles.get(mpvPlaylistPos);
            if (nextTitle != null && !nextTitle.isEmpty() && !nextTitle.equals(playlistTitle)) {
                playlistTitle = nextTitle;
                title = nextTitle;
                if (mpvPlaylistPos < playlistArtists.size()) {
                    final String nextArtist = playlistArtists.get(mpvPlaylistPos);
                    if (nextArtist != null && !nextArtist.isEmpty()) {
                        artist = nextArtist;
                    }
                }
                // 通知栏的 contentView 下一行就会重建，但锁屏/车机/蓝牙读的是
                // MediaSession 的 metadata：只改字段不 setMetadata 的话，
                // 声音已经切到下一首，锁屏还停在上一首的标题上。
                updateSessionMetadata();
            }
        }
        paused = mpvPaused;
        positionBaseMillis = positionMillis;
        positionBaseElapsedRealtime = SystemClock.elapsedRealtime();
    }

    private static int extractJsonValueStart(String json, String key) {
        final int keyIndex = json.indexOf("\"" + key + "\":");
        if (keyIndex < 0) {
            return -1;
        }
        final int colon = json.indexOf(':', keyIndex);
        return colon < 0 ? -1 : colon + 1;
    }

    private static double extractJsonNumber(String json, String key, double fallback) {
        final int start = extractJsonValueStart(json, key);
        if (start < 0) {
            return fallback;
        }
        int end = start;
        while (end < json.length()) {
            final char c = json.charAt(end);
            if (!Character.isDigit(c) && c != '.' && c != '-') {
                break;
            }
            end++;
        }
        try {
            return Double.parseDouble(json.substring(start, end));
        } catch (NumberFormatException error) {
            return fallback;
        }
    }

    private static boolean extractJsonBoolean(String json, String key, boolean fallback) {
        final int start = extractJsonValueStart(json, key);
        if (start < 0) {
            return fallback;
        }
        return json.startsWith("true", start);
    }

    @Override
    public void onCreate() {
        super.onCreate();
        progressThread = new HandlerThread("gdmusic-progress");
        progressThread.start();
        progressHandler = new Handler(progressThread.getLooper());
        createNotificationChannel();
        initializeWakeLock();
        initializeAudioFocus();
        initializeMediaSession();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? ACTION_START : intent.getAction();
        Log.i(TAG, "onStartCommand action=" + action + " startId=" + startId);
        // 5 秒约束必须在这里就满足。下面的 action 分支里任何异常或提前 return
        // 都会让系统抛出 ForegroundServiceDidNotStartInTimeException 杀掉进程，
        // 而且崩溃现场看起来和触发它的播放操作毫无关系。
        publishForeground("entry");
        if (ACTION_PLAYLIST_ENTRIES.equals(action)) {
            // 只换标题表：不能走下面那套 updateMediaSession()——那会重置位置基准、
            // 重建 metadata 与通知；而这张表是 GDScript 预取时每 4 首推一次的，
            // 后台高频 startForegroundService 还可能撞上 Android 12+ 的
            // ForegroundServiceStartNotAllowedException。
            if (intent != null) {
                java.util.ArrayList<String> nextTitles = intent.getStringArrayListExtra(EXTRA_PLAYLIST_TITLES);
                java.util.ArrayList<String> nextArtists = intent.getStringArrayListExtra(EXTRA_PLAYLIST_ARTISTS);
                playlistTitles.clear();
                if (nextTitles != null) {
                    playlistTitles.addAll(nextTitles);
                }
                playlistArtists.clear();
                if (nextArtists != null) {
                    playlistArtists.addAll(nextArtists);
                }
            }
            return START_STICKY;
        }
        if (intent != null) {
            String nextTitle = intent.getStringExtra(EXTRA_TITLE);
            String nextArtist = intent.getStringExtra(EXTRA_ARTIST);
            if (nextTitle != null && !nextTitle.isEmpty()) {
                title = nextTitle;
            }
            if (nextArtist != null && !nextArtist.isEmpty()) {
                artist = nextArtist;
            }
            if (intent.hasExtra(EXTRA_POSITION_SECONDS)) {
                positionMillis = Math.max(0L, intent.getIntExtra(EXTRA_POSITION_SECONDS, 0) * 1000L);
            }
            if (intent.hasExtra(EXTRA_DURATION_SECONDS)) {
                durationMillis = Math.max(0L, intent.getIntExtra(EXTRA_DURATION_SECONDS, 0) * 1000L);
            }
            if (intent.hasExtra(EXTRA_PLAYING)) {
                paused = !intent.getBooleanExtra(EXTRA_PLAYING, !paused);
            }
            if (intent.hasExtra(EXTRA_PLAYLIST_TITLES)) {
                java.util.ArrayList<String> nextTitles = intent.getStringArrayListExtra(EXTRA_PLAYLIST_TITLES);
                java.util.ArrayList<String> nextArtists = intent.getStringArrayListExtra(EXTRA_PLAYLIST_ARTISTS);
                playlistTitles.clear();
                if (nextTitles != null) {
                    playlistTitles.addAll(nextTitles);
                }
                playlistArtists.clear();
                if (nextArtists != null) {
                    playlistArtists.addAll(nextArtists);
                }
            }
            if (action != null && action.equals(ACTION_ARTWORK)) {
                String encodedArtwork = intent.getStringExtra(EXTRA_ARTWORK);
                artworkBitmap = decodeArtwork(encodedArtwork);
            }
        }

        if (ACTION_MEDIA_PLAY.equals(action)) {
            paused = false;
            requestAudioFocus();
            acquireWakeLock();
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_PLAY);
        } else if (ACTION_MEDIA_PAUSE.equals(action)) {
            paused = true;
            releaseAudioFocus();
            releaseWakeLock();
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_PAUSE);
        } else if (ACTION_MEDIA_TOGGLE.equals(action)) {
            paused = !paused;
            if (paused) {
                releaseAudioFocus();
                releaseWakeLock();
            } else {
                requestAudioFocus();
                acquireWakeLock();
            }
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_TOGGLE);
        } else if (ACTION_MEDIA_NEXT.equals(action)) {
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_NEXT);
        } else if (ACTION_MEDIA_PREVIOUS.equals(action)) {
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_PREVIOUS);
        } else if (ACTION_MEDIA_STOP.equals(action)) {
            // 只回传信号；真正的 stopSelf 放到 startForeground 之后。
            // 服务是用 startForegroundService() 拉起的，若这条分支直接 return，
            // 5 秒内没人调 startForeground，系统会抛
            // ForegroundServiceDidNotStartInTimeException 把整个进程杀掉。
            GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_STOP);
        } else if (ACTION_PAUSE.equals(action)) {
            paused = true;
            releaseAudioFocus();
            releaseWakeLock();
        } else if (ACTION_RESUME.equals(action)) {
            paused = false;
            requestAudioFocus();
            acquireWakeLock();
        } else if (ACTION_START.equals(action) || action == null) {
            paused = false;
            requestAudioFocus();
            acquireWakeLock();
        }

        // 状态已更新，重发一次通知让卡片反映最新标题/封面/进度。
        publishForeground("tail");
        updateMediaSession();

        if (ACTION_MEDIA_STOP.equals(action)) {
            // 已经满足「startForegroundService 后必须 startForeground」的约束，
            // 现在可以安全地下前台并让服务退出。
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE);
            } else {
                stopForeground(true);
            }
            stopSelf();
            return START_NOT_STICKY;
        }

        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        if (progressHandler != null) {
            progressHandler.removeCallbacks(progressTicker);
        }
        if (progressThread != null) {
            progressThread.quitSafely();
            progressThread = null;
        }
        releaseAudioFocus();
        releaseWakeLock();
        if (mediaSession != null) {
            mediaSession.setActive(false);
            mediaSession.release();
            mediaSession = null;
        }
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return null;
    }

    private void initializeWakeLock() {
        PowerManager powerManager = (PowerManager) getSystemService(POWER_SERVICE);
        if (powerManager == null) {
            return;
        }
        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG);
        wakeLock.setReferenceCounted(false);
    }

    private void initializeAudioFocus() {
        audioManager = (AudioManager) getSystemService(AUDIO_SERVICE);
        audioFocusListener = new AudioManager.OnAudioFocusChangeListener() {
            @Override
            public void onAudioFocusChange(int focusChange) {
                if (focusChange == AudioManager.AUDIOFOCUS_LOSS
                        || focusChange == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT) {
                    if (!paused) {
                        paused = true;
                        releaseWakeLock();
                        updateNotification();
                        GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_PAUSE);
                    }
                } else if (focusChange == AudioManager.AUDIOFOCUS_GAIN && !paused) {
                    acquireWakeLock();
                    updateNotification();
                }
            }
        };
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            AudioAttributes attributes = new AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build();
            audioFocusRequest = new AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(attributes)
                    .setAcceptsDelayedFocusGain(false)
                    .setOnAudioFocusChangeListener(audioFocusListener)
                    .build();
        }
    }

    private void initializeMediaSession() {
        mediaSession = new MediaSession(this, "gd-music");
        // Declare a local music session so Android/MIUI can promote it to the
        // system media player card instead of treating it as a generic app
        // notification.
        mediaSession.setPlaybackToLocal(new AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                .build());
        mediaSession.setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS
                        | MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
        );
        mediaSession.setCallback(new MediaSession.Callback() {
            @Override
            public void onPlay() {
                dispatchMediaIntent(ACTION_MEDIA_PLAY);
            }

            @Override
            public void onPause() {
                dispatchMediaIntent(ACTION_MEDIA_PAUSE);
            }

            @Override
            public void onSkipToNext() {
                // 蓝牙 AVRCP 有时会连续下发多次「下一首」（元数据刷新后重同步），
                // 不加节流会把队列一口气跳过好几首。
                long now = SystemClock.elapsedRealtime();
                if (now - lastSkipToNextAt < SKIP_THROTTLE_MS) {
                    return;
                }
                lastSkipToNextAt = now;
                dispatchMediaIntent(ACTION_MEDIA_NEXT);
            }

            @Override
            public void onSkipToPrevious() {
                dispatchMediaIntent(ACTION_MEDIA_PREVIOUS);
            }

            @Override
            public void onSeekTo(long position) {
                GDMusicBackgroundAudioPlugin.dispatchMediaControl(MEDIA_SEEK_PREFIX + Math.max(0L, position));
            }

            @Override
            public void onStop() {
                dispatchMediaIntent(ACTION_MEDIA_STOP);
            }
        // 回调必须挂在 progressHandler 上：onSeekTo 会走 dispatchMediaControl
        // 直接做一次最长 800ms 的 socket 往返，落在主线程会触发 ANR。
        // progressHandler 与进度轮询共用同一个后台线程，正好串行化。
        }, progressHandler);
    }

    private void dispatchMediaIntent(String action) {
        onStartCommand(new Intent(this, GDMusicBackgroundService.class).setAction(action), 0, 0);
    }

    private boolean requestAudioFocus() {
        if (audioManager == null) {
            return false;
        }
        int result;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && audioFocusRequest != null) {
            result = audioManager.requestAudioFocus(audioFocusRequest);
        } else {
            result = audioManager.requestAudioFocus(
                    audioFocusListener,
                    AudioManager.STREAM_MUSIC,
                    AudioManager.AUDIOFOCUS_GAIN
            );
        }
        return result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED;
    }

    private void releaseAudioFocus() {
        if (audioManager == null) {
            return;
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && audioFocusRequest != null) {
            audioManager.abandonAudioFocusRequest(audioFocusRequest);
        } else if (audioFocusListener != null) {
            audioManager.abandonAudioFocus(audioFocusListener);
        }
    }

    private void acquireWakeLock() {
        if (wakeLock != null && !wakeLock.isHeld()) {
            wakeLock.acquire();
        }
    }

    private void releaseWakeLock() {
        if (wakeLock != null && wakeLock.isHeld()) {
            wakeLock.release();
        }
    }

    /** 发布（或刷新）前台通知。异常一律吞掉并记日志：
     *  在这里抛出去同样会漏掉 startForeground，代价是整个进程被杀。 */
    @SuppressWarnings("deprecation")
    private void publishForeground(String where) {
        try {
            Notification notification = buildNotification();
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification,
                        android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
            } else {
                startForeground(NOTIFICATION_ID, notification);
            }
        } catch (Throwable error) {
            Log.e(TAG, "startForeground failed at " + where, error);
        }
    }

    private Notification buildNotification() {
        Intent launchIntent = getPackageManager().getLaunchIntentForPackage(getPackageName());
        PendingIntent contentIntent = null;
        if (launchIntent != null) {
            int pendingIntentFlags = PendingIntent.FLAG_UPDATE_CURRENT;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                pendingIntentFlags |= PendingIntent.FLAG_IMMUTABLE;
            }
            contentIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingIntentFlags);
            if (mediaSession != null) {
                mediaSession.setSessionActivity(contentIntent);
            }
        }

        Notification.Builder builder = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
                ? new Notification.Builder(this, CHANNEL_ID)
                : new Notification.Builder(this);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        }
        builder.setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(title)
                .setContentText(artist)
                .setSubText(paused ? "已暂停" : "正在播放")
                .setShowWhen(false)
                .setOngoing(!paused)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_TRANSPORT)
                .setVisibility(Notification.VISIBILITY_PUBLIC)
                .addAction(createAction(
                        android.R.drawable.ic_media_previous,
                        "上一首",
                        ACTION_MEDIA_PREVIOUS
                ))
                .addAction(createAction(
                        paused ? android.R.drawable.ic_media_play : android.R.drawable.ic_media_pause,
                        paused ? "播放" : "暂停",
                        paused ? ACTION_MEDIA_PLAY : ACTION_MEDIA_PAUSE
                ))
                .addAction(createAction(
                        android.R.drawable.ic_media_next,
                        "下一首",
                        ACTION_MEDIA_NEXT
                ));
        if (artworkBitmap != null) {
            builder.setLargeIcon(artworkBitmap);
        }
        if (contentIntent != null) {
            builder.setContentIntent(contentIntent);
        }
        if (mediaSession != null) {
            builder.setStyle(new Notification.MediaStyle()
                    .setMediaSession(mediaSession.getSessionToken())
                    .setShowActionsInCompactView(0, 1, 2));
        }
        return builder.build();
    }

    /** 把 Godot 传来的 base64 JPEG 解成 Bitmap；任何异常都退化成「无封面」。 */
    private static Bitmap decodeArtwork(String encoded) {
        if (encoded == null || encoded.isEmpty()) {
            return null;
        }
        try {
            byte[] bytes = android.util.Base64.decode(encoded, android.util.Base64.DEFAULT);
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.length);
        } catch (IllegalArgumentException error) {
            Log.w(TAG, "Unable to decode artwork payload", error);
            return null;
        }
    }

    private Notification.Action createAction(int icon, String label, String action) {
        int pendingIntentFlags = PendingIntent.FLAG_UPDATE_CURRENT;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            pendingIntentFlags |= PendingIntent.FLAG_IMMUTABLE;
        }
        // ⚠ 必须用 getForegroundService：应用退到后台后，系统禁止后台进程
        // startService()（即使服务已在运行）。用 getService 时点击通知栏按钮
        // 会被静默丢弃，表现为「App 在后台时媒体通知栏/灵动岛点了没反应」。
        // getForegroundService 走 startForegroundService()，后台允许，且
        // onStartCommand 里本来就会补 startForeground()，满足 5 秒约束。
        Intent actionIntent = new Intent(this, GDMusicBackgroundService.class).setAction(action);
        PendingIntent pendingIntent;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            pendingIntent = PendingIntent.getForegroundService(this, action.hashCode(), actionIntent, pendingIntentFlags);
        } else {
            pendingIntent = PendingIntent.getService(this, action.hashCode(), actionIntent, pendingIntentFlags);
        }
        return new Notification.Action.Builder(icon, label, pendingIntent).build();
    }

    /**
     * 只更新 MediaSession 的元数据（标题/艺人/时长/封面）。
     *
     * 与 updateMediaSession() 的区别：不重置位置基准、不重建通知、不重排 ticker，
     * 所以可以在每秒的 ticker 里安全调用，专门给「mpv 自动切歌」这种没有
     * onStartCommand 的路径用。
     */
    private void updateSessionMetadata() {
        if (mediaSession == null) {
            return;
        }
        MediaMetadata.Builder metadata = new MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, "gd-music")
                .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMillis);
        if (artworkBitmap != null) {
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artworkBitmap);
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ART, artworkBitmap);
        }
        try {
            mediaSession.setMetadata(metadata.build());
        } catch (Throwable error) {
            Log.w(TAG, "updateSessionMetadata failed", error);
        }
    }

    private void updateMediaSession() {
        if (mediaSession == null) {
            return;
        }
        long actions = PlaybackState.ACTION_PLAY
                | PlaybackState.ACTION_PAUSE
                | PlaybackState.ACTION_PLAY_PAUSE
                | PlaybackState.ACTION_SKIP_TO_NEXT
                | PlaybackState.ACTION_SKIP_TO_PREVIOUS
                | PlaybackState.ACTION_SEEK_TO
                | PlaybackState.ACTION_STOP;
        int state = paused ? PlaybackState.STATE_PAUSED : PlaybackState.STATE_PLAYING;
        float playbackSpeed = paused ? 0.0f : 1.0f;
        MediaMetadata.Builder metadata = new MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                .putString(MediaMetadata.METADATA_KEY_ARTIST, artist)
                .putString(MediaMetadata.METADATA_KEY_ALBUM, "gd-music")
                .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMillis);
        if (artworkBitmap != null) {
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artworkBitmap);
            metadata.putBitmap(MediaMetadata.METADATA_KEY_ART, artworkBitmap);
        }
        mediaSession.setMetadata(metadata.build());
        mediaSession.setActive(true);
        positionBaseMillis = Math.max(0L, positionMillis);
        positionBaseElapsedRealtime = SystemClock.elapsedRealtime();
        pushPlaybackState();
        scheduleProgressTicker();
        updateNotification();
    }

    /**
     * 只下发 PlaybackState（不重建通知）。
     *
     * 位置以「基准位置 + 已过时间」计算，并按 1x 速度交给系统外推；
     * 小米 HyperOS 的媒体卡片/灵动岛进度条依赖这段持续更新的状态，
     * 只下发一次会在几秒后变成一条不动的进度。
     */
    private void pushPlaybackState() {
        if (mediaSession == null) {
            return;
        }
        long actions = PlaybackState.ACTION_PLAY
                | PlaybackState.ACTION_PAUSE
                | PlaybackState.ACTION_PLAY_PAUSE
                | PlaybackState.ACTION_SKIP_TO_NEXT
                | PlaybackState.ACTION_SKIP_TO_PREVIOUS
                | PlaybackState.ACTION_SEEK_TO
                | PlaybackState.ACTION_STOP;
        int state = paused ? PlaybackState.STATE_PAUSED : PlaybackState.STATE_PLAYING;
        float playbackSpeed = paused ? 0.0f : 1.0f;
        long elapsed = SystemClock.elapsedRealtime() - positionBaseElapsedRealtime;
        long current = paused ? positionBaseMillis : positionBaseMillis + Math.max(0L, elapsed);
        if (durationMillis > 0 && current > durationMillis) {
            current = durationMillis;
        }
        mediaSession.setPlaybackState(new PlaybackState.Builder()
                .setActions(actions)
                .setState(state, current, playbackSpeed, SystemClock.elapsedRealtime())
                .build());
    }

    /** 每秒刷新一次状态。
     *
     * 不能像以前那样「暂停就不排下一次」：暂停后用户可能从通知栏或耳机键
     * 恢复播放，而恢复路径（ACTION_MEDIA_PLAY）只会设置一次本地 paused，
     * ticker 一旦停死就再也不会自动跑起来。 */
    private void scheduleProgressTicker() {
        progressHandler.removeCallbacks(progressTicker);
        progressHandler.postDelayed(progressTicker, PLAYBACK_STATE_REFRESH_MS);
    }

    private void updateNotification() {
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager != null) {
            try {
                manager.notify(NOTIFICATION_ID, buildNotification());
            } catch (SecurityException error) {
                Log.e(TAG, "Notification permission denied; media card cannot be shown", error);
            }
        }
    }

    private void createNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return;
        }
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager == null) {
            return;
        }
        NotificationChannel channel = new NotificationChannel(
                CHANNEL_ID,
                "gd-music 播放",
                // IMPORTANCE_DEFAULT keeps the foreground media notification
                // visible in Xiaomi's notification shade. MediaStyle still
                // prevents repeated sound/vibration through setOnlyAlertOnce.
                NotificationManager.IMPORTANCE_DEFAULT
        );
        channel.setDescription("后台播放状态");
        channel.setShowBadge(false);
        channel.setLockscreenVisibility(Notification.VISIBILITY_PUBLIC);
        manager.createNotificationChannel(channel);
    }
}
