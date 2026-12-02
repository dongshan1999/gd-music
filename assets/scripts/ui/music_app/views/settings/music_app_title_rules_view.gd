class_name MusicAppTitleRulesView
extends "res://assets/scripts/ui/music_app/music_app_page.gd"

## 标题解析规则页：管理玩家自己写的正则规则。

const TrackEditControllerScript := preload("res://assets/scripts/ui/music_app/controllers/music_app_track_edit_controller.gd")
const FIELD_LABELS := {
	"title": "歌名",
	"artist": "歌手",
	"subtitle": "副标题",
}

var _controller: MusicAppShowcaseController
var _edit_controller
var _is_bound := false
var _rules: Array[TitleParseRule] = []
var _editing_id := ""

@onready var back_button: Button = %TitleRulesBackButton
@onready var title_label: Label = $Margin/RootVBox/TopRow/TitleLabel
@onready var rules_list: VBoxContainer = %RulesList
@onready var restore_default_button: Button = %RestoreDefaultRulesButton
@onready var add_rule_button: Button = %AddRuleButton
@onready var editor_section: PanelContainer = %EditorSection
@onready var editor_title_label: Label = %EditorTitleLabel
@onready var editor_name_input: LineEdit = %EditorNameInput
@onready var editor_regex_input: TextEdit = %EditorRegexInput
@onready var editor_clean_input: TextEdit = %EditorCleanInput
@onready var editor_map_input: TextEdit = %EditorMapInput
@onready var editor_enabled_check: CheckBox = %EditorEnabledCheck
@onready var editor_priority_spin: SpinBox = %EditorPrioritySpin
@onready var editor_hint_label: Label = %EditorHintLabel
@onready var editor_save_button: Button = %EditorSaveButton
@onready var editor_cancel_button: Button = %EditorCancelButton
@onready var test_input: LineEdit = %TestInput
@onready var test_button: Button = %TestButton
@onready var test_result_label: Label = %TestResultLabel

func setup(controller: MusicAppShowcaseController) -> void:
	_controller = controller
	_edit_controller = TrackEditControllerScript.new(controller)
	bind()
	refresh()

func on_popup_shown() -> void:
	refresh()

func bind() -> void:
	if _is_bound:
		return
	_is_bound = true

	back_button.pressed.connect(close_popup)
	restore_default_button.pressed.connect(_on_restore_defaults_pressed)
	add_rule_button.pressed.connect(_on_add_rule_pressed)
	editor_save_button.pressed.connect(_on_editor_save_pressed)
	editor_cancel_button.pressed.connect(_close_editor)
	test_button.pressed.connect(_on_test_pressed)
	test_input.text_submitted.connect(_on_test_submitted)
	title_label.text = "标题解析规则"

func refresh() -> void:
	if _edit_controller == null:
		return
	_refresh_rules()

# ---------------------------------------------------------------- 歌手名单

func _refresh_rules() -> void:
	for child in rules_list.get_children():
		rules_list.remove_child(child)
		child.queue_free()
	_rules = _edit_controller.get_parse_rules()
	if _rules.is_empty():
		var empty_label := Label.new()
		empty_label.text = "还没有规则，点「恢复默认」添加两条内置规则。"
		empty_label.add_theme_font_size_override("font_size", 13)
		empty_label.add_theme_color_override("font_color", Color(0.5, 0.5, 0.54, 1))
		rules_list.add_child(empty_label)
		return
	for rule in _rules:
		rules_list.add_child(_build_rule_row(rule))

func _build_rule_row(rule: TitleParseRule) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)

	var enabled_check := CheckBox.new()
	enabled_check.button_pressed = rule.enabled
	enabled_check.tooltip_text = "启用这条规则"
	enabled_check.toggled.connect(_on_rule_toggled.bind(rule.id))
	row.add_child(enabled_check)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override("separation", 2)

	var name_label := Label.new()
	name_label.text = rule.name if not rule.name.is_empty() else rule.id
	name_label.add_theme_font_size_override("font_size", 15)
	name_label.add_theme_color_override("font_color", Color(0.92, 0.92, 0.94, 1) if rule.enabled else Color(0.5, 0.5, 0.54, 1))
	info.add_child(name_label)

	var regex_label := Label.new()
	regex_label.text = rule.regex
	regex_label.add_theme_font_size_override("font_size", 11)
	regex_label.add_theme_color_override("font_color", Color(0.55, 0.55, 0.6, 1))
	regex_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info.add_child(regex_label)
	row.add_child(info)

	var edit_button := Button.new()
	edit_button.text = "编辑"
	edit_button.custom_minimum_size = Vector2(52, 32)
	edit_button.pressed.connect(_on_edit_rule_pressed.bind(rule))
	row.add_child(edit_button)

	var delete_button := Button.new()
	delete_button.text = "删除"
	delete_button.custom_minimum_size = Vector2(52, 32)
	delete_button.pressed.connect(_on_delete_rule_pressed.bind(rule))
	row.add_child(delete_button)

	return row

func _on_rule_toggled(pressed: bool, rule_id: String) -> void:
	for index in _rules.size():
		if _rules[index].id != rule_id:
			continue
		_rules[index].enabled = pressed
		_edit_controller.save_parse_rules(_rules)
		_refresh_rules()
		return

func _on_add_rule_pressed() -> void:
	_editing_id = ""
	_fill_editor(_make_blank_rule())
	editor_title_label.text = "新增规则"
	editor_hint_label.text = ""
	editor_section.visible = true

func _on_edit_rule_pressed(rule: TitleParseRule) -> void:
	_editing_id = rule.id
	_fill_editor(rule)
	editor_title_label.text = "编辑规则"
	editor_hint_label.text = ""
	editor_section.visible = true

func _on_delete_rule_pressed(rule: TitleParseRule) -> void:
	var display_name := rule.name if not rule.name.is_empty() else rule.id
	var popup = _controller.show_popup(DX_PopupRegistry.COMMON_DIALOG) if _controller != null else null
	if popup is CommonDialogPopup:
		(popup as CommonDialogPopup).show_confirm(
			"删除规则",
			"确定删除「%s」吗？内置规则可以用「恢复默认」找回来。" % display_name,
			_on_delete_rule_confirmed.bind(rule.id),
			Callable(),
			"删除",
			"取消"
		)
		return
	_on_delete_rule_confirmed(rule.id)

func _on_delete_rule_confirmed(rule_id: String) -> void:
	var remaining: Array[TitleParseRule] = []
	for rule in _rules:
		if rule.id != rule_id:
			remaining.append(rule)
	_edit_controller.save_parse_rules(remaining)
	if _editing_id == rule_id:
		_close_editor()
	_refresh_rules()

func _on_restore_defaults_pressed() -> void:
	_edit_controller.reset_parse_rules()
	_close_editor()
	_refresh_rules()
	_edit_controller.show_toast("已恢复默认规则")

# ---------------------------------------------------------------- 编辑表单

func _make_blank_rule() -> TitleParseRule:
	var rule := TitleParseRule.new()
	rule.id = TitleParseRule.make_generated_id()
	rule.name = "自定义规则"
	rule.regex = "^(?<artist>{{ARTISTS}})\\s*[-—–]\\s*(?<title>.+)$"
	rule.clean = ["^\\s*\\d{1,3}\\s*[.、．]\\s*"]
	rule.map = {"artist": "artist", "title": "title"}
	return rule

func _fill_editor(rule: TitleParseRule) -> void:
	editor_name_input.text = rule.name
	editor_regex_input.text = rule.regex
	editor_clean_input.text = "\n".join(rule.clean)
	editor_map_input.text = JSON.stringify(rule.map, "  ")
	editor_enabled_check.button_pressed = rule.enabled
	editor_priority_spin.set_value_no_signal(float(rule.priority))

func _close_editor() -> void:
	_editing_id = ""
	editor_section.visible = false
	editor_hint_label.text = ""

func _on_editor_save_pressed() -> void:
	var rule := TitleParseRule.new()
	if _editing_id.is_empty():
		rule.id = TitleParseRule.make_generated_id()
	else:
		rule.id = _editing_id
	rule.name = editor_name_input.text.strip_edges()
	rule.regex = editor_regex_input.text.strip_edges()
	rule.clean = _split_lines(editor_clean_input.text)
	rule.map = _parse_map_text(editor_map_input.text)
	rule.enabled = editor_enabled_check.button_pressed
	rule.priority = int(editor_priority_spin.value)
	rule.normalize()

	if rule.map.is_empty():
		editor_hint_label.text = "字段映射为空或格式不对，至少写一条「捕获组名 -> 字段」，例如 {\"title\": \"title\"}。"
		return
	var validation: Dictionary = _edit_controller.validate_rule(rule)
	if not bool(validation.get("ok", false)):
		editor_hint_label.text = str(validation.get("error", "规则不合法。"))
		return
	editor_hint_label.text = ""

	_upsert_rule(rule)
	_edit_controller.save_parse_rules(_rules)
	_refresh_rules()
	_close_editor()
	var warning := str(validation.get("warning", ""))
	if not warning.is_empty():
		_edit_controller.show_toast(warning)
	else:
		_edit_controller.show_toast("规则已保存")

func _upsert_rule(rule: TitleParseRule) -> void:
	for index in _rules.size():
		if _rules[index].id == rule.id:
			_rules[index] = rule
			return
	_rules.append(rule)

func _split_lines(text: String) -> Array[String]:
	var lines: Array[String] = []
	for line in text.split("\n"):
		var trimmed := line.strip_edges()
		if trimmed.is_empty():
			continue
		lines.append(trimmed)
	return lines

func _parse_map_text(text: String) -> Dictionary:
	var result: Dictionary = {}
	var trimmed := text.strip_edges()
	if trimmed.is_empty():
		return result
	var parsed = JSON.parse_string(trimmed)
	if not (parsed is Dictionary):
		return result
	for key in parsed.keys():
		var field_name := str(parsed[key]).strip_edges()
		if TitleParseRule.SUPPORTED_FIELDS.has(field_name):
			result[str(key).strip_edges()] = field_name
	return result

# ---------------------------------------------------------------- 测试

func _on_test_submitted(_text: String) -> void:
	_on_test_pressed()

func _on_test_pressed() -> void:
	var text := test_input.text.strip_edges()
	if text.is_empty():
		test_result_label.text = "先输入一个标题。"
		return
	var previews: Array[Dictionary] = _edit_controller.preview_parse(text)
	if previews.is_empty():
		test_result_label.text = "没有可用的规则。"
		return
	var lines: Array[String] = []
	for preview in previews:
		var rule_name := str(preview.get("rule_name", ""))
		var error := str(preview.get("error", ""))
		if not error.is_empty():
			lines.append("%s：%s" % [rule_name, error])
			continue
		if not bool(preview.get("matched", false)):
			lines.append("%s：不匹配" % rule_name)
			continue
		var fields: Dictionary = preview.get("fields", {})
		var parts: Array[String] = []
		for field_name in fields.keys():
			var label := str(FIELD_LABELS.get(str(field_name), str(field_name)))
			parts.append("%s = %s" % [label, str(fields[field_name])])
		lines.append("%s：命中 %s" % [rule_name, "，".join(parts)])
	test_result_label.text = "\n".join(lines)
