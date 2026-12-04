extends Node
## 大歌单入队性能基线：一次性把上千首歌加入播放列表时不能卡住界面。
##
## 覆盖两条路径：
##   1) 数据层 append_tracks_to_queue() —— 一键「加入播放列表」走的就是它；
##   2) 播放列表弹窗 refresh() —— 打开/刷新弹窗时的行渲染开销。
##
## 运行：
##   HOME=/tmp/godot-home godot --headless --path . res://assets/tests/music_app/music_app_queue_perf_test.tscn
##
## 退出码 0 = 全过。

const SHOWCASE_SCENE := "res://assets/scenes/music_app_showcase_scene.tscn"

## 曲目数量取一个「用户真会遇到」的量级：本地历史记录上限 500，
## 这里放大 4 倍，保证即使歌单再大也有余量。
const TRACK_COUNT := 2000

## 单次 append_tracks_to_queue 的预算（毫秒）。
## 2000 首纯内存操作应该远低于这个数字；超标说明又退化成逐条查库/重复复制。
const APPEND_BUDGET_MSEC := 250

## 弹窗单次 refresh 的预算（毫秒）。虚拟滚动下只会配置视口内的行。
const REFRESH_BUDGET_MSEC := 120

var _failures: Array[String] = []
var _showcase: Control
var _playback
var _track_ids: Array[String] = []

func _ready() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	if condition:
		print("[queue_perf] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[queue_perf] FAIL  %s" % message)

func _now_msec() -> float:
	return float(Time.get_ticks_usec()) / 1000.0

func _run() -> void:
	TranslationServer.set_locale("zh_CN")
	DX.save.save_path = OS.get_cache_dir().path_join("gdmusic-queue-perf-test/data.json")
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

	_seed_tracks()
	_check(_track_ids.size() == TRACK_COUNT, "造出 %d 首测试曲目" % TRACK_COUNT)

	# 1) 数据层：一键加入整份歌单。
	var append_start := _now_msec()
	var appended: int = _playback.append_tracks_to_queue(_track_ids)
	var append_msec := _now_msec() - append_start
	print("[queue_perf] append %d 首耗时 %.2f ms（预算 %.0f ms）" % [
		TRACK_COUNT, append_msec, APPEND_BUDGET_MSEC
	])
	_check(appended == TRACK_COUNT, "全部 %d 首入队（实际 %d）" % [TRACK_COUNT, appended])
	_check(
		append_msec < APPEND_BUDGET_MSEC,
		"数据层入队耗时 %.2f ms 在预算 %.0f ms 内" % [append_msec, APPEND_BUDGET_MSEC]
	)

	# 重复入队：全是重复项，应直接短路，不该再走一遍复制。
	var again_start := _now_msec()
	var appended_again: int = _playback.append_tracks_to_queue(_track_ids)
	var again_msec := _now_msec() - again_start
	print("[queue_perf] 重复入队耗时 %.2f ms" % again_msec)
	_check(appended_again == 0, "重复入队不新增（实际 %d）" % appended_again)
	_check(
		again_msec < APPEND_BUDGET_MSEC,
		"重复入队耗时 %.2f ms 在预算 %.0f ms 内" % [again_msec, APPEND_BUDGET_MSEC]
	)

	# 2) UI 层：打开播放列表弹窗。
	var open_start := _now_msec()
	var popup = _showcase._popup_router_controller.show_popup(MusicAppPopupIds.PLAYBACK_QUEUE)
	var open_msec := _now_msec() - open_start
	_check(popup != null, "能打开播放列表弹窗")
	if popup == null:
		_finish()
		return

	# 逐行取数是虚拟滚动实际走的路：正常位置要拿到正确曲目，越界要返回空。
	var queue_controller = popup._queue_controller
	var first_row: Dictionary = queue_controller.get_queue_row(0)
	_check(
		str(first_row.get("title", "")) == "性能测试曲目 0",
		"首行数据对应第 0 首（实际：%s）" % str(first_row.get("title", ""))
	)
	var last_row: Dictionary = queue_controller.get_queue_row(TRACK_COUNT - 1)
	_check(
		str(last_row.get("title", "")) == "性能测试曲目 %d" % (TRACK_COUNT - 1),
		"末行数据对应第 %d 首（实际：%s）" % [TRACK_COUNT - 1, str(last_row.get("title", ""))]
	)
	var before_first: Dictionary = queue_controller.get_queue_row(-1)
	_check(before_first.is_empty(), "负索引不返回行数据")
	var past_last: Dictionary = queue_controller.get_queue_row(TRACK_COUNT)
	_check(past_last.is_empty(), "超出末尾不返回行数据")

	# 等弹窗把行渲染到稳定：分帧实现要几百帧，虚拟滚动实现一帧就够。
	# 这里以「行数不再增长」为稳定判据，同时记录帧数与 CPU 耗时。
	var settle_start := _now_msec()
	var frames_waited := 0
	var last_row_count: int = -1
	var row_count: int = popup._queue_rows.size()
	while frames_waited < 1200:
		if row_count == last_row_count:
			last_row_count = row_count
			break
		last_row_count = row_count
		await get_tree().process_frame
		frames_waited += 1
		row_count = int(popup._queue_rows.size())
		if frames_waited % 50 == 0:
			print("[queue_perf] ...稳定中 第 %d 帧，行数 %d，已耗 %.0f ms" % [
				frames_waited, row_count, _now_msec() - settle_start
			])
	var settle_msec := _now_msec() - settle_start
	print("[queue_perf] 打开弹窗同步部分 %.2f ms；渲染稳定用了 %d 帧 / %.2f ms；行节点数 %d" % [
		open_msec, frames_waited, settle_msec, popup._queue_rows.size()
	])
	# 一帧内到位才叫不卡；分帧实现会远超这个数字。
	_check(
		frames_waited <= 3,
		"弹窗行渲染在 3 帧内稳定（实际 %d 帧）" % frames_waited
	)
	_check(
		popup._queue_rows.size() <= 80,
		"弹窗只实例化视口内的行（实际 %d 个节点）" % popup._queue_rows.size()
	)

	# 3) 弹窗再次 refresh：不应随队列长度线性变慢。
	var refresh_start := _now_msec()
	popup.refresh()
	var refresh_msec := _now_msec() - refresh_start
	print("[queue_perf] 弹窗 refresh %.2f ms（预算 %.0f ms）" % [refresh_msec, REFRESH_BUDGET_MSEC])
	_check(
		refresh_msec < REFRESH_BUDGET_MSEC,
		"弹窗 refresh 耗时 %.2f ms 在预算 %.0f ms 内" % [refresh_msec, REFRESH_BUDGET_MSEC]
	)
	_check(not popup.empty_label.visible, "有歌时弹窗不显示空态")

	# 4) 队列数据必须和入队顺序一致（虚拟滚动不能把顺序搞乱）。
	var queue_ids: Array[String] = _playback.get_playback_track_ids()
	_check(queue_ids.size() == TRACK_COUNT, "队列长度 %d（实际 %d）" % [TRACK_COUNT, queue_ids.size()])
	_check(
		queue_ids.size() == TRACK_COUNT and queue_ids[0] == _track_ids[0] and queue_ids[TRACK_COUNT - 1] == _track_ids[TRACK_COUNT - 1],
		"队列首尾顺序与入队顺序一致"
	)

	# 5) 滚到队列中段：复用的行节点必须换成对应位置的数据，不能错位。
	# ROW_STRIDE 与 MusicAppPlaybackQueueView 保持一致（行高 64 + 间隔 4）。
	var mid_slot := TRACK_COUNT / 2
	popup.queue_scroll.scroll_vertical = int(mid_slot * 68)
	await get_tree().process_frame
	await get_tree().process_frame

	var visible_titles: Array[String] = []
	var first_visible_slot := -1
	for row in popup._queue_rows:
		if not row.visible:
			continue
		if first_visible_slot < 0:
			first_visible_slot = int(row._queue_index)
		visible_titles.append(row.title_label.text)
	_check(not visible_titles.is_empty(), "滚到中段后仍有可见行")
	_check(
		visible_titles.has("性能测试曲目 %d" % mid_slot),
		"滚到第 %d 项后视口包含该项（实际首行 slot=%d，可见 %d 行）" % [
			mid_slot, first_visible_slot, visible_titles.size()
		]
	)
	# 行必须跟着 queue_list 的宽度走；拿 queue_scroll 的宽度当行宽会让行右侧
	# 被竖向滚动条压住几像素。
	var width_row = popup._queue_rows[0]
	_check(
		is_equal_approx(width_row.size.x, popup.queue_list.size.x),
		"弹窗行宽与列表一致、不被滚动条压住（行 %.1f / 列表 %.1f）" % [
			width_row.size.x, popup.queue_list.size.x
		]
	)

	popup.close_popup()
	await get_tree().process_frame

	# 6) 歌单页：几千首歌的单打开时首屏要多久（与播放列表弹窗同源的渲染模式）。
	var state: MusicAppStateData = DX.save.data.music
	var perf_playlist := PlaylistData.new()
	perf_playlist.title = "性能歌单"
	perf_playlist.count = TRACK_COUNT
	perf_playlist.tracks = _track_ids.duplicate()
	state.playlists.clear()
	state.playlists.append(perf_playlist)
	_showcase._playlist_state_controller.set_selected_playlist_index(0)

	var page_start := _now_msec()
	var playlist_page = _showcase._popup_router_controller.show_popup(MusicAppPopupIds.PLAYLIST)
	var page_open_msec := _now_msec() - page_start
	_check(playlist_page != null, "能打开歌单页")
	if playlist_page != null:
		var pl_frames := 0
		var pl_last: int = -1
		var pl_count: int = playlist_page.song_rows.size()
		var pl_settle_start := _now_msec()
		while pl_frames < 1500:
			if pl_count == pl_last:
				break
			pl_last = pl_count
			await get_tree().process_frame
			pl_frames += 1
			pl_count = int(playlist_page.song_rows.size())
		print("[queue_perf] 歌单页打开 %.2f ms；%d 首歌渲染稳定用 %d 帧 / %.2f ms；行节点 %d" % [
			page_open_msec, TRACK_COUNT, pl_frames, _now_msec() - pl_settle_start, playlist_page.song_rows.size()
		])
		_check(pl_frames <= 3, "歌单页行渲染在 3 帧内稳定（实际 %d 帧）" % pl_frames)
		_check(playlist_page.song_rows.size() < TRACK_COUNT / 4,
			"歌单页只实例化视口内的行（实际 %d 个节点）" % playlist_page.song_rows.size())

		# 滚动后行与 slot 必须对齐，这是虚拟滚动最容易错位的地方。
		var probe_slot := 1000
		playlist_page.playlist_scroll.scroll_vertical = int(probe_slot * 72.0)
		await get_tree().process_frame
		await get_tree().process_frame
		var min_slot := 1 << 30
		for slot in playlist_page._row_slots.keys():
			min_slot = mini(min_slot, int(slot))
		var probe_row = playlist_page._row_slots.get(probe_slot)
		print("[queue_perf] 歌单页滚到第 %d 项：首行 slot=%d，行数 %d" % [
			probe_slot, min_slot, playlist_page._row_slots.size()
		])
		_check(min_slot <= probe_slot and min_slot >= probe_slot - 8,
			"歌单页滚动后首行 slot 对齐（实际 %d）" % min_slot)
		_check(probe_row != null, "第 %d 项有实体行" % probe_slot)
		if probe_row != null:
			var expected_title := ""
			var probe_track: TrackData = _playlist_page_get_track(playlist_page, probe_slot)
			if probe_track != null:
				expected_title = probe_track.get_display_title()
			var actual_title: String = str(probe_row._title_label.text)
			_check(actual_title == expected_title,
				"第 %d 行显示的是第 %d 首（期望 %s，实际 %s）" % [probe_slot, probe_slot, expected_title, actual_title])
			_check(is_equal_approx(probe_row.position.y, float(probe_slot) * 72.0),
				"第 %d 行落在自己的槽位（实际 y=%.1f）" % [probe_slot, probe_row.position.y])
			_check(is_equal_approx(probe_row.size.x, playlist_page.song_list.size.x),
				"行宽撑满列表（行 %.1f / 列表 %.1f）" % [probe_row.size.x, playlist_page.song_list.size.x])
		var expected_scroll_height := float(TRACK_COUNT) * 72.0 - 6.0 + 24.0
		_check(is_equal_approx(playlist_page.song_list.custom_minimum_size.y, expected_scroll_height),
			"列表可滚动高度覆盖全部歌曲（期望 %.1f，实际 %.1f）" % [
				expected_scroll_height, playlist_page.song_list.custom_minimum_size.y
			])

		# 排序模式要拖拽每一行，会临时铺满全部行：量一下这一步的代价。
		var sort_start := _now_msec()
		playlist_page._enter_sort_mode()
		var sort_frames := 0
		while playlist_page.song_rows.size() < TRACK_COUNT and sort_frames < 300:
			await get_tree().process_frame
			sort_frames += 1
		var sort_msec := _now_msec() - sort_start
		var sort_rows: int = playlist_page.song_rows.size()
		print("[queue_perf] 歌单页进入排序模式 %.2f ms / %d 帧；行节点 %d" % [sort_msec, sort_frames, sort_rows])
		_check(sort_rows == TRACK_COUNT, "排序模式铺满全部行（实际 %d 行）" % sort_rows)
		_check(sort_frames > 1, "排序模式按帧补齐，不一次阻塞主线程（实际 %d 帧）" % sort_frames)

		var exit_start := _now_msec()
		playlist_page._set_management_mode(0)
		print("[queue_perf] 歌单页退出排序模式 %.2f ms；行节点 %d" % [
			_now_msec() - exit_start, playlist_page.song_rows.size()
		])
		_check(playlist_page.song_rows.size() < TRACK_COUNT / 4,
			"退出排序后回收多余行（实际 %d 个节点）" % playlist_page.song_rows.size())

		playlist_page.close_popup()
		await get_tree().process_frame

	_finish()

func _seed_tracks() -> void:
	var state: MusicAppStateData = DX.save.data.music
	state.tracks.clear()
	_track_ids.clear()
	for index in TRACK_COUNT:
		var track := TrackData.new()
		track.id = "queue_perf_%d" % index
		track.title = "性能测试曲目 %d" % index
		track.artist = "测试歌手"
		track.duration = 100
		state.tracks.append(track)
		_track_ids.append(track.id)

func _playlist_page_get_track(page, slot_index: int) -> TrackData:
	var ids: Array = page._visible_track_ids
	if slot_index < 0 or slot_index >= ids.size():
		return null
	return DX.save.data.music.get_track_by_id(str(ids[slot_index]))

func _finish() -> void:
	for failure in _failures:
		printerr("[queue_perf] failure: %s" % failure)
	print("Music app queue perf tests: %s failures" % _failures.size())
	get_tree().quit(OK if _failures.is_empty() else FAILED)
