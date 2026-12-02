## 统一播放后端接口。
##
## 设计意图：让 `MusicAppPlaybackStateController` 只认一套调用方式，
## 底层可以是 Godot 原生 `AudioStreamPlayer` / `VideoStreamPlayer`，
## 也可以是 libmpv（`GDMPVPlayer`），未来还能接 ExoPlayer / AVPlayer。
##
## 关键约束：为了让 `LibMpvAudioBackend` 能**无缝替换**现有播放器节点，
## 本接口刻意对齐 Godot 播放器的「鸭子接口」：
##   stream / stream_paused / is_playing() / play() / seek() / get_playback_position()
## 这样 controller 里 20 多处 `audio_player.xxx()` 的调用一行都不用改。
class_name AudioBackend
extends RefCounted

## 当前曲目播放结束（正常播完，不含切换曲目）。
signal finished
## 播放/暂停状态变化。
signal state_changed(playing: bool)
## 后端内部错误（初始化失败、解码失败等）。
signal error_occurred(message: String)
## 播放列表游标变化。只有把列表下放给后端的实现才会发。
signal playlist_position_changed(position: int)

## 与 `AudioStreamPlayer.stream` 对齐。
## libmpv 后端不真正使用该字段（它接的是 URL），保留只为兼容现有调用点。
var stream: Variant:
	get:
		return _get_stream()
	set(value):
		_set_stream(value)

## 与 `AudioStreamPlayer.stream_paused` 对齐。
var stream_paused: bool:
	get:
		return is_paused()
	set(value):
		set_paused(value)

# ── 子类必须实现 ──────────────────────────────────────────

func _get_stream() -> Variant:
	return null

func _set_stream(_value: Variant) -> void:
	pass

func is_playing() -> bool:
	return false

func is_paused() -> bool:
	return true

func set_paused(_value: bool) -> void:
	pass

func play(_from_position: float = 0.0) -> void:
	pass

func seek(_seconds: float) -> void:
	pass

func stop() -> void:
	pass

func get_playback_position() -> float:
	return 0.0

func get_duration() -> float:
	return -1.0

func set_volume_db(_db: float) -> void:
	pass

func shutdown() -> void:
	pass

# ── 通用实现 ──────────────────────────────────────────────

func has_stream() -> bool:
	return _get_stream() != null

## 后端是否可用。libmpv 未编译/未加载时返回 false，工厂据此回退。
func is_available() -> bool:
	return true

# ── 可选能力：播放列表下放 ────────────────────────────────
#
# 不支持的后端保持默认实现（返回 false / 空操作），controller 会自动回退到
# 「播完由 GDScript 切下一首」的老路径。libmpv 后端支持，于是后台（息屏/
# 切后台、引擎主循环停摆）时由 mpv 自己把列表推进下去。

## 是否支持把整条播放列表交给后端自己推进。
func supports_playlist() -> bool:
	return false

## 往当前播放列表末尾追加一首（不打断正在播的歌）。
## 返回 OK 表示确实加进了后端列表；不支持列表的后端返回 ERR_UNAVAILABLE。
func append_to_playlist(_url: String) -> int:
	return ERR_UNAVAILABLE

func clear_playlist() -> void:
	pass

## mode 取值与 MusicAppStateData.PlaybackMode 一致：0=列表循环 1=单曲循环 2=随机。
func set_playlist_mode(_mode: int) -> void:
	pass

## 跳到后端列表里的指定位置（0 基）。返回 OK 表示已下发。
func play_playlist_index(_index: int) -> int:
	return ERR_UNAVAILABLE

## 后端列表里的当前游标，-1 表示没有列表。
func get_playlist_position() -> int:
	return -1

func get_playlist_count() -> int:
	return 0

## 当前播放是否已经由后端列表接管（playlist 里不止一首且正在用列表推进）。
func is_playlist_active() -> bool:
	return false
