class_name MusicAppDownloadManagementView
extends "res://assets/scripts/ui/music_app/music_app_page.gd"

## 下载管理页：统计卡（数量 / 占用）+ 下载列表 + 空态引导。

const MusicAppScriptPathsType := preload("res://assets/scripts/constants/music_app_script_paths.gd")
const ManagementControllerScript := preload(MusicAppScriptPathsType.MUSIC_APP_DOWNLOAD_MANAGEMENT_CONTROLLER)
const DownloadRowScene := preload(MusicAppScriptPathsType.DOWNLOAD_ROW)

var _controller: MusicAppShowcaseController
var _management_controller
var _is_bound := false
var _rows: Dictionary = {}
## 列表当前可见的曲目顺序：点单曲播放时把它整份交给播放队列。
var _visible_track_ids: Array[String] = []

@onready var back_button: Button = %DownloadManagementBackButton
@onready var open_folder_button: Button = %OpenFolderButton
@onready var hero_card: PanelContainer = %HeroCard
@onready var count_label: Label = %CountLabel
@onready var size_label: Label = %SizeLabel
@onready var prefer_existing_button: Button = %PreferExistingButton
@onready var prefer_existing_state: Label = %PreferExistingState
@onready var section_row: HBoxContainer = %SectionRow
@onready var list: VBoxContainer = %DownloadList
@onready var empty_state: VBoxContainer = %DownloadEmpty
@onready var empty_action_button: Button = %EmptyActionButton

func setup(controller: MusicAppShowcaseController) -> void:
	_controller = controller
	_management_controller = ManagementControllerScript.new(controller)
	bind()
	refresh()

func bind() -> void:
	if _is_bound:
		return
	_is_bound = true
	back_button.pressed.connect(close_popup)
	open_folder_button.pressed.connect(_on_open_folder_pressed)
	empty_action_button.pressed.connect(_on_empty_action_pressed)
	prefer_existing_button.pressed.connect(_on_prefer_existing_pressed)

func on_popup_shown() -> void:
	refresh()

func refresh() -> void:
	if list == null:
		return
	var records: Array[MusicDownloadRecordData] = []
	if _management_controller != null:
		records = _management_controller.get_downloads()
	_visible_track_ids.clear()
	for record in records:
		if record != null and not record.track_id.is_empty():
			_visible_track_ids.append(record.track_id)
	_sync_rows(records)
	var has_records := not records.is_empty()
	if count_label != null:
		count_label.text = str(records.size())
	if size_label != null and _management_controller != null:
		size_label.text = _management_controller.get_total_size_text()
	_refresh_prefer_existing()
	if hero_card != null:
		hero_card.visible = has_records
	if section_row != null:
		section_row.visible = has_records
	if empty_state != null:
		empty_state.visible = not has_records

## 按 track_id 复用行，避免每次刷新重建（删除后列表会立刻变短）。
func _sync_rows(records: Array[MusicDownloadRecordData]) -> void:
	var wanted := {}
	for record in records:
		if record != null and not record.track_id.is_empty():
			wanted[record.track_id] = record

	for track_id in _rows.keys():
		if wanted.has(track_id):
			continue
		var stale: Node = _rows[track_id]
		_rows.erase(track_id)
		if is_instance_valid(stale):
			list.remove_child(stale)
			stale.queue_free()

	var index := 0
	for record in records:
		if record == null or record.track_id.is_empty():
			continue
		var row: Node = _rows.get(record.track_id)
		if row == null or not is_instance_valid(row):
			row = DownloadRowScene.instantiate()
			list.add_child(row)
			row.play_pressed.connect(_on_row_play_pressed)
			row.delete_pressed.connect(_on_row_delete_pressed)
			_rows[record.track_id] = row
		row.configure(record)
		list.move_child(row, index)
		index += 1

func _refresh_prefer_existing() -> void:
	if prefer_existing_button == null or prefer_existing_state == null or _management_controller == null:
		return
	var enabled: bool = _management_controller.is_prefer_existing_download()
	prefer_existing_state.text = "已开启" if enabled else "已关闭"
	prefer_existing_state.add_theme_color_override(
		"font_color",
		Color(0.95, 0.35, 0.42, 1) if enabled else Color(0.45, 0.45, 0.48, 1)
	)

func _on_prefer_existing_pressed() -> void:
	if _management_controller == null:
		return
	var next: bool = not _management_controller.is_prefer_existing_download()
	_management_controller.set_prefer_existing_download(next)
	_refresh_prefer_existing()
	_management_controller.show_toast(
		"已开启：重复曲目直接用下载好的文件" if next else "已关闭：重复曲目会先问你"
	)

func _on_open_folder_pressed() -> void:
	if _management_controller != null:
		_management_controller.open_download_directory()

func _on_empty_action_pressed() -> void:
	if _management_controller != null:
		_management_controller.open_plugin_browser()

func _on_row_play_pressed(track_id: String) -> void:
	if _management_controller != null:
		_management_controller.play_download(track_id, _visible_track_ids)

func _on_row_delete_pressed(track_id: String) -> void:
	if _management_controller == null:
		return
	var result: Dictionary = _management_controller.remove_download(track_id)
	if bool(result.get("ok", false)):
		_management_controller.show_toast("已删除下载")
		refresh()
	else:
		_management_controller.show_toast(str(result.get("error", "删除失败")))
