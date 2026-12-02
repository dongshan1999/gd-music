class_name MusicAppTrackEditController
extends "res://assets/scripts/ui/music_app/controllers/music_app_controller_base.gd"

## 编辑曲目的歌名 / 创作者，只改本机曲库与下载记录，不回写音源平台。
## 同时负责「标题解析规则」的读写与执行，规则本身是玩家写的纯正则。

## 返回当前播放中的曲目，没有则返回 null。
func get_target_track() -> TrackData:
	return get_current_track()

## 弹窗里的说明文案，按音源区分「UP 主」和「艺人」。
func get_hint_text(track: TrackData) -> String:
	if track == null:
		return ""
	if track.plugin_id == "bilibili":
		return "B 站视频里的「作者」其实是 UP 主；这里只改本机显示，不会改动视频本身。"
	return "只修改本机曲库里的显示名称，不会改动音源平台的原始信息。"

## 保存曲目信息，成功返回 {"ok": true}，失败返回 {"ok": false, "error": 文案}。
func save_track_info(next_title: String, next_artist: String) -> Dictionary:
	var track := get_target_track()
	if track == null:
		return {"ok": false, "error": "当前没有播放中的曲目。"}

	var title := next_title.strip_edges()
	if title.is_empty():
		return {"ok": false, "error": "歌名不能为空。"}

	track.title = title
	track.artist = next_artist.strip_edges()
	track.normalize()
	_sync_download_record(track)

	_save_now()
	return {"ok": true}

## 只用指定的一条规则解析标题，供玩家手动挑规则。
func autofill_with_rule(rule: TitleParseRule, text: String = "") -> Dictionary:
	if rule == null:
		return {"ok": false, "title": "", "artist": "", "rule_name": "", "error": "规则为空。"}
	var track := get_target_track()
	var subject := text.strip_edges()
	if subject.is_empty():
		if track == null:
			return {"ok": false, "title": "", "artist": "", "rule_name": "", "error": "当前没有播放中的曲目。"}
		subject = track.title
	var fallback_title := track.title if track != null else ""
	var fallback_artist := track.artist if track != null else ""
	var result := TrackTitleParser.parse(subject, [rule])
	if not bool(result.get("ok", false)):
		return {
			"ok": false,
			"title": fallback_title,
			"artist": fallback_artist,
			"rule_name": rule.name,
			"error": str(result.get("error", "这条规则没有命中标题。"))
		}
	var fields: Dictionary = result.get("fields", {})
	return {
		"ok": true,
		"title": str(fields.get(TitleParseRule.FIELD_TITLE, fallback_title)),
		"artist": str(fields.get(TitleParseRule.FIELD_ARTIST, fallback_artist)),
		"rule_name": rule.name,
		"error": ""
	}

## 只用指定的一条规则批量应用到曲目列表。
func apply_rule_to_tracks(tracks: Array, rule: TitleParseRule) -> Dictionary:
	if rule == null:
		return {"ok": false, "error": "规则为空。", "matched": 0, "skipped": 0, "details": []}
	var result := TrackTitleParser.apply_to_tracks(tracks, [rule])
	if int(result.get("matched", 0)) > 0:
		_save_now()
	return result

# ---------------------------------------------------------------- 规则存取

## 当前生效的规则。从未配置过时返回内置默认规则（不落盘）。
func get_parse_rules() -> Array[TitleParseRule]:
	var settings := _get_plugin_settings()
	if settings == null:
		return TitleParseRule.make_default_rules()
	var rules := TitleParseRule.from_dict_list(settings.title_parse_rules)
	if rules.is_empty():
		if settings.title_parse_rules_ready:
			return rules
		return TitleParseRule.make_default_rules()
	## 存档里如果还是一条旧版内置规则集，直接升级成当前版本：内置规则随版本更新，
	## 玩家自己新增的规则不受影响。
	if TitleParseRule.are_builtin_only(rules):
		return TitleParseRule.make_default_rules()
	return rules

## 写入规则列表并立即存档；空数组代表用户主动清空了所有规则。
func save_parse_rules(rules: Array) -> void:
	var settings := _get_plugin_settings()
	if settings == null:
		return
	settings.title_parse_rules = TitleParseRule.to_dict_list(rules)
	settings.title_parse_rules_ready = true
	_save_now()

## 恢复内置默认规则。
func reset_parse_rules() -> void:
	save_parse_rules(TitleParseRule.make_default_rules())

## 界面上用的「样例测试」：把一段文本在每条规则下跑一遍。
func preview_parse(text: String) -> Array[Dictionary]:
	return TrackTitleParser.preview_rules(text, get_parse_rules())

## 校验一条待保存的规则。
func validate_rule(rule: TitleParseRule) -> Dictionary:
	return TrackTitleParser.validate_rule(rule)

# ---------------------------------------------------------------- 批量应用

## 对指定曲目批量应用规则，返回统计 + 逐条明细。调用方决定要不要再 save。
func apply_rules_to_tracks(tracks: Array) -> Dictionary:
	var result := TrackTitleParser.apply_to_tracks(tracks, get_parse_rules())
	var details: Array = result.get("details", [])
	var synced_any := false
	for detail in details:
		if not bool(detail.get("changed", false)):
			continue
		var track := get_track_by_id(str(detail.get("track_id", "")))
		if track != null:
			_sync_download_record(track)
			synced_any = true
	## 存档放在循环外：一次批量改 100 首也只触发一次保存。
	if synced_any:
		_save_now()
	return result

## 对曲库里所有带标题的曲目批量应用一次。
func apply_rules_to_all_tracks() -> Dictionary:
	return apply_rules_to_tracks(get_tracks_ref())

## 对当前播放队列里的曲目批量应用。
func apply_rules_to_playback_queue() -> Dictionary:
	var playback = get_playback_controller()
	if playback == null:
		return {"ok": false, "matched": 0, "skipped": 0, "details": [], "error": "播放控制器不可用。"}
	var queue_tracks: Array = []
	for track_id in playback.get_playback_track_ids():
		var track := get_track_by_id(str(track_id))
		if track != null:
			queue_tracks.append(track)
	return apply_rules_to_tracks(queue_tracks)

## 对某个歌单里的曲目批量应用。
func apply_rules_to_playlist(playlist_index: int) -> Dictionary:
	var app_state := get_app_state()
	if playlist_index < 0 or playlist_index >= app_state.playlists.size():
		return {"ok": false, "matched": 0, "skipped": 0, "details": [], "error": "歌单不存在。"}
	var playlist: PlaylistData = app_state.playlists[playlist_index]
	if playlist == null:
		return {"ok": false, "matched": 0, "skipped": 0, "details": [], "error": "歌单不存在。"}
	return apply_rules_to_tracks(playlist.tracks)

# ---------------------------------------------------------------- 内部

func _get_plugin_settings() -> MusicPluginSettingsData:
	var app_data := _get_app_save_data()
	if app_data == null:
		return null
	if app_data.music_plugins == null:
		app_data.music_plugins = MusicPluginSettingsData.new()
	return app_data.music_plugins

func _save_now() -> void:
	var save_manager := get_save_manager()
	if save_manager != null:
		save_manager.save(false)

## 已下载的曲目同步更新下载记录，避免列表里还是旧名字。
func _sync_download_record(track: TrackData) -> void:
	if track == null:
		return
	var downloads = get_download_controller()
	if downloads == null:
		return
	var record: MusicDownloadRecordData = downloads.get_download_record(track.id)
	if record == null:
		return
	record.title = track.get_display_title()
	record.artist = track.get_display_artist()
	record.normalize()
