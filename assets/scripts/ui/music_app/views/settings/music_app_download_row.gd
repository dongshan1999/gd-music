class_name MusicAppDownloadRow
extends PanelContainer

## 下载列表行：封面块 + 标题 + 元信息（格式 / 大小 / 相对时间）+ 播放 / 删除。

signal play_pressed(track_id: String)
signal delete_pressed(track_id: String)

## 封面色板：按曲目 ID 稳定取色，让列表更像「专辑封面墙」而不是纯文字列表。
const COVER_COLORS: Array[Color] = [
	Color(0.172549, 0.196078, 0.278431),
	Color(0.239216, 0.180392, 0.250980),
	Color(0.149020, 0.223529, 0.192157),
	Color(0.235294, 0.184314, 0.145098),
	Color(0.176471, 0.184314, 0.223529),
]

@onready var cover_panel: Panel = %CoverPanel
@onready var title_label: Label = %TitleLabel
@onready var meta_label: Label = %MetaLabel
@onready var play_button: Button = %PlayButton
@onready var delete_button: Button = %DeleteButton

var _track_id := ""

## UP 主常在视频标题前加「001.」「01、」这类序号，展示时剥掉，便于阅读与比对。
static var _order_prefix_regex: RegEx = RegEx.create_from_string("^\\s*\\d{1,3}\\s*[.、．]\\s*")

func _ready() -> void:
	play_button.pressed.connect(_on_play_pressed)
	delete_button.pressed.connect(_on_delete_pressed)

func configure(record: MusicDownloadRecordData) -> void:
	_track_id = record.track_id if record != null else ""
	title_label.text = _format_title(record)
	meta_label.text = _format_meta(record)
	_apply_cover_color()

func _apply_cover_color() -> void:
	if cover_panel == null:
		return
	var palette_index := absi(_track_id.hash()) % COVER_COLORS.size()
	var base_style := cover_panel.get_theme_stylebox("panel") as StyleBoxFlat
	var style: StyleBoxFlat = base_style.duplicate() if base_style != null else StyleBoxFlat.new()
	style.bg_color = COVER_COLORS[palette_index]
	cover_panel.add_theme_stylebox_override("panel", style)

func _format_title(record: MusicDownloadRecordData) -> String:
	if record == null:
		return ""
	var title := record.title.strip_edges()
	if title.is_empty():
		title = record.get_file_name()
	return strip_order_prefix(title)

## 去掉「001.」「01、」这类标题序号前缀；留空时保留原值。清理只用于展示，不改存档。
static func strip_order_prefix(value: String) -> String:
	if _order_prefix_regex == null:
		return value
	var match_result := _order_prefix_regex.search(value)
	if match_result == null or match_result.get_start() != 0:
		return value
	var stripped := value.substr(match_result.get_end()).strip_edges()
	return stripped if not stripped.is_empty() else value

func _format_meta(record: MusicDownloadRecordData) -> String:
	if record == null:
		return ""
	var parts: Array[String] = []
	var format := record.format.strip_edges().to_upper()
	parts.append(format if not format.is_empty() else "音频")
	parts.append(record.get_size_text())
	var relative_day := _format_relative_day(record.created_at)
	if not relative_day.is_empty():
		parts.append(relative_day)
	return " · ".join(parts)

## 把下载时间压成「今天 / 昨天 / N 天前 / yyyy-MM-dd」，避免长日期挤爆副标题。
func _format_relative_day(created_at: String) -> String:
	var text := created_at.strip_edges().replace("T", " ")
	if text.length() < 10:
		return ""
	var date_text := text.substr(0, 10)
	var today_text := Time.get_date_string_from_system()
	if date_text == today_text:
		return "今天"
	var now_unix := int(Time.get_unix_time_from_system())
	if date_text == Time.get_date_string_from_unix_time(now_unix - 86400):
		return "昨天"
	var today_unix := _day_start_unix(today_text)
	var date_unix := _day_start_unix(date_text)
	if today_unix <= 0 or date_unix <= 0:
		return date_text
	var days := int(round(float(today_unix - date_unix) / 86400.0))
	if days > 1 and days <= 30:
		return "%d 天前" % days
	return date_text

func _day_start_unix(date_text: String) -> int:
	return int(Time.get_unix_time_from_datetime_string("%sT00:00:00" % date_text))

func _on_play_pressed() -> void:
	if not _track_id.is_empty():
		play_pressed.emit(_track_id)

func _on_delete_pressed() -> void:
	delete_pressed.emit(_track_id)
