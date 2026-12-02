extends Node
## 离线验证「标题解析规则」与「判重键」：纯逻辑，不依赖播放器与网络。

var _failures := PackedStringArray()


func _ready() -> void:
	# 重定向自动保存路径，测试永不写用户资料库。
	DX.save.save_path = OS.get_cache_dir().path_join("gdmusic-title-parse-test/autoload.json")
	DX.save.reset_data()
	call_deferred("_run")


func _run() -> void:
	_test_identity_key_does_not_collide()
	_test_default_rules_cover_common_shapes()
	_test_single_rule_keeps_direction()
	_test_clean_strips_order_prefix()
	_test_rejects_invalid_regex()
	_test_warns_unmapped_group()
	_test_batch_apply_counts()
	for failure in _failures:
		push_error(failure)
	print("Music app title parse tests: %s failures" % _failures.size())
	get_tree().quit(OK if _failures.is_empty() else FAILED)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures.append(message)


## 判重键：只有歌名和只有歌手不能撞成同一个键，否则会把两首无关的曲目判成重复。
func _test_identity_key_does_not_collide() -> void:
	var title_only := TrackIdentity.build_key("晴天", "")
	var artist_only := TrackIdentity.build_key("", "晴天")
	_check(not title_only.is_empty(), "只有歌名时键不能为空")
	_check(not artist_only.is_empty(), "只有歌手时键不能为空")
	_check(title_only != artist_only, "只有歌名与只有歌手的键必须不同")
	_check(TrackIdentity.build_key("", "").is_empty(), "全空时键为空")

	var base := TrackIdentity.build_key("晴天", "周杰伦")
	_check(base == TrackIdentity.build_key(" 晴天 ", " 周杰伦 "), "首尾空白要归一")
	_check(base == TrackIdentity.build_key("晴天", "周杰伦"), "同曲键要稳定")
	_check(base != TrackIdentity.build_key("晴天（Live）", "周杰伦"), "Live 版算不同曲目")
	_check(TrackIdentity.same_track("晴天", "周杰伦", "晴天", "周杰伦"), "same_track 同曲返回 true")
	_check(not TrackIdentity.same_track("晴天", "周杰伦", "安静", "周杰伦"), "same_track 异曲返回 false")


## 六条内置规则各自只吃自己那种写法，互不串味。
func _test_default_rules_cover_common_shapes() -> void:
	var rules := TitleParseRule.make_default_rules()
	_check(rules.size() == 6, "默认规则应为 6 条")

	var cases := [
		{"text": "周杰伦 - 晴天", "rule": "builtin:artist-dash", "title": "晴天", "artist": "周杰伦"},
		{"text": "晴天 - 周杰伦", "rule": "builtin:title-dash", "title": "晴天", "artist": "周杰伦"},
		{"text": "【周杰伦】晴天", "rule": "builtin:artist-bracket", "title": "晴天", "artist": "周杰伦"},
		{"text": "周杰伦《晴天》", "rule": "builtin:artist-title", "title": "晴天", "artist": "周杰伦"},
		{"text": "晴天（周杰伦）", "rule": "builtin:title-paren", "title": "晴天", "artist": "周杰伦"},
		{"text": "周杰伦：晴天", "rule": "builtin:artist-colon", "title": "晴天", "artist": "周杰伦"},
	]
	for case in cases:
		var rule := _find_rule(rules, str(case["rule"]))
		if rule == null:
			_check(false, "缺少内置规则 %s" % str(case["rule"]))
			continue
		var parsed := TrackTitleParser.parse(str(case["text"]), [rule])
		var fields: Dictionary = parsed.get("fields", {})
		_check(bool(parsed.get("ok", false)), "%s 应该命中 %s" % [str(case["text"]), str(case["rule"])])
		_check(
			str(fields.get(TitleParseRule.FIELD_TITLE, "")) == str(case["title"]),
			"%s 的歌名应为 %s，实际 %s" % [str(case["text"]), str(case["title"]), str(fields.get(TitleParseRule.FIELD_TITLE, ""))]
		)
		_check(
			str(fields.get(TitleParseRule.FIELD_ARTIST, "")) == str(case["artist"]),
			"%s 的歌手应为 %s，实际 %s" % [str(case["text"]), str(case["artist"]), str(fields.get(TitleParseRule.FIELD_ARTIST, ""))]
		)


## 玩家只选一条规则时，方向由这条规则决定，不会被同名规则抢答。
func _test_single_rule_keeps_direction() -> void:
	var rules := TitleParseRule.make_default_rules()
	var title_first := _find_rule(rules, "builtin:title-dash")
	var parsed := TrackTitleParser.parse("晴天 - 周杰伦", [title_first])
	var fields: Dictionary = parsed.get("fields", {})
	_check(str(fields.get(TitleParseRule.FIELD_TITLE, "")) == "晴天", "「歌名 - 歌手」应把晴天当歌名")
	_check(str(fields.get(TitleParseRule.FIELD_ARTIST, "")) == "周杰伦", "「歌名 - 歌手」应把周杰伦当歌手")

	var artist_first := _find_rule(rules, "builtin:artist-dash")
	var reversed := TrackTitleParser.parse("周杰伦 - 晴天", [artist_first])
	var reversed_fields: Dictionary = reversed.get("fields", {})
	_check(str(reversed_fields.get(TitleParseRule.FIELD_TITLE, "")) == "晴天", "「歌手 - 歌名」应把晴天当歌名")
	_check(str(reversed_fields.get(TitleParseRule.FIELD_ARTIST, "")) == "周杰伦", "「歌手 - 歌名」应把周杰伦当歌手")

	## 单条规则命中不了的写法直接报不匹配，不猜。
	var miss := TrackTitleParser.parse("晴天", [artist_first])
	_check(not bool(miss.get("ok", true)), "没有分隔符时应该报不匹配")


## 清洗正则要盖住「042.」「01 -」这类序号前缀。
func _test_clean_strips_order_prefix() -> void:
	var rules := TitleParseRule.make_default_rules()
	var artist_first := _find_rule(rules, "builtin:artist-dash")
	var cases := ["042.周杰伦-彩虹", "01 - 周杰伦 - 彩虹", "03_周杰伦-彩虹"]
	for text in cases:
		var parsed := TrackTitleParser.parse(str(text), [artist_first])
		var fields: Dictionary = parsed.get("fields", {})
		_check(
			str(fields.get(TitleParseRule.FIELD_ARTIST, "")) == "周杰伦",
			"%s 清洗后歌手应为周杰伦，实际 %s" % [str(text), str(fields.get(TitleParseRule.FIELD_ARTIST, ""))]
		)


func _test_rejects_invalid_regex() -> void:
	var rule := TitleParseRule.new()
	rule.regex = "([unclosed"
	rule.map = {"title": TitleParseRule.FIELD_TITLE}
	var result := TrackTitleParser.validate_rule(rule)
	_check(not bool(result.get("ok", true)), "无效正则要被拦住")
	_check(not str(result.get("error", "")).is_empty(), "无效正则有可读错误")


func _test_warns_unmapped_group() -> void:
	var rule := TitleParseRule.new()
	rule.regex = "^(?<artist>.+?) - (?<title>.+)$"
	rule.map = {"title": TitleParseRule.FIELD_TITLE}
	var result := TrackTitleParser.validate_rule(rule)
	_check(bool(result.get("ok", false)), "漏映射不算错误，只给提示")
	_check(str(result.get("warning", "")).contains("artist"), "提示要点出没映射的捕获组")

	var full := TitleParseRule.new()
	full.regex = "^(?<artist>.+?) - (?<title>.+)$"
	full.map = {"artist": TitleParseRule.FIELD_ARTIST, "title": TitleParseRule.FIELD_TITLE}
	_check(str(TrackTitleParser.validate_rule(full).get("warning", "")).is_empty(), "全部映射时不该有提示")


## 批量应用只改命中的曲目，未命中的保持原样。
func _test_batch_apply_counts() -> void:
	var rules := TitleParseRule.make_default_rules()
	var artist_first := _find_rule(rules, "builtin:artist-dash")

	var hit_a := _make_track("A", "周杰伦 - 晴天")
	var hit_b := _make_track("B", "042.周杰伦 - 安静")
	var miss := _make_track("C", "花海")
	var result := TrackTitleParser.apply_to_tracks([hit_a, hit_b, miss], [artist_first])

	_check(int(result.get("matched", 0)) == 2, "应命中 2 首，实际 %d" % int(result.get("matched", 0)))
	_check(int(result.get("skipped", 0)) == 1, "应跳过 1 首，实际 %d" % int(result.get("skipped", 0)))
	_check(hit_a.title == "晴天" and hit_a.artist == "周杰伦", "首曲要拆成 晴天 / 周杰伦")
	_check(hit_b.title == "安静" and hit_b.artist == "周杰伦", "序号前缀要洗掉")
	_check(miss.title == "花海" and miss.artist.is_empty(), "未命中的曲目不能被动过")

	var details: Array = result.get("details", [])
	_check(details.size() == 3, "明细应逐条返回")
	var changed_count := 0
	for detail in details:
		if bool(detail.get("changed", false)):
			changed_count += 1
	_check(changed_count == 2, "有变化的应为 2 首，实际 %d" % changed_count)


func _find_rule(rules: Array, rule_id: String) -> TitleParseRule:
	for rule in rules:
		if rule is TitleParseRule and str(rule.id) == rule_id:
			return rule
	return null


func _make_track(track_id: String, title: String) -> TrackData:
	var track := TrackData.new()
	track.id = track_id
	track.title = title
	return track
