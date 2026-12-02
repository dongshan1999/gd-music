## 用 libmpv（`addons/gdmpv` 的 `GDMPVPlayer`）作为播放后端。
##
## 与 `NodeAudioBackend` 的区别：
##   - 不走 Godot 的 AudioServer，因此**不受引擎「失焦暂停音频」影响**
##   - 直接吃 URL，不需要先解码成 AudioStream（省掉整首下载）
##   - 状态由 native 侧缓存，`get_playback_position()` 是 O(1) 读
##
## 未编译 gdmpv 扩展时，`is_available()` 返回 false，工厂会回退到
## `NodeAudioBackend`，不会影响现有播放。
class_name LibMpvAudioBackend
extends AudioBackend

## 与 `addons/gdmpv/src/register_types.cpp` 注册的类名保持一致
const GDMPV_CLASS := "GDMPVPlayer"

var _player: Variant = null
var _available := false
var _init_error := ""
var _last_loaded_url := ""


func _init(host: Node = null) -> void:
	if not ClassDB.class_exists(GDMPV_CLASS):
		_init_error = "GDMPVPlayer 未注册：addons/gdmpv 扩展未编译或未加载"
		return
	if host == null:
		_init_error = "缺少 host 节点，无法挂载 GDMPVPlayer"
		return

	_player = ClassDB.instantiate(GDMPV_CLASS)
	if _player == null:
		_init_error = "GDMPVPlayer 实例化失败"
		return

	host.add_child(_player)
	_player.finished.connect(_on_player_finished)
	_player.state_changed.connect(_on_player_state_changed)
	_player.error_occurred.connect(_on_player_error)
	# 旧版扩展没有这个信号，接不上就退化成「不广播游标」，不影响播放。
	if _player.has_signal("playlist_position_changed"):
		_player.playlist_position_changed.connect(_on_player_playlist_position_changed)

	# IPC socket 必须在 initialize() 之前设置（mpv 的启动期选项）。
	# Android 息屏后引擎主循环停摆，Java 前台服务就靠这条 socket 直接控制 mpv：
	# 暂停/继续/上一首/下一首都不再依赖 Godot 的消息队列。
	if _player.has_method("set_ipc_server_path"):
		_player.set_ipc_server_path(_resolve_ipc_socket_path())

	if _player.initialize() != OK:
		_init_error = "gdmpv 初始化失败：%s" % _player.get_last_error()
		_player.queue_free()
		_player = null
		return

	_apply_system_ca_bundle()
	_available = true


# ── 工厂探测 ──────────────────────────────────────────────

## Android 上 ffmpeg 的 mbedTLS 后端不会自动加载系统信任库：
## libavformat/tls_mbedtls.c 里只有 `if (ca_file)` 分支去解析证书，写死的
## 默认路径又都只适用于桌面发行版。于是 Android 上所有 HTTPS 播放都会报
## "TLS certificate verification failed"，随后的失败清理还会触发 fdsan abort
## 直接把应用带走。系统证书按文件放在下面两个目录，这里拼成单个 PEM bundle 交给 mpv。
const SYSTEM_CA_DIRS := [
	"/apex/com.android.conscrypt/cacerts",
	"/system/etc/security/cacerts",
]
const CA_BUNDLE_PATH := "user://tls/ca-bundle.pem"


## mpv 的 IPC socket 固定放在 cache 目录下：
##   - unix domain socket 的路径长度有硬上限（sockaddr_un.sun_path 约 104~108 字节），
##     cache 目录比 user 目录短，更不容易超限；
##   - Java 前台服务（GDMusicBackgroundService）也从 cacheDir 拼同名文件，
##     两边不额外传参就能对上。
const MPV_IPC_SOCKET_NAME := "mpv-ipc.sock"

## 返回 mpv IPC 的 socket 路径；路径过长或拿不到目录时返回空串（等于不启用）。
func _resolve_ipc_socket_path() -> String:
	var base := OS.get_cache_dir()
	if base.is_empty():
		base = OS.get_user_data_dir()
	if base.is_empty():
		return ""
	var path := base.path_join(MPV_IPC_SOCKET_NAME)
	if path.to_utf8_buffer().size() >= 100:
		push_warning("[MusicAppAudio] mpv IPC socket 路径过长，已跳过：%s" % path)
		return ""
	return path

func _apply_system_ca_bundle() -> void:
	if OS.get_name() != "Android":
		return
	var bundle_path := _build_ca_bundle()
	if bundle_path.is_empty():
		push_warning("gdmpv：未找到系统 CA 证书，HTTPS 播放会失败")
		return
	_player.set_tls_ca_file(bundle_path)


## 把系统证书目录里的 PEM 拼成一个 bundle。目录本身不支持以目录形式传给
## mbedTLS，只能给单个文件。设备升级系统证书后 bundle 内容会变，故每次启动重建。
func _build_ca_bundle() -> String:
	var joined := PackedByteArray()
	for dir_path in SYSTEM_CA_DIRS:
		var dir := DirAccess.open(dir_path)
		if dir == null:
			continue
		for file_name in dir.get_files():
			var bytes := FileAccess.get_file_as_bytes(dir_path.path_join(file_name))
			if bytes.is_empty():
				continue
			joined.append_array(bytes)
			joined.append(10)
	if joined.is_empty():
		return ""
	var target := ProjectSettings.globalize_path(CA_BUNDLE_PATH)
	var err := DirAccess.make_dir_recursive_absolute(target.get_base_dir())
	if err != OK and err != ERR_ALREADY_EXISTS:
		return ""
	var file := FileAccess.open(target, FileAccess.WRITE)
	if file == null:
		return ""
	file.store_buffer(joined)
	file.close()
	return target


func is_available() -> bool:
	return _available


func get_init_error() -> String:
	return _init_error


# ── mpv 专用入口（Phase 2 起由 controller 直接调用） ──────

## 直接把地址交给 mpv 流式播放，跳过 Godot 的解码链路。
func load_source(url: String, headers: Dictionary = {}) -> Error:
	if not _available:
		return ERR_UNAVAILABLE
	_last_loaded_url = url
	return _player.load_file(url, headers)


func get_last_loaded_url() -> String:
	return _last_loaded_url


# ── 播放列表下放（后台自动续播的关键） ────────────────────
#
# 为什么必须交给 mpv：Android 上 Activity 进后台后 GL 线程被 pauseGLThread()
# 停掉，引擎主循环不再跑，mpv 的 finished 信号走 call_deferred 排在消息队列里
# 永远不会执行，于是「息屏播完不切歌」。把列表塞进 mpv 后，一首播完 mpv 自己
# 加载下一首，完全不需要引擎参与，也就没有「主循环停摆」这回事。

func supports_playlist() -> bool:
	return _available and _player != null and _player.has_method("append_to_playlist")


func append_to_playlist(url: String) -> int:
	if url.is_empty() or not supports_playlist():
		return ERR_UNAVAILABLE
	return int(_player.append_to_playlist(url))


func clear_playlist() -> void:
	if supports_playlist():
		_player.clear_playlist()


func set_playlist_mode(mode: int) -> void:
	if supports_playlist():
		_player.set_playlist_mode(mode)


func play_playlist_index(index: int) -> int:
	if index < 0 or not supports_playlist():
		return ERR_UNAVAILABLE
	if not _player.has_method("play_playlist_index"):
		return ERR_UNAVAILABLE
	return int(_player.play_playlist_index(index))


func get_playlist_position() -> int:
	if not supports_playlist():
		return -1
	return int(_player.get_playlist_position())


func get_playlist_count() -> int:
	if not supports_playlist():
		return 0
	return int(_player.get_playlist_count())


func is_playlist_active() -> bool:
	if not supports_playlist():
		return false
	return bool(_player.is_playlist_active())


# ── 信号转发 ──────────────────────────────────────────────

func _on_player_finished() -> void:
	finished.emit()


func _on_player_state_changed(playing: bool) -> void:
	state_changed.emit(playing)


func _on_player_error(message: String) -> void:
	error_occurred.emit(message)


func _on_player_playlist_position_changed(position: int) -> void:
	playlist_position_changed.emit(position)


# ── AudioBackend 接口 ────────────────────────────────────

func _get_stream() -> Variant:
	# mpv 后端不使用 AudioStream；保留 null 让 `has_stream()` 为 false，
	# 避免 controller 误判「已有流可播」。
	return null


func _set_stream(value: Variant) -> void:
	# Phase 2 分工：controller 在 mpv 模式下不再解码出 AudioStream，
	# 而是直接把 URL 交给 `load_source()`。这里只做告警，不发生效。
	if value != null:
		push_warning("LibMpvAudioBackend 忽略 AudioStream 赋值，请改用 load_source(url)")


func has_stream() -> bool:
	# 对 controller 而言，「有流」等价于「已经 load 过一首歌」。
	return not _last_loaded_url.is_empty()


func is_playing() -> bool:
	return _available and _player.is_playing()


func is_paused() -> bool:
	return not _available or _player.is_paused()


func set_paused(value: bool) -> void:
	if not _available:
		return
	if value:
		_player.pause()
	else:
		_player.play()


func play(from_position: float = 0.0) -> void:
	if not _available:
		return
	if from_position > 0.0:
		_player.seek(from_position)
	_player.play()


func seek(seconds: float) -> void:
	if _available:
		_player.seek(seconds)


func stop() -> void:
	if _available:
		_player.stop()


func get_playback_position() -> float:
	return _player.get_position() if _available else 0.0


func get_duration() -> float:
	return _player.get_duration() if _available else -1.0


func set_volume_db(db: float) -> void:
	if _available:
		_player.set_volume(db_to_linear(db))


func shutdown() -> void:
	if _player != null:
		_player.shutdown()
		_player.queue_free()
		_player = null
	_available = false
