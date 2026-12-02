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
const SONG_ROWS_PER_FRAME := 6

var _controller: MusicAppShowcaseController
var _playlist_controller: MusicAppPlaylistController
var _is_bound := false
var _management_mode := MODE_NORMAL
var _selected_slots := {}
var _visible_track_ids: Array[String] = []
var _dragging_slot_index := -1
var _collection_saved := false
var _song_render_generation := 0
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
@onready var song_list: VBoxContainer = $Margin/PlaylistVBox/PlaylistScroll/SongList
@onready var song_bottom_space: Control = $Margin/PlaylistVBox/PlaylistScroll/SongList/SongBottomSpace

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
		_sync_song_rows(0)
		_sync_empty_state(false)
		_set_management_mode(MODE_NORMAL)
		return

	var playlist: PlaylistData = _playlist_controller.get_selected_playlist()
	_visible_track_ids = _playlist_controller.get_selected_playlist_track_ids()

	_sync_song_rows(_visible_track_ids.size())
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

	_configure_song_rows()

	_prune_selected_slots()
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

func _sync_song_rows(target_size: int) -> void:
	while song_rows.size() > target_size:
		var row: MusicAppPlaylistSongRow = song_rows.pop_back()
		row.queue_free()

	_song_render_generation += 1
	var render_generation := _song_render_generation
	if song_rows.size() < target_size:
		call_deferred("_populate_song_rows_batched", render_generation)

func _configure_song_rows() -> void:
	var configured_count := mini(song_rows.size(), _visible_track_ids.size())
	for index in configured_count:
		_configure_song_row(index)

func _configure_song_row(index: int) -> void:
	if index < 0 or index >= song_rows.size() or index >= _visible_track_ids.size():
		return
	var track_id: String = _visible_track_ids[index]
	var track: TrackData = _playlist_controller.get_track(track_id)
	song_rows[index].configure(index, track)
	song_rows[index].set_management_mode(_management_mode, _is_slot_selected(index))

## 分帧创建歌单歌曲行，避免打开大歌单时阻塞音频主循环。
func _populate_song_rows_batched(render_generation: int) -> void:
	var next_index := song_rows.size()
	while next_index < _visible_track_ids.size():
		if render_generation != _song_render_generation:
			return
		var row := PLAYLIST_SONG_ROW_SCENE.instantiate() as MusicAppPlaylistSongRow
		song_list.add_child(row)
		song_list.move_child(row, song_bottom_space.get_index())
		row.play_requested.connect(_select_song_from_playlist)
		row.selection_toggled.connect(_toggle_slot_selection)
		row.delete_requested.connect(_delete_single_slot)
		row.sort_drag_started.connect(_begin_sort_drag)
		row.sort_drag_moved.connect(_move_sort_drag)
		row.sort_drag_ended.connect(_finish_sort_drag)
		song_rows.append(row)
		_configure_song_row(next_index)
		next_index += 1
		if next_index < _visible_track_ids.size() and next_index % SONG_ROWS_PER_FRAME == 0:
			await get_tree().process_frame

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
	_refresh_row_modes()
	_update_action_buttons()

func _refresh_row_modes() -> void:
	for index in song_rows.size():
		song_rows[index].set_management_mode(_management_mode, _is_slot_selected(index))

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
	if _playlist_controller.move_selected_playlist_track(_dragging_slot_index, target_slot):
		_dragging_slot_index = target_slot
		refresh()

func _finish_sort_drag(_slot_index: int) -> void:
	_dragging_slot_index = -1

func _find_sort_target_slot(global_y: float) -> int:
	if song_rows.is_empty():
		return 0
	for index in song_rows.size():
		var row_rect := song_rows[index].get_global_rect()
		if global_y < row_rect.position.y + row_rect.size.y * 0.5:
			return index
	return song_rows.size() - 1

func _is_slot_selected(slot_index: int) -> bool:
	return bool(_selected_slots.get(slot_index, false))

func _is_all_selected() -> bool:
	return not _visible_track_ids.is_empty() and _selected_slots.size() == _visible_track_ids.size()

func _prune_selected_slots() -> void:
	for slot_index in _selected_slots.keys():
		if int(slot_index) < 0 or int(slot_index) >= _visible_track_ids.size():
			_selected_slots.erase(slot_index)
