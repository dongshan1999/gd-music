class_name TitleParseRule
extends RefCounted

## 一条「标题解析规则」：玩家自己写的纯正则，代码只负责执行它。
##
## 正则里的命名捕获组通过 map 映射到 TrackData 字段，例如：
##   regex = "^(?<artist>.+?)\\s*[-—–]\\s*(?<title>.+)$"
##   map   = { "artist": "artist", "title": "title" }
##
## 代码里没有任何「先判断哪边是歌手」的业务逻辑：方向完全由正则决定，
## 解析时由玩家在选择器里挑一条规则，程序不猜。

const FIELD_TITLE := "title"
const FIELD_ARTIST := "artist"
const FIELD_SUBTITLE := "subtitle"
const SUPPORTED_FIELDS: Array[String] = [FIELD_TITLE, FIELD_ARTIST, FIELD_SUBTITLE]

const DEFAULT_PRIORITY := 50
const MIN_PRIORITY := 0
const MAX_PRIORITY := 100

## 默认规则里用的分隔符：半角连字符、全角破折号、en dash。
const SEPARATOR_PATTERN := "[\\s]*[-—–][\\s]*"

var id: String = ""
var name: String = ""
var enabled: bool = true
## 数字越大越先尝试；同优先级按列表顺序。
var priority: int = DEFAULT_PRIORITY
## 匹配前依次执行的清洗正则（例如去掉「042.」这类序号前缀）。
var clean: Array[String] = []
## 玩家写的正则，用命名捕获组标记字段。
var regex: String = ""
## 捕获组名 -> TrackData 字段名（title / artist / subtitle）。
var map: Dictionary = {}

func normalize() -> void:
	id = id.strip_edges()
	name = name.strip_edges()
	regex = regex.strip_edges()
	if id.is_empty():
		id = make_generated_id()
	if name.is_empty():
		name = regex if regex.length() <= 24 else "%s…" % regex.substr(0, 24)

	priority = clampi(priority, MIN_PRIORITY, MAX_PRIORITY)

	var normalized_clean: Array[String] = []
	for raw_clean in clean:
		var clean_pattern := str(raw_clean).strip_edges()
		if clean_pattern.is_empty() or normalized_clean.has(clean_pattern):
			continue
		normalized_clean.append(clean_pattern)
	clean = normalized_clean

	var normalized_map: Dictionary = {}
	for raw_group_name in map.keys():
		var group_name := str(raw_group_name).strip_edges()
		var target_field := str(map.get(raw_group_name, "")).strip_edges()
		if group_name.is_empty() or not SUPPORTED_FIELDS.has(target_field):
			continue
		normalized_map[group_name] = target_field
	map = normalized_map

## 规则是否至少映射了一个字段，否则命中也没有意义。
func is_usable() -> bool:
	return enabled and is_structurally_valid()

## 结构是否合法（不含 enabled 开关）：停用的规则也要留在存档里。
func is_structurally_valid() -> bool:
	return not regex.is_empty() and not map.is_empty()

func to_dict() -> Dictionary:
	return {
		"id": id,
		"name": name,
		"enabled": enabled,
		"priority": priority,
		"clean": clean.duplicate(),
		"regex": regex,
		"map": map.duplicate()
	}

static func from_dict(source: Dictionary) -> TitleParseRule:
	var rule := TitleParseRule.new()
	rule.id = str(source.get("id", ""))
	rule.name = str(source.get("name", ""))
	rule.enabled = bool(source.get("enabled", true))
	rule.priority = int(source.get("priority", DEFAULT_PRIORITY))
	rule.regex = str(source.get("regex", ""))

	var raw_clean = source.get("clean", [])
	if raw_clean is Array:
		for raw_pattern in raw_clean:
			rule.clean.append(str(raw_pattern))

	var raw_map = source.get("map", {})
	if raw_map is Dictionary:
		rule.map = raw_map.duplicate()

	rule.normalize()
	return rule

static func make_generated_id() -> String:
	return "rule:%d:%d" % [Time.get_unix_time_from_system(), randi()]

## 从存档里的 Array[Dictionary] 还原，非法项丢弃。
static func from_dict_list(raw_rules: Array) -> Array[TitleParseRule]:
	var rules: Array[TitleParseRule] = []
	var seen_ids: Dictionary = {}
	for raw_rule in raw_rules:
		if not (raw_rule is Dictionary):
			continue
		var rule := from_dict(raw_rule)
		if rule.id.is_empty() or seen_ids.has(rule.id):
			continue
		seen_ids[rule.id] = true
		rules.append(rule)
	return rules

static func to_dict_list(rules: Array) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for raw_rule in rules:
		if raw_rule is TitleParseRule:
			result.append(raw_rule.to_dict())
		elif raw_rule is Dictionary:
			result.append(raw_rule.duplicate(true))
	return result

## 内置默认规则：常见标题写法各一条，玩家在选择器里挑中哪条就按哪条拆，不自动猜。
static func make_default_rules() -> Array[TitleParseRule]:
	var rules: Array[TitleParseRule] = []
	## 常见写法各一条，玩家在选择器里挑中哪条就按哪条拆，不自动猜。
	rules.append(
		_make_default(
			"builtin:artist-dash",
			"歌手 - 歌名",
			"^(?<artist>.+?)%s(?<title>.+)$" % SEPARATOR_PATTERN
		)
	)
	rules.append(
		_make_default(
			"builtin:title-dash",
			"歌名 - 歌手",
			"^(?<title>.+?)%s(?<artist>.+)$" % SEPARATOR_PATTERN
		)
	)
	rules.append(
		_make_default(
			"builtin:artist-bracket",
			"【歌手】歌名",
			"^[\\[【](?<artist>.+?)[\\]】]\\s*(?<title>.+)$"
		)
	)
	rules.append(
		_make_default(
			"builtin:artist-title",
			"歌手《歌名》",
			"^(?<artist>.+?)《(?<title>.+?)》\\s*$"
		)
	)
	rules.append(
		_make_default(
			"builtin:title-paren",
			"歌名（歌手）",
			"^(?<title>.+?)\\s*[（(](?<artist>[^）)]+)[）)]\\s*$"
		)
	)
	rules.append(
		_make_default(
			"builtin:artist-colon",
			"歌手：歌名",
			"^(?<artist>[^：:]+)[：:]\\s*(?<title>.+)$"
		)
	)
	return rules

static func _make_default(rule_id: String, rule_name: String, rule_regex: String, rule_priority: int = DEFAULT_PRIORITY) -> TitleParseRule:
	var rule := TitleParseRule.new()
	rule.id = rule_id
	rule.name = rule_name
	rule.regex = rule_regex
	rule.priority = rule_priority
	rule.map = {"artist": FIELD_ARTIST, "title": FIELD_TITLE}
	## 默认把「042.」「01 -」这类序号前缀洗掉，玩家可以在界面上改。
	rule.clean = ["^\\s*\\d{1,3}\\s*[.、．\\-—–_]\\s*"]
	rule.normalize()
	return rule

## 规则是否全部来自内置默认集（用于跟随版本升级内置规则）。
static func are_builtin_only(rules: Array) -> bool:
	if rules.is_empty():
		return false
	for rule in rules:
		if not (rule is TitleParseRule):
			return false
		if not str(rule.id).begins_with("builtin:"):
			return false
	return true
