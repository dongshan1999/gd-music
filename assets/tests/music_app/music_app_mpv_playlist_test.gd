extends Node
## 验证 gdmpv 的播放列表能力：load_playlist / append_to_playlist / play_playlist_index /
## clear_playlist，以及「一首播完后 mpv 自己把游标推到下一项」。
##
## 回归背景：息屏/切后台时 Android 会暂停 Godot 的 GL 线程，主循环不走、
## call_deferred 全部积压，GDScript 收不到 finished —— 表现为「一首播完静音停住，
## 亮屏回来也不切」。修复方式是把播放列表下放给 mpv 自己推进，因此 C++ 侧
## 这几条路径必须可靠，否则后台续播会直接退化成静音停住。
##
## 运行：
##   godot --headless --path . res://assets/tests/music_app/music_app_mpv_playlist_test.tscn
##
## 退出码 0 = 通过（或桌面未编译 gdmpv 而跳过）。

const FIXTURE := "res://assets/tests/music_app/fixtures/tone.m4a"
const GDMPV_CLASS := "GDMPVPlayer"
## fixture 只有 0.1 秒，推进极快；这里留足余量但失败时也不至于卡太久。
const ADVANCE_TIMEOUT_SEC := 12.0

var _failures: Array[String] = []
var _player: Variant = null


func _ready() -> void:
	_run.call_deferred()


func _check(condition: bool, message: String) -> void:
	if condition:
		print("[mpv-playlist] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[mpv-playlist] FAIL  %s" % message)


func _finish() -> void:
	if _player != null and is_instance_valid(_player):
		_player.shutdown()
	print("Mpv playlist tests: %d failures" % _failures.size())
	get_tree().quit(0 if _failures.is_empty() else 1)


func _run() -> void:
	if not ClassDB.class_exists(GDMPV_CLASS):
		print("[mpv-playlist] SKIP  GDMPVPlayer 未注册（桌面未编译 gdmpv）")
		get_tree().quit(0)
		return
	_player = ClassDB.instantiate(GDMPV_CLASS)
	if _player == null:
		printerr("[mpv-playlist] FAIL  实例化 GDMPVPlayer 失败")
		get_tree().quit(1)
		return
	add_child(_player)
	_check(_player.initialize() == OK, "mpv 初始化成功")
	if not FileAccess.file_exists(FIXTURE):
		printerr("[mpv-playlist] FAIL  fixture 不存在：%s" % FIXTURE)
		_finish()
		return
	if not _failures.is_empty():
		_finish()
		return
	var path := ProjectSettings.globalize_path(FIXTURE)

	# 1) 两首的列表：数量、激活态、起始游标
	var urls := PackedStringArray([path, path])
	_check(_player.load_playlist(urls, 0, 0) == OK, "load_playlist 接受两首")
	_check(
		int(_player.get_playlist_count()) == 2,
		"播放列表里有 2 项（实际 %d）" % int(_player.get_playlist_count())
	)
	_check(bool(_player.is_playlist_active()), "列表已激活")
	_check(
		int(_player.get_playlist_position()) == 0,
		"起始游标是 0（实际 %d）" % int(_player.get_playlist_position())
	)

	# 2) append-play：追加不打断当前项
	_player.append_to_playlist(path)
	_check(
		int(_player.get_playlist_count()) == 3,
		"append_to_playlist 追加到 3 项（实际 %d）" % int(_player.get_playlist_count())
	)
	_check(
		int(_player.get_playlist_position()) == 0,
		"追加之后游标仍是 0（实际 %d）" % int(_player.get_playlist_position())
	)

	# 3) 手动跳项
	_check(_player.play_playlist_index(2) == OK, "play_playlist_index 跳到第 3 项")
	var jumped := await _wait_for_position(2)
	_check(jumped, "跳项后游标变成 2（实际 %d）" % int(_player.get_playlist_position()))

	# 4) 播完自动推进：后台续播的核心。fixture 只有 0.1 秒，
	#    只要游标离开起点就说明 mpv 自己在推进列表。
	_check(_player.play_playlist_index(0) == OK, "回到第 1 项")
	var start_position := int(_player.get_playlist_position())
	var advanced := false
	var deadline := Time.get_ticks_msec() + int(ADVANCE_TIMEOUT_SEC * 1000.0)
	while Time.get_ticks_msec() < deadline:
		await get_tree().create_timer(0.02).timeout
		if int(_player.get_playlist_position()) != start_position:
			advanced = true
			break
	_check(advanced, "一首播完后 mpv 自动推进了游标")

	# 5) 清空
	_player.clear_playlist()
	_check(
		int(_player.get_playlist_count()) == 0,
		"clear_playlist 清空了列表（实际 %d）" % int(_player.get_playlist_count())
	)
	_check(not bool(_player.is_playlist_active()), "清空后列表不再激活")
	_finish()


## 轮询等待游标落到指定项（mpv 的 set_property 是异步的，不能立即读）。
func _wait_for_position(expected: int, timeout_sec: float = 2.0) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_sec * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if int(_player.get_playlist_position()) == expected:
			return true
		await get_tree().create_timer(0.02).timeout
	return int(_player.get_playlist_position()) == expected
