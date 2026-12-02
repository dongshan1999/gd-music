class_name TrackData
extends "res://dx/runtime/scripts/serializer/json_object.gd"

var id: String = ""
var title: String = ""
var artist: String = ""
var subtitle: String = ""
var file_path: String = ""
var lyric_path: String = ""
var duration: int = 1
var preview_start: int = 0
var mark: String = ""
var source: String = ""
var plugin_id: String = ""
## 判重键：`<歌手>|<歌名>` 的归一化结果，用来判断不同来源是不是同一首歌。
## 由 normalize() 自动维护，不要手工改。
var identity_key: String = ""
var plugin_data: Dictionary = {}

func normalize() -> void:
	id = id.strip_edges()
	title = title.strip_edges()
	artist = artist.strip_edges()
	subtitle = subtitle.strip_edges()
	file_path = file_path.strip_edges()
	lyric_path = lyric_path.strip_edges()
	if id.is_empty():
		id = make_local_id(file_path) if not file_path.is_empty() else make_generated_id()
	duration = maxi(1, duration)
	preview_start = clampi(maxi(0, preview_start), 0, duration)
	mark = mark.strip_edges()
	source = source.strip_edges()
	plugin_id = plugin_id.strip_edges()
	identity_key = TrackIdentity.build_key(get_display_title(), get_display_artist())

## 搜索结果标题常带「1. 」这类序号前缀，展示时去掉，不写回存档。
static var _order_prefix_regex: RegEx

func get_display_title() -> String:
	var text := title.strip_edges()
	if text.is_empty():
		if file_path.is_empty():
			return ""
		return file_path.get_file().get_basename()
	if _order_prefix_regex == null:
		_order_prefix_regex = RegEx.create_from_string("^\\s*\\d{1,3}\\s*[.、．]\\s*")
	var result := _order_prefix_regex.search(text)
	if result == null:
		return text
	var stripped := text.substr(result.get_end()).strip_edges()
	return stripped if not stripped.is_empty() else text

static func make_local_id(path: String) -> String:
	var normalized_path := path.strip_edges().replace("\\", "/")
	if normalized_path.is_empty():
		return ""
	return "local:%s" % normalized_path.sha256_text()

static func make_generated_id() -> String:
	return "track:%d:%d:%d" % [
		Time.get_unix_time_from_system(),
		Time.get_ticks_usec(),
		randi()
	]

## 展示用歌手名：artist 优先，缺失时退回 subtitle（插件结果里常把专辑/UP 主放在这儿）。
func get_display_artist() -> String:
	var artist_text := artist.strip_edges()
	if not artist_text.is_empty():
		return artist_text
	return subtitle.strip_edges()

## 单行展示用标题：「歌名 - 歌手」。没有歌手时只返回歌名。
func get_display_name() -> String:
	var title_text := get_display_title()
	var artist_text := get_display_artist()
	if artist_text.is_empty() or artist_text == title_text:
		return title_text
	return "%s - %s" % [title_text, artist_text]
