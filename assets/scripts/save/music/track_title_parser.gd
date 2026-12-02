class_name TrackTitleParser
extends RefCounted

## 标题解析执行器：按规则依次「清洗 → 正则匹配 → 命名组映射字段」。
## 这里没有任何业务判断，只做 RegEx.search 与 get_string。

const REGEX_CACHE_LIMIT := 64

static var _regex_cache: Dictionary = {}

## 解析一段标题文本。
## 传多条规则时按「优先级降序 + 列表顺序」取第一条命中的；所以「歌手 - 歌名」和
## 「歌名 - 歌手」这种互斥方向，界面上必须让玩家只挑一条，不能靠全量列表猜。
## 返回 {"ok": bool, "fields": {"title"/"artist"/"subtitle": String}, "rule_id": String, "rule_name": String, "error": String}
static func parse(text: String, rules: Array) -> Dictionary:
	var subject := text.strip_edges()
	if subject.is_empty():
		return _failure("标题为空，无法解析。")

	var ordered_rules := _order_rules(rules)
	if ordered_rules.is_empty():
		return _failure("没有可用的解析规则。")

	for rule in ordered_rules:
		if rule == null or not rule.is_usable():
			continue
		var fields := _apply_rule(rule, subject)
		if fields.is_empty():
			continue
		return {
			"ok": true,
			"fields": fields,
			"rule_id": rule.id,
			"rule_name": rule.name,
			"error": ""
		}
	return _failure("没有规则匹配这条标题。")

## 校验一条规则的写法，供设置界面保存前拦住明显错误。
## 返回 {"ok": bool, "error": String, "warning": String}
static func validate_rule(rule: TitleParseRule) -> Dictionary:
	if rule == null:
		return {"ok": false, "error": "规则为空。", "warning": ""}
	var pattern := str(rule.regex).strip_edges()
	if pattern.is_empty():
		return {"ok": false, "error": "正则不能为空。", "warning": ""}
	if rule.map.is_empty():
		return {"ok": false, "error": "至少要把一个捕获组映射到字段。", "warning": ""}
	if _compile(pattern) == null:
		return {"ok": false, "error": "正则无效：%s" % pattern, "warning": ""}

	var warning := ""
	## 这里只提示「写了捕获组但没映射」这种常见笔误，不替玩家判断方向。
	for group_name in _capture_group_names(pattern):
		if not rule.map.has(group_name):
			warning = "捕获组 %s 没有映射到字段，会被忽略。" % group_name
			break
	return {"ok": true, "error": "", "warning": warning}

## 依次执行清洗正则（全部替换为空）。
static func apply_clean(text: String, clean_patterns: Array) -> String:
	var result := text
	for raw_pattern in clean_patterns:
		var pattern := str(raw_pattern).strip_edges()
		if pattern.is_empty():
			continue
		var regex := _compile(pattern)
		if regex == null:
			continue
		result = regex.sub(result, "", true)
	return result.strip_edges()

## 解析并把结果写回一条 TrackData，返回 parse() 的字典。
static func apply_to_track(track: TrackData, rules: Array) -> Dictionary:
	if track == null:
		return _failure("曲目为空。")
	var result := parse(track.title, rules)
	if not bool(result.get("ok", false)):
		return result

	var fields: Dictionary = result.get("fields", {})
	if fields.has(TitleParseRule.FIELD_TITLE):
		track.title = str(fields[TitleParseRule.FIELD_TITLE]).strip_edges()
	if fields.has(TitleParseRule.FIELD_ARTIST):
		track.artist = str(fields[TitleParseRule.FIELD_ARTIST]).strip_edges()
	if fields.has(TitleParseRule.FIELD_SUBTITLE):
		track.subtitle = str(fields[TitleParseRule.FIELD_SUBTITLE]).strip_edges()
	track.normalize()
	return result

## 批量解析，不直接写存档，调用方决定何时 save。
## 返回 {"ok": true, "matched": int, "skipped": int, "details": Array[Dictionary]}
static func apply_to_tracks(tracks: Array, rules: Array) -> Dictionary:
	var matched := 0
	var skipped := 0
	var details: Array[Dictionary] = []
	for raw_track in tracks:
		if not (raw_track is TrackData):
			continue
		var track: TrackData = raw_track
		var before_title := track.title
		var before_artist := track.artist
		var result := apply_to_track(track, rules)
		var changed := track.title != before_title or track.artist != before_artist
		if bool(result.get("ok", false)):
			matched += 1
		else:
			skipped += 1
		details.append(
			{
				"track_id": track.id,
				"before_title": before_title,
				"before_artist": before_artist,
				"after_title": track.title,
				"after_artist": track.artist,
				"changed": changed,
				"rule_id": str(result.get("rule_id", "")),
				"ok": bool(result.get("ok", false))
			}
		)
	return {"ok": true, "matched": matched, "skipped": skipped, "details": details}

## 给设置界面用：拿一条样例文本把所有规则跑一遍，返回每条规则的结果预览。
static func preview_rules(text: String, rules: Array) -> Array[Dictionary]:
	var previews: Array[Dictionary] = []
	for rule in _order_rules(rules):
		if rule == null:
			continue
		var item := {
			"rule_id": rule.id,
			"rule_name": rule.name,
			"enabled": rule.enabled,
			"matched": false,
			"fields": {},
			"error": ""
		}
		if not rule.is_usable():
			item["error"] = "规则已停用或缺字段。"
			previews.append(item)
			continue
		var fields := _apply_rule(rule, text.strip_edges())
		item["matched"] = not fields.is_empty()
		item["fields"] = fields
		previews.append(item)
	return previews

## 优先级高的先试，同优先级保持列表顺序（稳定排序）。
static func _order_rules(rules: Array) -> Array:
	var ordered: Array = []
	for index in rules.size():
		var rule = rules[index]
		if rule == null:
			continue
		ordered.append({"index": index, "rule": rule, "priority": rule.priority})
	ordered.sort_custom(
		func(left: Dictionary, right: Dictionary) -> bool:
			if int(left["priority"]) != int(right["priority"]):
				return int(left["priority"]) > int(right["priority"])
			return int(left["index"]) < int(right["index"])
	)
	var result: Array = []
	for entry in ordered:
		result.append(entry["rule"])
	return result

static func _apply_rule(rule: TitleParseRule, subject: String) -> Dictionary:
	if subject.is_empty():
		return {}

	var cleaned := apply_clean(subject, rule.clean)
	if cleaned.is_empty():
		return {}

	var regex := _compile(rule.regex)
	if regex == null:
		return {}

	var found := regex.search(cleaned)
	if found == null:
		return {}

	var fields: Dictionary = {}
	for raw_group_name in rule.map.keys():
		var group_name := str(raw_group_name).strip_edges()
		var target_field := str(rule.map.get(raw_group_name, "")).strip_edges()
		if group_name.is_empty() or not TitleParseRule.SUPPORTED_FIELDS.has(target_field):
			continue
		var value := found.get_string(group_name).strip_edges()
		if value.is_empty():
			continue
		fields[target_field] = value
	return fields

## 规则里出现的命名捕获组名，用来提示「写了但没映射」。
static func _capture_group_names(pattern: String) -> Array[String]:
	var names: Array[String] = []
	var regex := RegEx.create_from_string("\\(\\?<([A-Za-z_][A-Za-z0-9_]*)>")
	if regex == null or not regex.is_valid():
		return names
	for found in regex.search_all(pattern):
		var group_name := found.get_string(1).strip_edges()
		if not group_name.is_empty() and not names.has(group_name):
			names.append(group_name)
	return names

static func _compile(pattern: String) -> RegEx:
	## 用 has() 判缓存，因为无效正则被缓存成 null 也是有效结果。
	if _regex_cache.has(pattern):
		return _regex_cache[pattern]
	if _regex_cache.size() >= REGEX_CACHE_LIMIT:
		_regex_cache.clear()
	var regex := RegEx.create_from_string(pattern)
	if regex == null or not regex.is_valid():
		## 无效正则也缓存成 null，避免每次刷新都刷屏报错。
		_regex_cache[pattern] = null
		return null
	_regex_cache[pattern] = regex
	return regex

static func _failure(message: String) -> Dictionary:
	return {"ok": false, "fields": {}, "rule_id": "", "rule_name": "", "error": message}
