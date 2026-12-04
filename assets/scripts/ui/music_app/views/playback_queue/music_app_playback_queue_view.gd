class_name MusicAppPlaybackQueueView
extends "res://assets/scripts/ui/music_app/music_app_page.gd"

const MusicAppScriptPathsType := preload("res://assets/scripts/constants/music_app_script_paths.gd")
const MusicAppIconsType := preload("res://assets/scripts/constants/music_app_icons.gd")
const MusicAppPlaybackQueueControllerType := preload(
	MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_QUEUE_CONTROLLER
)
const MusicAppPlaybackQueueRowType := preload(
	MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_QUEUE_ROW_VIEW
)
const PLAYBACK_QUEUE_ROW_SCENE := preload(MusicAppScriptPathsType.PLAYBACK_QUEUE_ROW)

## 行高/行距与 playback_queue_row.tscn（64px）和 QueueList 的 separation 保持一致。
const ROW_HEIGHT := 64.0
const ROW_GAP := 4.0
const ROW_STRIDE := ROW_HEIGHT + ROW_GAP
const OVERSCAN_ROWS := 4

var _controller: MusicAppShowcaseController
var _queue_controller
var _is_bound := false

@onready var close_backdrop_button: Button = %CloseBackdropButton
@onready var queue_title_label: Label = %QueueTitleLabel
@onready var playback_mode_button: Button = %PlaybackModeButton
@onready var clear_queue_button: Button = %ClearQueueButton
@onready var queue_scroll: ScrollContainer = %QueueScroll
@onready var queue_list: Control = %QueueList
@onready var empty_label: Label = %EmptyLabel

## 复用的行节点池（只覆盖视口 + 缓冲），滚动时换数据而不是重建节点。
var _queue_rows: Array = []
var _queue_track_count := 0
var _first_slot := -1
var _row_pool_size := -1

## 注入播放队列控制器并完成首次渲染。
func setup(controller: MusicAppShowcaseController) -> void:
	_controller = controller
	_queue_controller = MusicAppPlaybackQueueControllerType.new(controller)
	bind()
	refresh()

## 绑定播放队列弹窗上的固定按钮事件。
func bind() -> void:
	if _is_bound:
		return
	_is_bound = true

	close_backdrop_button.pressed.connect(close_popup)
	playback_mode_button.pressed.connect(_cycle_playback_mode)
	clear_queue_button.pressed.connect(_clear_queue)
	queue_scroll.get_v_scroll_bar().value_changed.connect(_on_scroll_value_changed)
	queue_scroll.resized.connect(_on_scroll_resized)

## 弹窗显示后刷新列表，并滚动到当前播放项。
func on_popup_shown() -> void:
	refresh()
	call_deferred("_scroll_to_current_row")

## 根据当前播放队列刷新标题、模式按钮、空态和行列表。
func refresh() -> void:
	if _queue_controller == null:
		return

	# 只取长度和状态，行数据在渲染视口时逐行取——否则上千首的队列
	# 每次刷新都要同步构造一整份行数据。
	_queue_track_count = _queue_controller.get_queue_track_count()
	var has_tracks: bool = _queue_track_count > 0

	queue_title_label.text = tr("music_app.queue.title_with_count").format(
		{"count": _queue_track_count}
	)
	MusicAppIconsType.apply_icon_button(
		playback_mode_button,
		_queue_controller.get_playback_mode_icon(),
		true,
		false
	)
	playback_mode_button.text = tr(_queue_controller.get_playback_mode_label_key())
	playback_mode_button.disabled = not has_tracks
	clear_queue_button.text = "清空"
	MusicAppIconsType.apply_icon_button(clear_queue_button, MusicAppIconsType.PLAYLIST, true, false)
	clear_queue_button.disabled = not has_tracks

	queue_scroll.visible = has_tracks
	empty_label.visible = not has_tracks
	empty_label.text = tr("music_app.queue.empty")

	# 队列内容变了，视口里的行必须重新取数据。
	_first_slot = -1
	_row_pool_size = -1
	_refresh_visible_rows()

## 只维护视口内（含缓冲）的行节点，滚动时复用；上千首的队列也只渲染十来行。
func _refresh_visible_rows() -> void:
	var total := _queue_track_count
	if total <= 0:
		queue_list.custom_minimum_size = Vector2.ZERO
		# 空队列时把行池收掉：弹窗行数应当如实反映队列为空。
		_sync_row_pool(0)
		_first_slot = -1
		_row_pool_size = -1
		return

	var viewport_height := maxf(queue_scroll.size.y, ROW_STRIDE * 8.0)
	var visible_count := int(ceilf(viewport_height / ROW_STRIDE)) + OVERSCAN_ROWS * 2
	visible_count = mini(visible_count, total)
	var first_slot := int(floorf(queue_scroll.scroll_vertical / ROW_STRIDE)) - OVERSCAN_ROWS
	first_slot = clampi(first_slot, 0, maxi(0, total - visible_count))
	if first_slot == _first_slot and visible_count == _row_pool_size:
		return
	_first_slot = first_slot
	_row_pool_size = visible_count

	queue_list.custom_minimum_size = Vector2(0, total * ROW_STRIDE - ROW_GAP)
	_sync_row_pool(visible_count)
	for index in _queue_rows.size():
		var row = _queue_rows[index]
		var slot := first_slot + index
		if slot >= total:
			row.visible = false
			continue
		var row_data: Dictionary = _queue_controller.get_queue_row(slot)
		if row_data.is_empty():
			row.visible = false
			continue
		row.visible = true
		# 用锚点撑满行容器宽度：queue_scroll 的宽度含滚动条，直接拿来当行宽会让
		# 行右侧被滚动条压住几像素。
		row.offset_top = float(slot) * ROW_STRIDE
		row.offset_bottom = float(slot) * ROW_STRIDE + ROW_HEIGHT
		row.configure(
			slot,
			str(row_data.get("title", "")),
			str(row_data.get("subtitle", "")),
			str(row_data.get("source", "")),
			bool(row_data.get("is_current", false))
		)

## 按目标数量增删播放队列行节点。
func _sync_row_pool(target_size: int) -> void:
	while _queue_rows.size() < target_size:
		var row = PLAYBACK_QUEUE_ROW_SCENE.instantiate()
		queue_list.add_child(row)
		# 宽度跟随 queue_list，纵向位置在 _refresh_visible_rows() 里按 slot 设置。
		row.anchor_left = 0.0
		row.anchor_right = 1.0
		row.anchor_top = 0.0
		row.anchor_bottom = 0.0
		row.offset_left = 0.0
		row.offset_right = 0.0
		row.play_requested.connect(_play_queue_track)
		row.remove_requested.connect(_remove_queue_track)
		_queue_rows.append(row)

	while _queue_rows.size() > target_size:
		var row = _queue_rows.pop_back()
		row.queue_free()

func _on_scroll_value_changed(_value: float) -> void:
	_refresh_visible_rows()

func _on_scroll_resized() -> void:
	_first_slot = -1
	_row_pool_size = -1
	_refresh_visible_rows()

func _cycle_playback_mode() -> void:
	if _queue_controller == null:
		return
	_queue_controller.cycle_playback_mode()
	refresh()

func _clear_queue() -> void:
	if _queue_controller == null:
		return
	_queue_controller.clear_queue()
	# 清空后队列视图必须自己重刷：播放列表控制器在无曲目时发不出
	# Started/Finished/Progress 事件，界面不会自动回来。
	refresh()

func _play_queue_track(queue_index: int) -> void:
	if _queue_controller == null:
		return
	if _queue_controller.play_queue_track(queue_index):
		# The playback controller updates the selected index synchronously.
		# Refresh now so the active row changes before audio loading completes.
		refresh()

func _remove_queue_track(queue_index: int) -> void:
	if _queue_controller == null:
		return
	_queue_controller.remove_queue_track(queue_index)
	refresh()

## 将滚动位置定位到当前播放的队列项。
func _scroll_to_current_row() -> void:
	if _queue_controller == null:
		return
	var current_queue_index := int(_queue_controller.get_current_queue_index())
	if current_queue_index < 0 or current_queue_index >= _queue_track_count:
		return
	# 只滚到位置上；具体渲染由 value_changed 驱动的 _refresh_visible_rows 完成。
	queue_scroll.scroll_vertical = int(maxf(0.0, current_queue_index * ROW_STRIDE - ROW_HEIGHT))
