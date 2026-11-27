extends Node
## 验证播放列表（播放队列）结构变化时，界面会跟着刷新。
##
## 背景：PlaybackStarted / PlaybackFinished / PlaybackProgressChanged 三个事件
## 都要先拿到 track 才发得出来。队列被清空后没有曲目，这三条全都发不出来，
## 于是播放列表弹窗和迷你播放器会一直停在旧数据上 ——
## 表现为「清空了还显示旧的歌」「迷你播放器不清空」。
## 这个用例守住新增的 MusicAppPlaybackQueueChangedEvent 这条通道。
##
## 运行：
##   HOME=/tmp/godot-home godot --headless --path . res://assets/tests/music_app/music_app_queue_sync_test.tscn
##
## 退出码 0 = 全过。

const SHOWCASE_SCENE := "res://assets/scenes/music_app_showcase_scene.tscn"
const ScriptPaths := preload("res://assets/scripts/constants/music_app_script_paths.gd")
const QueueChangedEventScript := preload(ScriptPaths.MUSIC_APP_PLAYBACK_QUEUE_CHANGED_EVENT)

var _failures: Array[String] = []
var _queue_events: Array = []
var _showcase: Control
var _playback

func _ready() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	if condition:
		print("[queue_sync] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[queue_sync] FAIL  %s" % message)

func _on_queue_changed(event: Variant) -> void:
	_queue_events.append(event)

func _run() -> void:
	TranslationServer.set_locale("zh_CN")
	# 存档重定向到缓存目录，别碰真实存档。
	DX.save.save_path = OS.get_cache_dir().path_join("gdmusic-queue-sync-test/data.json")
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
	_check(_playback != null, "能拿到播放队列控制器")
	if _playback == null:
		_finish()
		return

	# 造两首占位曲目：只验证状态与界面，不验证真的出声。
	var state: MusicAppStateData = DX.save.data.music
	state.tracks.clear()
	for index in 2:
		var track := TrackData.new()
		track.id = "queue_sync_%d" % index
		track.title = "队列同步测试 %d" % index
		track.artist = "测试歌手"
		track.duration = 100
		state.tracks.append(track)

	var mini: Control = _showcase.get_node_or_null("%MiniPlayer")
	_check(mini != null, "主场景有迷你播放器")
	var mini_label: Label = mini.get("mini_track_label") if mini != null else null

	DX.signals.subscribe(QueueChangedEventScript, _on_queue_changed)
	await get_tree().process_frame
	_queue_events.clear()

	# 1) 装载整个列表：要广播 has_tracks=true，迷你播放器显示当前曲目。
	var queue: Array[String] = ["queue_sync_0", "queue_sync_1"]
	_check(_playback.set_playback_queue(queue, 0), "能建立测试播放队列")
	await get_tree().process_frame
	_check(_queue_events.size() == 1, "装载队列广播一次队列变化事件（实际 %d 次）" % _queue_events.size())
	_check(
		not _queue_events.is_empty() and bool(_queue_events[0].has_tracks),
		"装载队列事件的 has_tracks 为 true"
	)
	if mini_label != null:
		_check(
			mini_label.text == "队列同步测试 0",
			"迷你播放器显示当前曲目（实际：%s）" % mini_label.text
		)

	# 2) 同一列表换曲：列表内容没变，不该重复广播（否则界面被无意义刷新）。
	_queue_events.clear()
	_check(_playback.set_playback_queue(queue, 1), "同一列表切换起播位置成功")
	await get_tree().process_frame
	_check(_queue_events.is_empty(), "队列内容没变时不广播（实际 %d 次）" % _queue_events.size())

	# 3) 清空队列：必须广播 has_tracks=false，迷你播放器回到空态。
	_queue_events.clear()
	_playback.clear_playback_queue()
	await get_tree().process_frame
	_check(_queue_events.size() == 1, "清空队列广播一次队列变化事件（实际 %d 次）" % _queue_events.size())
	_check(
		not _queue_events.is_empty() and not bool(_queue_events[0].has_tracks),
		"清空队列事件的 has_tracks 为 false"
	)
	if mini_label != null:
		_check(
			mini_label.text == tr("music_app.mini_player.empty"),
			"迷你播放器清空后回到空态（实际：%s）" % mini_label.text
		)

	# 4) 播放列表弹窗：打开后点「清空」，弹窗自己必须立刻变成空态。
	_check(_playback.set_playback_queue(queue, 0), "重新装载队列成功")
	await get_tree().process_frame
	var popup = _showcase._popup_router_controller.show_popup(
		MusicAppPopupIds.PLAYBACK_QUEUE
	)
	_check(popup != null, "能打开播放列表弹窗")
	if popup != null:
		await get_tree().process_frame
		await get_tree().process_frame
		_check(popup._queue_rows.size() == 2, "弹窗列出 2 行（实际 %d）" % popup._queue_rows.size())
		_check(not popup.empty_label.visible, "有歌时弹窗不显示空态")
		popup._clear_queue()
		await get_tree().process_frame
		await get_tree().process_frame
		_check(_playback.get_playback_track_ids().is_empty(), "点清空后队列数据真的空了")
		_check(popup._queue_rows.is_empty(), "点清空后弹窗行被清掉（实际 %d 行）" % popup._queue_rows.size())
		_check(popup.empty_label.visible, "点清空后弹窗显示空态")
		popup.close_popup()
		await get_tree().process_frame

	_finish()

func _finish() -> void:
	for failure in _failures:
		printerr("[queue_sync] failure: %s" % failure)
	print("Music app queue sync tests: %s failures" % _failures.size())
	get_tree().quit(OK if _failures.is_empty() else FAILED)
