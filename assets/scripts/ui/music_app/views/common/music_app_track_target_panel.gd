class_name MusicAppTrackTargetPanel
extends Control

## 批量曲目操作的目标选择面板：加入我喜欢、播放列表或指定歌单。
## 由代码动态构建 UI，避免为一次性弹层额外维护场景文件。

const KIND_FAVORITE := "favorite"
const KIND_QUEUE := "queue"
const KIND_PLAYLIST := "playlist"
const KIND_CANCEL := ""

const TEXT_COLOR := Color(0.968627, 0.968627, 0.972549, 1)
const MUTED_COLOR := Color(0.643137, 0.65098, 0.690196, 1)
const SURFACE_COLOR := Color(0.172549, 0.172549, 0.192157, 1)
const ITEM_COLOR := Color(0.239216, 0.239216, 0.262745, 1)
const ITEM_PRESSED_COLOR := Color(0.317647, 0.317647, 0.345098, 1)

signal target_chosen(kind: String, playlist_index: int)

var _playlist_controller
var _title_label: Label
var _items_box: VBoxContainer
var _is_built := false


func setup(playlist_controller) -> void:
	if _is_built:
		return
	_is_built = true
	_playlist_controller = playlist_controller
	_build()
	visible = false


func _build() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE

	var scrim := ColorRect.new()
	scrim.color = Color(0, 0, 0, 0.6)
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.mouse_filter = Control.MOUSE_FILTER_STOP
	scrim.gui_input.connect(_on_scrim_gui_input)
	add_child(scrim)

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	center.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(center)

	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(340, 0)
	var panel_style := StyleBoxFlat.new()
	panel_style.bg_color = SURFACE_COLOR
	panel_style.set_corner_radius_all(18)
	panel_style.set_content_margin_all(18)
	panel.add_theme_stylebox_override("panel", panel_style)
	center.add_child(panel)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	panel.add_child(box)

	_title_label = Label.new()
	_title_label.add_theme_color_override("font_color", TEXT_COLOR)
	_title_label.add_theme_font_size_override("font_size", 17)
	box.add_child(_title_label)

	_items_box = VBoxContainer.new()
	_items_box.add_theme_constant_override("separation", 6)
	box.add_child(_items_box)


## 打开面板并按当前歌单列表重建目标按钮。
func show_panel(selected_count: int) -> void:
	if not _is_built:
		return
	_title_label.text = "已选 %d 首，加入：" % selected_count
	for child in _items_box.get_children():
		_items_box.remove_child(child)
		child.queue_free()

	_add_item("加入我喜欢", KIND_FAVORITE, -1)
	_add_item("加入播放列表", KIND_QUEUE, -1)

	var savable_playlists: Array = []
	if _playlist_controller != null:
		savable_playlists = _playlist_controller.get_savable_playlists()
	for entry in savable_playlists:
		var title := str(entry.get("title", ""))
		if title.is_empty():
			title = "未命名歌单"
		_add_item("加入歌单：%s" % title, KIND_PLAYLIST, int(entry.get("index", -1)), true)

	_add_item("取消", KIND_CANCEL, -1, false, MUTED_COLOR)
	visible = true


func hide_panel() -> void:
	visible = false


func is_open() -> bool:
	return visible


func _add_item(
	text: String,
	kind: String,
	playlist_index: int,
	muted: bool = false,
	override_color: Color = Color(0, 0, 0, 0)
) -> void:
	var button := Button.new()
	button.text = text
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.custom_minimum_size = Vector2(0, 46)
	button.focus_mode = Control.FOCUS_NONE
	var font_color := override_color if override_color.a > 0.0 else TEXT_COLOR
	if muted:
		font_color = MUTED_COLOR
	button.add_theme_color_override("font_color", font_color)
	button.add_theme_color_override("font_hover_color", font_color)
	button.add_theme_color_override("font_pressed_color", font_color)

	var normal_style := StyleBoxFlat.new()
	normal_style.bg_color = ITEM_COLOR
	normal_style.set_corner_radius_all(12)
	normal_style.set_content_margin_all(10)
	button.add_theme_stylebox_override("normal", normal_style)

	var pressed_style := StyleBoxFlat.new()
	pressed_style.bg_color = ITEM_PRESSED_COLOR
	pressed_style.set_corner_radius_all(12)
	pressed_style.set_content_margin_all(10)
	button.add_theme_stylebox_override("pressed", pressed_style)
	button.add_theme_stylebox_override("hover", pressed_style)

	button.pressed.connect(_on_item_pressed.bind(kind, playlist_index))
	_items_box.add_child(button)


func _on_item_pressed(kind: String, playlist_index: int) -> void:
	hide_panel()
	if kind == KIND_CANCEL:
		return
	target_chosen.emit(kind, playlist_index)


func _on_scrim_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mouse_button := event as InputEventMouseButton
		if mouse_button.button_index == MOUSE_BUTTON_LEFT and mouse_button.pressed:
			hide_panel()
	elif event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			hide_panel()
