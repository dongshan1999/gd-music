extends Node
## 验证「播放列表下放给 mpv」之后，GDScript 侧的接线是否正确。
##
## 背景：Android 息屏后 Godot 主循环停摆（GLSurfaceView.pauseGLThread），
## 回调进不来，所以播放列表被下放给 mpv 自己推进。代价是 GDScript 一侧
## 要额外承担三件事，任何一件出错都会表现为「界面和声音对不上」：
##   1. 建映射表（mpv 列表位置 ↔ 播放队列下标）；
##   2. mpv 自己播到下一首时，把队列游标对齐过去，但**不能再切一次歌**；
##   3. 用户手动跳项时优先让 mpv 跳过去，跳不了才放弃接管。
##
## 这里用一个假后端把这些分支跑一遍；真 mpv 的列表行为由
## music_app_mpv_playlist_test 覆盖。
##
## 运行：
##   HOME=/tmp/godot-home godot --headless --path . res://assets/tests/music_app/music_app_playlist_wiring_test.tscn
##
## 退出码 0 = 全过。

const SHOWCASE_SCENE := "res://assets/scenes/music_app_showcase_scene.tscn"

## 只实现接线用到的列表接口的最小假后端。
class FakePlaylistBackend:
	extends RefCounted

	var playlist_active := true
	var position := 0
	var appended: Array[String] = []
	var cleared := false
	var jumped := -1
	var paused := false

	func load_source(_url: String, _headers: Dictionary) -> int:
		return OK

	func is_playlist_active() -> bool:
		return playlist_active

	func get_playlist_position() -> int:
		return position

	func get_playlist_count() -> int:
		return appended.size() + 1

	func play_playlist_index(index: int) -> int:
		position = index
		jumped = index
		return OK

	func append_to_playlist(url: String) -> int:
		appended.append(url)
		return OK

	func clear_playlist() -> void:
		cleared = true
		playlist_active = false
		appended.clear()

	func supports_playlist() -> bool:
		return true

	func set_playlist_mode(_mode: int) -> void:
		pass

	func is_playing() -> bool:
		return not paused

	func is_paused() -> bool:
		return paused

	func set_paused(value: bool) -> void:
		paused = value

	func pause() -> void:
		paused = true

	func play() -> void:
		paused = false

	func stop() -> void:
		paused = true

	func seek(_seconds: float) -> void:
		pass

	func has_stream() -> bool:
		return true

	func get_duration() -> float:
		return 100.0

	func get_playback_position() -> float:
		return 0.0

	func get_last_error() -> String:
		return ""

var _failures: Array[String] = []
var _showcase: Control
var _playback
var _audio

func _ready() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	if condition:
		print("[playlist_wiring] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[playlist_wiring] FAIL  %s" % message)

func _run() -> void:
	TranslationServer.set_locale("zh_CN")
	# 存档重定向到缓存目录，别碰真实存档。
	DX.save.save_path = OS.get_cache_dir().path_join("gdmusic-playlist-wiring-test/data.json")
	DX.save.reset_data()

	var packed: PackedScene = load(SHOWCASE_SCENE)
	_check(packed != null, "展示场景可加载")
	if packed == null:
		_finish()
		return
	_showcase = packed.instantiate() as Control
	add_child(_showcase)
	await get_tree().process_frame
	await get_tree().process_frame

	_playback = _showcase._playback_controller
	_audio = _showcase._playback_state_controller
	_check(_playback != null and _audio != null, "能拿到播放队列与播放状态控制器")
	if _playback == null or _audio == null:
		_finish()
		return

	# 造三首「本地曲目」：file_path 非空 → 预取不需要网络，headers 也为空。
	var state: MusicAppStateData = DX.save.data.music
	state.tracks.clear()
	var ids: Array[String] = []
	for index in 3:
		var track := TrackData.new()
		track.id = "playlist_wiring_%d" % index
		track.title = "播放列表接线 %d" % index
		track.artist = "测试歌手"
		track.duration = 100
		track.file_path = "/tmp/playlist_wiring_%d.mp3" % index
		state.tracks.append(track)
		ids.append(track.id)

	var fake := FakePlaylistBackend.new()
	_audio._audio_backend = fake
	_audio._audio_backend_probed = true

	_check(_playback.set_playback_queue(ids, 0), "建立 3 首播放队列")
	_audio.set_is_playing(true)
	await get_tree().process_frame

	# 1) 预取：当前曲目之后的本地曲目要追加进 mpv 列表，并建好映射表。
	_audio._start_streaming_playlist_prefetch(fake, _audio._audio_sync_request_id)
	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
	_check(fake.appended.size() == 2, "预取追加了后面两首（实际 %d）" % fake.appended.size())
	_check(_audio._streaming_playlist_queue_indices == [0, 1, 2], "映射表覆盖三首")
	_check(_audio._is_streaming_playlist_active(fake), "列表接管生效")

	# 2) mpv 自己播到第 3 首：播完回调只对齐游标，绝不能再推进一次。
	fake.position = 2
	var before_index: int = _playback.get_playback_queue_index()
	_audio.on_audio_finished(null)
	await get_tree().process_frame
	_check(_playback.get_playback_queue_index() == 2, "队列游标对齐到 mpv 的第 3 项（实际 %d）" % _playback.get_playback_queue_index())
	_check(before_index == 0, "对齐前游标还在第 1 项（实际 %d）" % before_index)
	_check(_playback.get_selected_track_id() == ids[2], "选中曲目对齐到第 3 首")
	_check(_playback.get_playback_queue_index() != 0, "没有因为双重切歌被绕回队首")

	# 3) 用户手动跳项：让 mpv 自己跳，而不是重新 load_source。
	fake.jumped = -1
	_playback.set_playback_queue_index(0)
	fake.position = 2
	var jump_result: int = _audio._apply_streaming_playlist_jump(fake)
	_check(jump_result == _audio.PLAYLIST_JUMP_APPLIED, "跳项时让 mpv 跟着切（实际 %d）" % jump_result)
	_check(fake.jumped == 0, "mpv 被要求跳到第 1 项（实际 %d）" % fake.jumped)

	# 4) 目标不在 mpv 列表里：放弃接管，交给常规加载。
	var subset: Array[int] = [1, 2]
	_audio._streaming_playlist_queue_indices = subset
	_playback.set_playback_queue_index(0)
	var release_result: int = _audio._apply_streaming_playlist_jump(fake)
	_check(release_result == _audio.PLAYLIST_JUMP_RELEASED, "目标不在列表里时释放接管（实际 %d）" % release_result)

	# 5) 释放接管要清空 mpv 列表，否则下次 load_source 会被它挤位。
	_audio._release_streaming_playlist(fake)
	_check(fake.cleared, "释放接管时清空了 mpv 列表")
	_check(_audio._streaming_playlist_queue_indices.is_empty(), "映射表被清空")
	_check(not _audio._is_streaming_playlist_active(fake), "释放后不再判定为接管中")

	_finish()

func _finish() -> void:
	if _failures.is_empty():
		print("Music app playlist wiring tests: 0 failures")
	else:
		printerr("Music app playlist wiring tests: %d failures" % _failures.size())
	get_tree().quit(0 if _failures.is_empty() else 1)
