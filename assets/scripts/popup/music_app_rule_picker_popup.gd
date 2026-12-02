class_name MusicAppRulePickerPopup
extends "res://assets/scripts/ui/music_app/music_app_page.gd"

## 规则选择弹窗：列出当前可用的标题解析规则，玩家选哪条就用哪条。
## 打开方式：show_popup(MusicAppPopupIds.RULE_PICKER) 之后调 open_for(...)。

const TrackEditControllerScript := preload(
	"res://assets/scripts/ui/music_app/controllers/music_app_track_edit_controller.gd"
)

@onready var header_label: Label = %RulePickerHeaderLabel
@onready var hint_label: Label = %RulePickerHintLabel
@onready var rule_list: VBoxContainer = %RulePickerList
@onready var cancel_button: Button = %RulePickerCancelButton

var _controller
var _edit_controller
var _is_bound := false
var _rules: Array[TitleParseRule] = []
var _sample_text := ""
var _on_selected: Callable

func setup(controller) -> void:
	_controller = controller
	_edit_controller = TrackEditControllerScript.new(controller)
	bind()

func bind() -> void:
	if _is_bound:
		return
	_is_bound = true
	cancel_button.pressed.connect(close_popup)

## 打开时指定候选规则、用来预览的样本标题、以及选中后的回调（回调参数是 TitleParseRule）。
func open_for(rules: Array, sample_text: String, on_selected: Callable) -> void:
	_rules = []
	for raw_rule in rules:
		if raw_rule is TitleParseRule:
			_rules.append(raw_rule)
	_sample_text = sample_text.strip_edges()
	_on_selected = on_selected
	header_label.text = "选择规则"
	if _sample_text.is_empty():
		hint_label.text = "选一条规则，用它把标题拆成「歌名 - 歌手」。"
	else:
		hint_label.text = "选一条规则处理「%s」。" % _sample_text
	_rebuild()

func _rebuild() -> void:
	for child in rule_list.get_children():
		rule_list.remove_child(child)
		child.queue_free()

	if _rules.is_empty():
		var empty_label := Label.new()
		empty_label.text = "还没有可用规则。先去「设置 - 标题解析规则」里添加。"
		empty_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		empty_label.add_theme_color_override("font_color", Color(0.62, 0.62, 0.66, 1.0))
		empty_label.add_theme_font_size_override("font_size", 12)
		rule_list.add_child(empty_label)
		return

	for rule in _rules:
		rule_list.add_child(_build_row(rule))

func _build_row(rule: TitleParseRule) -> Control:
	var panel := PanelContainer.new()
	panel.theme_type_variation = "GroupedPanel"

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_bottom", 8)
	panel.add_child(margin)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 4)
	margin.add_child(box)

	var button := Button.new()
	button.text = rule.name
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.theme_type_variation = "SettingsRow"
	button.custom_minimum_size = Vector2(0, 40)
	button.pressed.connect(_on_rule_pressed.bind(rule))
	box.add_child(button)

	var preview := Label.new()
	preview.text = _format_preview(rule)
	preview.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	preview.add_theme_font_size_override("font_size", 11)
	preview.add_theme_color_override("font_color", Color(0.55, 0.55, 0.6, 1.0))
	box.add_child(preview)

	return panel

func _format_preview(rule: TitleParseRule) -> String:
	var lines: PackedStringArray = []
	lines.append("正则：%s" % rule.regex)
	if _sample_text.is_empty():
		return "\n".join(lines)

	var result := TrackTitleParser.parse(_sample_text, [rule])
	if not bool(result.get("ok", false)):
		lines.append("不匹配这条标题")
		return "\n".join(lines)

	var fields: Dictionary = result.get("fields", {})
	var title_text := str(fields.get(TitleParseRule.FIELD_TITLE, ""))
	var artist_text := str(fields.get(TitleParseRule.FIELD_ARTIST, ""))
	if artist_text.is_empty():
		lines.append("→ 歌名：%s（歌手没匹配到）" % title_text)
	else:
		lines.append("→ 歌名：%s　歌手：%s" % [title_text, artist_text])
	return "\n".join(lines)

func _on_rule_pressed(rule: TitleParseRule) -> void:
	var callback := _on_selected
	close_popup()
	if callback.is_valid():
		callback.call(rule)
