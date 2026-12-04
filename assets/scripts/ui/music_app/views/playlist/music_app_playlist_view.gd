class_name MusicAppPlaylistView
extends "res://assets/scripts/ui/music_app/music_app_page.gd"
const TrackTargetPanelScript := preload("res://assets/scripts/ui/music_app/views/common/music_app_track_target_panel.gd")
const TrackEditControllerScript := preload("res://assets/scripts/ui/music_app/controllers/music_app_track_edit_controller.gd")

const MusicAppScriptPathsType := preload("res://assets/scripts/constants/music_app_script_paths.gd")
const MusicAppIconsType := preload("res://assets/scripts/constants/music_app_icons.gd")
const PLAYLIST_SONG_ROW_SCENE := preload(MusicAppScriptPathsType.PLAYLIST_SONG_ROW)

const MODE_NORMAL := MusicAppPlaylistSongRow.MODE_NORMAL
const MODE_SORT := MusicAppPlaylistSongRow.MODE_SORT
const MODE_DELETE := MusicAppPlaylistSongRow.MODE_DELETE
const MODE_SELECT := MusicAppPlaylistSongRow.MODE_SELECT
## 与 playlist_song_row.tscn 的 66 高 + SongList 原来的 6 间距保持一致。
const ROW_HEIGHT := 66.0
const ROW_GAP := 6.0
const ROW_STRIDE := ROW_HEIGHT + ROW_GAP
const OVERSCAN_ROWS := 4
const LIST_BOTTOM_SPACE := 24.0
## 排序模式要铺满全部行，但一次建几千行会把音频主循环饿死，所以按帧补齐。
const SORT_ROWS_PER_FRAME := 80

var _controller: MusicAppShowcaseController
var _playlist_controller: MusicAppPlaylistController
var _is_bound := false
var _management_mode := MODE_NORMAL
var _selected_slots := {}
var _visible_track_ids: Array[String] = []
var _dragging_slot_index := -1
var _collection_saved := false
var _row_pool_full := false
var _row_data_dirty := true
var _refreshing_rows := false
var _row_slots := {}
var _pending_full_slots: Array = []
var _pending_full_cursor := 0
var _target_panel
var _add_selected_button: Button
var _rename_selected_button: Button
var _pending_rename_tracks: Array = []
var _edit_controller

@onready var playlist_back_button: Button = %PlaylistBackButton
@onready var playlist_search_button: Button = %PlaylistSearchButton
@onready var playlist_more_button: Button = %PlaylistMoreButton
@onready var playlist_hero_icon_rect: TextureRect = %PlaylistHeroIconRect
@onready var playlist_hero_title_label: Label = %PlaylistHeroTitleLabel
@onready var playlist_hero_count_label: Label = %PlaylistHeroCountLabel
@onready var play_all_button: Button = %PlayAllButton
@onready var play_all_icon_rect: TextureRect = %PlayAllIconRect
@onready var play_all_label: Label = %PlayAllLabel
@onready var delete_selected_button: Button = %DeleteSelectedButton
@onready var playlist_actions_row: HBoxContainer = $Margin/PlaylistVBox/PlaylistActionsRow
@onready var playlist_scroll: ScrollContainer = %PlaylistScroll
@onready var playlist_empty_label: Label = %PlaylistEmptyLabel
@onready var playlist_more_menu_scrim: Button = %PlaylistMoreMenuScrim
@onready var playlist_more_menu_panel: Panel = %PlaylistMoreMenuPanel
@onready var sort_mode_button: Button = %SortModeButton
@onready var delete_mode_button: Button = %DeleteModeButton
@onready var rename_all_button: Button = %RenameAllButton
@onready var save_collection_button: Button = get_node_or_null("%SaveCollectionButton") as Button
@onready var song_list: Control = $Margin/PlaylistVBox/PlaylistScroll/SongList

var song_rows: Array[MusicAppPlaylistSongRow] = []

func setup(controller: MusicAppShowcaseController) -> void:
	_controller = controller
	_playlist_controller = MusicAppPlaylistController.new(controller)
	_edit_controller = TrackEditControllerScript.new(controller)
	_collection_saved = false
	bind()
	refresh()

func bind() -> void:
	if _is_bound:
		return
	_is_bound = true

	playlist_back_button.pressed.connect(close_page)
	playlist_search_button.pressed.connect(_show_search_placeholder)
	playlist_more_button.pressed.connect(_toggle_more_menu)
	play_all_button.pressed.connect(_on_primary_action_pressed)
	delete_selected_button.pressed.connect(_delete_selected_slots)
	playlist_more_menu_scrim.pressed.connect(_hide_more_menu)
	sort_mode_button.pressed.connect(_enter_sort_mode)
	delete_mode_button.pressed.connect(_enter_delete_mode)
	rename_all_button.pressed.connect(_on_rename_all_pressed)
	if save_collection_button != null:
		save_collection_button.pressed.connect(_save_collection)
	_setup_batch_actions()

	# 虚拟滚动：只跟随滚动条与视口尺寸变化重排可见行。
	var scroll_bar := playlist_scroll.get_v_scroll_bar()
	if scroll_bar != null and not scroll_bar.value_changed.is_connected(_on_scroll_value_changed):
		scroll_bar.value_changed.connect(_on_scroll_value_changed)
	if not playlist_scroll.resized.is_connected(_on_scroll_resized):
		playlist_scroll.resized.connect(_on_scroll_resized)
	set_process(false)

func refresh() -> void:
	if _target_panel != null:
		_target_panel.hide_panel()
	if _controller == null:
		return

	if _playlist_controller.get_playlists().is_empty():
		_visible_track_ids = []
		playlist_hero_icon_rect.texture = MusicAppIconsType.HEART_FILLED
		playlist_hero_title_label.text = tr("music_app.playlist.favorites_title")
		playlist_hero_count_label.text = _playlist_controller.format_total_track_count(0)
		_row_data_dirty = true
		_refresh_visible_rows()
		_sync_empty_state(false)
		_set_management_mode(MODE_NORMAL)
		return

	var playlist: PlaylistData = _playlist_controller.get_selected_playlist()
	_visible_track_ids = _playlist_controller.get_selected_playlist_track_ids()
	_prune_selected_slots()

	_row_data_dirty = true
	_refresh_visible_rows()
	_sync_empty_state(not _visible_track_ids.is_empty())
	if _visible_track_ids.is_empty():
		_set_management_mode(MODE_NORMAL)
	playlist_hero_title_label.text = _playlist_controller.get_playlist_display_title(playlist)
	playlist_hero_count_label.text = _playlist_controller.format_total_track_count(playlist.count)
	playlist_hero_icon_rect.texture = (
		MusicAppIconsType.HEART_FILLED
		if MusicAppStateData.is_system_favorite_playlist(playlist)
		else MusicAppIconsType.MUSICAL_NOTE
	)

	_update_action_buttons()
	if save_collection_button != null:
		var is_temporary_collection := playlist != null and playlist.mark == "__plugin_collection__"
		save_collection_button.visible = is_temporary_collection or _collection_saved
		save_collection_button.disabled = _collection_saved
		save_collection_button.text = "已收藏" if _collection_saved else "收藏歌单"
		save_collection_button.icon = MusicAppIconsType.HEART_FILLED if _collection_saved else MusicAppIconsType.HEART_OUTLINE

## 返回键优先退出排序/删除/多选，避免一按就关掉整个歌单页并丢选择。
func _unhandled_input(event: InputEvent) -> void:
	if not visible or _management_mode == MODE_NORMAL:
		return
	if event.is_action_pressed("ui_cancel"):
		_set_management_mode(MODE_NORMAL)
		get_viewport().set_input_as_handled()

func close_page() -> void:
	_hide_more_menu()
	if _target_panel != null:
		_target_panel.hide_panel()
	_playlist_controller.cleanup_temporary_collection()
	close_popup()

func close_popup() -> void:
	_playlist_controller.cleanup_temporary_collection()
	super.close_popup()

func _on_primary_action_pressed() -> void:
	if _management_mode == MODE_SORT:
		_set_management_mode(MODE_NORMAL)
		return
	if _management_mode == MODE_DELETE or _management_mode == MODE_SELECT:
		_toggle_select_all()
		return
	if not _playlist_controller.play_selected_playlist_from_start():
		_playlist_controller.show_empty_playlist_placeholder()

func _select_song_from_playlist(slot_index: int) -> void:
	if _management_mode != MODE_NORMAL:
		return
	_playlist_controller.play_selected_playlist_track(slot_index)

func _show_search_placeholder() -> void:
	_playlist_controller.show_search_placeholder()

func _sync_empty_state(has_tracks: bool) -> void:
	playlist_scroll.visible = has_tracks
	playlist_empty_label.visible = not has_tracks
	playlist_empty_label.text = "这个歌单里还没有歌曲"

## 歌单可能有几千首；普通模式只实例化视口内的行，排序模式才铺满全部行。
func _refresh_visible_rows() -> void:
	if _refreshing_rows:
		return
	_refreshing_rows = true
	if _visible_track_ids.is_empty():
		_clear_row_pool()
		song_list.custom_minimum_size = Vector2.ZERO
		_refreshing_rows = false
		return

	var total := _visible_track_ids.size()
	if _row_pool_full:
		_queue_full_row_pool(total)
	else:
		_clear_pending_full_rows()
		var viewport_height := maxf(playlist_scroll.size.y, ROW_STRIDE * 8.0)
		var visible_count := int(ceil(viewport_height / ROW_STRIDE)) + OVERSCAN_ROWS * 2
		var first_slot := maxi(0, int(floor(float(playlist_scroll.scroll_vertical) / ROW_STRIDE)) - OVERSCAN_ROWS)
		var last_slot := mini(total, first_slot + visible_count)
		_sync_visible_row_slots(_slot_range(first_slot, last_slot))

	song_list.custom_minimum_size = Vector2(0, total * ROW_STRIDE - ROW_GAP + LIST_BOTTOM_SPACE)
	_refreshing_rows = false

func _process(_delta: float) -> void:
	if _pending_full_cursor >= _pending_full_slots.size():
		return
	var budget := SORT_ROWS_PER_FRAME
	while budget > 0 and _pending_full_cursor < _pending_full_slots.size():
		var slot := int(_pending_full_slots[_pending_full_cursor])
		_pending_full_cursor += 1
		if not _row_slots.has(slot):
			_create_row_at_slot(slot)
		budget -= 1
	if _pending_full_cursor >= _pending_full_slots.size():
		_clear_pending_full_rows()

func _queue_full_row_pool(total: int) -> void:
	_pending_full_slots.clear()
	_pending_full_cursor = 0
	for slot in range(total):
		if _row_slots.has(slot):
			if _row_data_dirty:
				_configure_row_at_slot(slot)
			continue
		_pending_full_slots.append(slot)
	_row_data_dirty = false
	# 没有待补的行就不要每帧空转。
	set_process(not _pending_full_slots.is_empty())

func _clear_pending_full_rows() -> void:
	_pending_full_slots.clear()
	_pending_full_cursor = 0
	set_process(false)

func _on_scroll_value_changed(_value: float) -> void:
	if _row_pool_full:
		return
	_refresh_visible_rows()

func _on_scroll_resized() -> void:
	_refresh_visible_rows()

func _slot_range(from_slot: int, to_slot: int) -> Array:
	var slots: Array = []
	for slot in range(from_slot, to_slot):
		slots.append(slot)
	return slots

func _sync_visible_row_slots(slots: Array) -> void:
	var wanted := {}
	for slot in slots:
		wanted[int(slot)] = true

	for slot in _row_slots.keys():
		if wanted.has(int(slot)):
			continue
		var stale: MusicAppPlaylistSongRow = _row_slots[slot]
		_row_slots.erase(slot)
		if is_instance_valid(stale):
			song_rows.erase(stale)
			stale.queue_free()

	var dirty := _row_data_dirty
	for slot in slots:
		var index := int(slot)
		if _row_slots.has(index):
			if dirty:
				_configure_row_at_slot(index)
			continue
		_create_row_at_slot(index)
	_row_data_dirty = false

func _create_row_at_slot(slot_index: int) -> void:
	var row := PLAYLIST_SONG_ROW_SCENE.instantiate() as MusicAppPlaylistSongRow
	song_list.add_child(row)
	row.play_requested.connect(_select_song_from_playlist)
	row.selection_toggled.connect(_toggle_slot_selection)
	row.delete_requested.connect(_delete_single_slot)
	row.sort_drag_started.connect(_begin_sort_drag)
	row.sort_drag_moved.connect(_move_sort_drag)
	row.sort_drag_ended.connect(_finish_sort_drag)
	row.set_meta(&"slot", slot_index)
	_row_slots[slot_index] = row
	song_rows.append(row)
	_place_row(row, slot_index)
	_configure_row_at_slot(slot_index)

func _place_row(row: Control, slot_index: int) -> void:
	var top := float(slot_index) * ROW_STRIDE
	row.anchor_left = 0.0
	row.anchor_right = 1.0
	row.anchor_top = 0.0
	row.anchor_bottom = 0.0
	row.offset_left = 0.0
	row.offset_right = 0.0
	row.offset_top = top
	row.offset_bottom = top + ROW_HEIGHT

func _configure_row_at_slot(slot_index: int) -> void:
	var row: MusicAppPlaylistSongRow = _row_slots.get(slot_index)
	if row == null or not is_instance_valid(row):
		return
	if slot_index < 0 or slot_index >= _visible_track_ids.size():
		return
	var track_id: String = _visible_track_ids[slot_index]
	var track: TrackData = _playlist_controller.get_track(track_id)
	row.configure(slot_index, track)
	row.set_management_mode(_management_mode, _is_slot_selected(slot_index))

## 排序要拖拽全部行，所以模式下铺满；退出后回到只渲染视口。
func _set_row_pool_full(full: bool) -> void:
	if _row_pool_full == full:
		return
	_row_pool_full = full
	_clear_row_pool()

func _clear_row_pool() -> void:
	_clear_pending_full_rows()
	for slot in _row_slots.keys():
		var row: MusicAppPlaylistSongRow = _row_slots[slot]
		if is_instance_valid(row):
			row.queue_free()
	_row_slots.clear()
	song_rows.clear()

func _toggle_more_menu() -> void:
	if playlist_more_menu_panel.visible:
		_hide_more_menu()
		return
	playlist_more_menu_panel.visible = true
	playlist_more_menu_scrim.visible = true

func _save_collection() -> void:
	_hide_more_menu()
	var saved := _playlist_controller.save_temporary_collection()
	if saved:
		_collection_saved = true
		refresh()
		var home_popup = _playlist_controller.get_popup_router_controller().get_popup(MusicAppPopupIds.HOME)
		if home_popup != null and home_popup.has_method("refresh"):
			home_popup.refresh()
		_playlist_controller.show_toast("专辑已收藏到我的歌单")
	else:
		# 重复收藏时控制器会切换到已有歌单，按钮仍保持明确的已收藏状态。
		_collection_saved = true
		refresh()
		_playlist_controller.show_toast("歌单已在我的歌单中")

func _hide_more_menu() -> void:
	playlist_more_menu_panel.visible = false
	playlist_more_menu_scrim.visible = false

func _enter_sort_mode() -> void:
	_hide_more_menu()
	if _visible_track_ids.is_empty():
		_playlist_controller.show_sort_empty_placeholder()
		return
	_set_management_mode(MODE_SORT)

func _enter_delete_mode() -> void:
	_hide_more_menu()
	if _visible_track_ids.is_empty():
		_playlist_controller.show_delete_empty_placeholder()
		return
	_set_management_mode(MODE_DELETE)

func _setup_batch_actions() -> void:
	_add_selected_button = Button.new()
	_add_selected_button.text = "加入..."
	_add_selected_button.visible = false
	_add_selected_button.pressed.connect(_on_add_selected_pressed)
	playlist_actions_row.add_child(_add_selected_button)

	_rename_selected_button = Button.new()
	_rename_selected_button.text = "改标题"
	_rename_selected_button.visible = false
	_rename_selected_button.pressed.connect(_on_rename_selected_pressed)
	playlist_actions_row.add_child(_rename_selected_button)

	_target_panel = TrackTargetPanelScript.new()
	add_child(_target_panel)
	_target_panel.setup(_playlist_controller)
	_target_panel.target_chosen.connect(_on_batch_target_chosen)

	var menu_vbox := playlist_more_menu_panel.get_node_or_null("Margin/MenuVBox") as VBoxContainer
	if menu_vbox == null:
		return
	# 沿用「排序/删除」两个菜单项的样式，避免运行时按钮画到面板外面。
	var style_template := menu_vbox.get_node_or_null("SortModeButton") as Button
	var select_button := Button.new()
	select_button.text = "选择歌曲"
	select_button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	select_button.custom_minimum_size = Vector2(0, 38)
	select_button.add_theme_font_size_override("font_size", 14)
	select_button.add_theme_color_override("font_color", Color(0.968627, 0.968627, 0.972549, 1))
	if style_template != null:
		for style_name in ["normal", "pressed", "hover", "disabled"]:
			var style := style_template.get_theme_stylebox(style_name)
			if style != null:
				select_button.add_theme_stylebox_override(style_name, style)
	select_button.pressed.connect(_enter_select_mode)
	menu_vbox.add_child(select_button)

func _enter_select_mode() -> void:
	_hide_more_menu()
	if _visible_track_ids.is_empty():
		_playlist_controller.show_toast("这个歌单里还没有可选择的歌曲。")
		return
	_set_management_mode(MODE_SELECT)

func _on_rename_selected_pressed() -> void:
	if _management_mode != MODE_SELECT:
		return
	var track_ids := _get_selected_track_ids()
	if track_ids.is_empty():
		_playlist_controller.show_toast("请先选择要改标题的歌曲。")
		return
	var tracks: Array = []
	for track_id in track_ids:
		var track = _playlist_controller.get_track_by_id(str(track_id))
		if track != null:
			tracks.append(track)
	if tracks.is_empty():
		return
	_open_rule_picker(tracks)

func _on_rename_all_pressed() -> void:
	_hide_more_menu()
	if _visible_track_ids.is_empty():
		_playlist_controller.show_toast("这个歌单里还没有歌曲。")
		return
	var tracks: Array = []
	for track_id in _visible_track_ids:
		var track = _playlist_controller.get_track_by_id(str(track_id))
		if track != null:
			tracks.append(track)
	if tracks.is_empty():
		_playlist_controller.show_toast("这个歌单里的歌曲已不在曲库中。")
		return
	_open_rule_picker(tracks)

## 整理标题前先让玩家选规则，不替玩家猜「哪边是歌手」。
func _open_rule_picker(tracks: Array) -> void:
	if tracks.is_empty():
		return
	var rules: Array = _edit_controller.get_parse_rules()
	if rules.is_empty():
		_playlist_controller.show_toast("还没有可用规则。到「设置 - 标题解析规则」里添加。")
		return
	_pending_rename_tracks = tracks
	var sample := ""
	var first_track = tracks[0]
	if first_track != null:
		sample = str(first_track.title)
	var popup: Node = _playlist_controller.show_popup(MusicAppPopupIds.RULE_PICKER)
	if popup == null or not (popup is MusicAppRulePickerPopup):
		_pending_rename_tracks = []
		return
	(popup as MusicAppRulePickerPopup).open_for(rules, sample, Callable(self, "_on_rule_picked_for_rename"))

func _on_rule_picked_for_rename(rule: TitleParseRule) -> void:
	var tracks := _pending_rename_tracks
	_pending_rename_tracks = []
	if tracks.is_empty() or rule == null:
		return
	var result: Dictionary = _edit_controller.apply_rule_to_tracks(tracks, rule)
	_playlist_controller.show_toast(_rename_result_text(result))
	if int(result.get("matched", 0)) > 0:
		if _management_mode == MODE_SELECT:
			_set_management_mode(MODE_NORMAL)
		refresh()

func _rename_result_text(result: Dictionary) -> String:
	if not bool(result.get("ok", false)):
		return str(result.get("error", "改名失败，请检查规则。"))
	var matched := int(result.get("matched", 0))
	var skipped := int(result.get("skipped", 0))
	var changed := 0
	for detail in result.get("details", []):
		if bool(detail.get("changed", false)):
			changed += 1
	if matched <= 0:
		return "没有标题命中这条规则。换一条规则，或到「设置 - 标题解析规则」里按你的标题写法新增。"
	if changed <= 0:
		return "命中 %d 首，但歌名和歌手本来就和规则一致。" % matched
	if skipped > 0:
		return "已改 %d 首，%d 首没匹配到规则。" % [changed, skipped]
	return "已改 %d 首。" % changed

func _on_add_selected_pressed() -> void:
	if _management_mode != MODE_SELECT:
		return
	if _selected_slots.is_empty():
		_playlist_controller.show_toast("请先选择要加入的歌曲。")
		return
	_target_panel.show_panel(_selected_slots.size())

func _on_batch_target_chosen(kind: String, playlist_index: int) -> void:
	var track_ids := _get_selected_track_ids()
	if track_ids.is_empty():
		return
	var added := 0
	if kind == TrackTargetPanelScript.KIND_FAVORITE:
		added = _playlist_controller.add_tracks_to_favorite(track_ids)
	elif kind == TrackTargetPanelScript.KIND_QUEUE:
		added = _playlist_controller.append_tracks_to_queue(track_ids)
	elif kind == TrackTargetPanelScript.KIND_PLAYLIST:
		added = _playlist_controller.add_tracks_to_playlist(playlist_index, track_ids)
	if added <= 0:
		refresh()
		_playlist_controller.show_toast("没有新增歌曲，可能都已在该歌单里。")
		return
	_selected_slots.clear()
	refresh()
	_playlist_controller.show_toast("已加入 %d 首。" % added)

func _get_selected_track_ids() -> Array[String]:
	var result: Array[String] = []
	for slot_index in _selected_slots.keys():
		var index := int(slot_index)
		if index >= 0 and index < _visible_track_ids.size():
			result.append(_visible_track_ids[index])
	return result

func _set_management_mode(mode: int) -> void:
	if _management_mode == mode and mode != MODE_DELETE:
		return
	_management_mode = mode
	_dragging_slot_index = -1
	if mode != MODE_DELETE and mode != MODE_SELECT:
		_selected_slots.clear()
	# 排序模式要拖拽每一行，临时铺满；其它模式回到只渲染视口。
	_set_row_pool_full(mode == MODE_SORT)
	_row_data_dirty = true
	_refresh_visible_rows()
	_update_action_buttons()

func _refresh_row_modes() -> void:
	for row in song_rows:
		if not is_instance_valid(row):
			continue
		row.set_management_mode(_management_mode, _is_slot_selected(int(row.get_meta(&"slot", -1))))

func _update_action_buttons() -> void:
	delete_selected_button.visible = _management_mode == MODE_DELETE or _management_mode == MODE_SELECT
	if _add_selected_button != null:
		_add_selected_button.visible = _management_mode == MODE_SELECT
	if _rename_selected_button != null:
		_rename_selected_button.visible = _management_mode == MODE_SELECT
	play_all_icon_rect.visible = _management_mode == MODE_NORMAL
	if _management_mode == MODE_SORT:
		play_all_label.text = "完成排序"
	elif _management_mode == MODE_DELETE:
		play_all_label.text = "取消全选" if _is_all_selected() else "全选"
		var selected_count := _selected_slots.size()
		delete_selected_button.text = "删除选择" if selected_count == 0 else "删除选择 %d" % selected_count
	elif _management_mode == MODE_SELECT:
		play_all_label.text = "取消全选" if _is_all_selected() else "全选"
		# 多选没有独立的退出按钮，复用删除键作为「完成」。
		delete_selected_button.text = "完成"
		if _add_selected_button != null:
			var select_count := _selected_slots.size()
			_add_selected_button.text = "加入..." if select_count == 0 else "加入 %d 首..." % select_count
		if _rename_selected_button != null:
			var rename_count := _selected_slots.size()
			_rename_selected_button.text = "改标题" if rename_count == 0 else "改标题 %d 首" % rename_count
	else:
		play_all_label.text = tr("music_app.playlist.play_all")
		delete_selected_button.text = "删除选择"

func _toggle_slot_selection(slot_index: int) -> void:
	if _management_mode != MODE_DELETE and _management_mode != MODE_SELECT:
		return
	if _is_slot_selected(slot_index):
		_selected_slots.erase(slot_index)
	else:
		_selected_slots[slot_index] = true
	_refresh_row_modes()
	_update_action_buttons()

func _toggle_select_all() -> void:
	if _visible_track_ids.is_empty():
		return
	if _is_all_selected():
		_selected_slots.clear()
	else:
		_selected_slots.clear()
		for index in _visible_track_ids.size():
			_selected_slots[index] = true
	_refresh_row_modes()
	_update_action_buttons()

func _delete_single_slot(slot_index: int) -> void:
	if _management_mode != MODE_DELETE:
		return
	if _playlist_controller.delete_selected_playlist_track(slot_index):
		_selected_slots.clear()
		refresh()

func _delete_selected_slots() -> void:
	if _management_mode == MODE_SELECT:
		_set_management_mode(MODE_NORMAL)
		return
	if _management_mode != MODE_DELETE:
		return
	if _selected_slots.is_empty():
		_playlist_controller.show_delete_selection_empty_placeholder()
		return
	if _playlist_controller.delete_selected_playlist_tracks(_selected_slots.keys()) > 0:
		_selected_slots.clear()
		refresh()

func _begin_sort_drag(slot_index: int) -> void:
	if _management_mode != MODE_SORT:
		return
	_dragging_slot_index = slot_index

func _move_sort_drag(pointer_position: Vector2) -> void:
	if _management_mode != MODE_SORT or _dragging_slot_index < 0:
		return
	var target_slot := _find_sort_target_slot(pointer_position.y)
	if target_slot == _dragging_slot_index:
		return
	if not _playlist_controller.move_selected_playlist_track(_dragging_slot_index, target_slot):
		return
	var moved_from := _dragging_slot_index
	_dragging_slot_index = target_slot
	# 只重配换位的区间，不整份重建：拖拽时每帧都会走到这里。
	_visible_track_ids = _playlist_controller.get_selected_playlist_track_ids()
	for slot in range(mini(moved_from, target_slot), maxi(moved_from, target_slot) + 1):
		_configure_row_at_slot(slot)

func _finish_sort_drag(_slot_index: int) -> void:
	_dragging_slot_index = -1

## 行高固定，直接按坐标算落点，不必遍历所有行取 rect。
func _find_sort_target_slot(global_y: float) -> int:
	if _visible_track_ids.is_empty():
		return 0
	var local_y := global_y - song_list.global_position.y
	var slot := int(floor(local_y / ROW_STRIDE))
	return clampi(slot, 0, _visible_track_ids.size() - 1)

func _is_slot_selected(slot_index: int) -> bool:
	return bool(_selected_slots.get(slot_index, false))

func _is_all_selected() -> bool:
	return not _visible_track_ids.is_empty() and _selected_slots.size() == _visible_track_ids.size()

func _prune_selected_slots() -> void:
	for slot_index in _selected_slots.keys():
		if int(slot_index) < 0 or int(slot_index) >= _visible_track_ids.size():
			_selected_slots.erase(slot_index)
