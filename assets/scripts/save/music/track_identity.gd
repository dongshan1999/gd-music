class_name TrackIdentity
extends RefCounted

## 判重键的形状：`<歌手>|<歌名>`，两边都经过 normalize_text()。
## 用途：判断两个来源（B 站、其他插件、本地文件）拿到的是不是同一首歌。
## 注意：这里只做「字面归一化」，不做语义判断——名字里带 (Live)、(伴奏) 的会被当成不同版本。

const KEY_SEPARATOR := "|"
## 只有歌名或只有歌手时加前缀，否则「歌名叫晴天」和「歌手叫晴天」会撞成同一个键。
const TITLE_ONLY_PREFIX := "t:"
const ARTIST_ONLY_PREFIX := "a:"
const MAX_TEXT_LENGTH := 120

static var _noise_regex: RegEx

## 把文本压成可比较的形状：全角转半角、小写、去掉空白与标点符号。
static func normalize_text(text: String) -> String:
	var source := text.strip_edges()
	if source.is_empty():
		return ""
	var normalized := _to_half_width(source).to_lower()
	var noise_regex := _get_noise_regex()
	if noise_regex != null:
		normalized = noise_regex.sub(normalized, "", true)
	if normalized.length() > MAX_TEXT_LENGTH:
		normalized = normalized.substr(0, MAX_TEXT_LENGTH)
	return normalized

## 生成判重键。歌名或歌手缺一个时退化成带前缀的单字段结果，避免两类信息撞键。
static func build_key(title: String, artist: String) -> String:
	var title_key := normalize_text(title)
	var artist_key := normalize_text(artist)
	if artist_key.is_empty():
		return "" if title_key.is_empty() else "%s%s" % [TITLE_ONLY_PREFIX, title_key]
	if title_key.is_empty():
		return "%s%s" % [ARTIST_ONLY_PREFIX, artist_key]
	return "%s%s%s" % [artist_key, KEY_SEPARATOR, title_key]

## 两组歌名/歌手是否指向同一首歌。
static func same_track(left_title: String, left_artist: String, right_title: String, right_artist: String) -> bool:
	var left_key := build_key(left_title, left_artist)
	if left_key.is_empty():
		return false
	return left_key == build_key(right_title, right_artist)

static func _get_noise_regex() -> RegEx:
	if _noise_regex != null and _noise_regex.is_valid():
		return _noise_regex
	_noise_regex = RegEx.create_from_string("[\\s\\p{P}\\p{S}]+")
	return _noise_regex if _noise_regex.is_valid() else null

## 全角字符（ＦＦ０１–ＦＦ５Ｅ）和全角空格转半角，避免同一个名字因为输入法差异判不出来。
static func _to_half_width(text: String) -> String:
	var result := ""
	for index in text.length():
		var code := text.unicode_at(index)
		if code == 0x3000:
			result += " "
		elif code >= 0xFF01 and code <= 0xFF5E:
			result += String.chr(code - 0xFEE0)
		else:
			result += text[index]
	return result
