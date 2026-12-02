extends "res://gdmusic_plugin_codegen/godot/base/gdmusic_plugin_methods.gd"

const HttpJsonClientScript = preload("res://gdmusic_plugin_codegen/godot/runtime/gdmusic_http_json_client.gd")
const TextUtilsScript = preload("res://gdmusic_plugin_codegen/godot/runtime/gdmusic_text_utils.gd")

const PLATFORM := "bilibili"
const AUTHOR := "gd-music"
const VERSION := "0.0.1"
const SRC_URL := "https://gitee.com/maotoumao/MusicFreePlugins/raw/v0.1/dist/bilibili/index.js"
const DEFAULT_SEARCH_TYPE := "music"
const SUPPORTED_SEARCH_TYPES := ["music", "album", "artist"]
## UP 主常在视频标题前加「001.」「01、」这类序号，统一剥掉，避免进入曲库与下载记录。
const TITLE_ORDER_PREFIX_PATTERN := "^\\s*\\d{1,3}\\s*[.、．]\\s*"
const SUPPORTED_METHODS := [
	"search",
	"get_media_source",
	"getMediaSource",
	"get_album_info",
	"getAlbumInfo",
	"get_artist_works",
	"getArtistWorks",
	"import_music_sheet",
	"importMusicSheet",
	"get_toplists",
	"getTopLists",
	"get_toplist_detail",
	"getTopListDetail",
]
const DEFAULT_HEADERS := {
	"user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
	"accept": "*/*",
	"accept-encoding": "gzip",
	"accept-language": "zh-CN,zh;q=0.9,en;q=0.8,en-GB;q=0.7,en-US;q=0.6",
}
const SEARCH_HEADERS := {
	"user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
	"accept": "application/json, text/plain, */*",
	"accept-encoding": "gzip",
	"origin": "https://search.bilibili.com",
	"sec-fetch-site": "same-site",
	"sec-fetch-mode": "cors",
	"sec-fetch-dest": "empty",
	"referer": "https://search.bilibili.com/",
	"accept-language": "zh-CN,zh;q=0.9,en;q=0.8,en-GB;q=0.7,en-US;q=0.6",
}
const MOBILE_SAFARI_USER_AGENT := "Mozilla/5.0 (iPhone; CPU iPhone OS 13_2_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/13.0.3 Mobile/15E148 Safari/604.1 Edg/114.0.0.0"
const PAGE_SIZE := 50
## 请求结果的本地缓存目录：B 站对匿名请求有频率风控，能复用本地结果就不要重复打。
const CACHE_DIR := "user://cache/bilibili"
## 同一组搜索条件在此时长内直接复用，避免反复触发风控。
const SEARCH_CACHE_TTL_SEC := 6 * 3600
## 缓存文件数量上限：超过后按修改时间裁掉最旧的，避免长期使用后无限增长。
const CACHE_MAX_FILES := 400
const MIXIN_KEY_TABLE := [
	46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
	27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
	37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
	22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
]

var last_error := ""

var _http = HttpJsonClientScript.new()
## Android 原生通道的待回包请求表：request_id -> {done, body}。
var _native_http_pending: Dictionary = {}
var _cookie: Dictionary = {}
# 用户自定义 cookie（登录态）。为空时走匿名 spi 设备指纹。
var user_cookie_header := ""
var _user_cookie: Dictionary = {}
var _wbi_img: String = ""
var _wbi_sub: String = ""
var _wbi_sync_date: String = ""

func get_platform() -> String:
	return PLATFORM

func get_name() -> String:
	return "Bilibili"

func get_description() -> String:
	return "搜索 Bilibili 视频并播放音频。"

func get_author() -> String:
	return AUTHOR

func get_version() -> String:
	return VERSION

func get_src_url() -> String:
	return SRC_URL

func get_default_search_type() -> String:
	return DEFAULT_SEARCH_TYPE

func get_supported_search_types() -> PackedStringArray:
	return PackedStringArray(SUPPORTED_SEARCH_TYPES)

func get_supported_methods() -> PackedStringArray:
	return PackedStringArray(SUPPORTED_METHODS)

func get_migration_difficulty() -> String:
	return "high"

func search(query: String, page: int, media_type: String) -> Dictionary:
	last_error = ""
	if media_type == "music":
		var music_result := await _search_music(query, page)
		return music_result
	if media_type == "album":
		var album_result := await _search_album(query, page)
		return album_result
	if media_type == "artist":
		var artist_result := await _search_artist(query, page)
		return artist_result
	return {"isEnd": true, "data": []}

func get_album_info(album_item: Dictionary, _page: int) -> Dictionary:
	var cid_data = await _get_cid(str(album_item.get("bvid", "")), album_item.get("aid", null))
	var cid_response: Dictionary = (cid_data as Dictionary).get("data", {})
	var cid = cid_response.get("cid", null)
	var pages = _ensure_array(cid_response.get("pages", []))
	var music_list: Array = []

	if pages.size() <= 1:
		var single_item = album_item.duplicate(true)
		single_item["cid"] = cid
		music_list.append(single_item)
	else:
		for page_item in pages:
			var part: Dictionary = page_item
			var mapped = album_item.duplicate(true)
			mapped["cid"] = part.get("cid", null)
			mapped["title"] = _strip_title_order_prefix(str(part.get("part", mapped.get("title", ""))))
			mapped["duration"] = _duration_to_sec(part.get("duration", 0))
			mapped["id"] = part.get("cid", mapped.get("id", ""))
			music_list.append(mapped)

	return {"musicList": music_list}

func get_artist_works(artist_item: Dictionary, page: int, media_type: String) -> Dictionary:
	if media_type != "music" and media_type != "album":
		return {"isEnd": true, "data": []}

	await _ensure_cookie()
	var query_headers = DEFAULT_HEADERS.duplicate(true)
	query_headers["accept"] = "*/*"
	query_headers["accept-encoding"] = "gzip"
	query_headers["origin"] = "https://space.bilibili.com"
	query_headers["sec-fetch-site"] = "same-site"
	query_headers["sec-fetch-mode"] = "cors"
	query_headers["sec-fetch-dest"] = "empty"
	var mid_text := str(_int_id(artist_item.get("id", 0)))
	query_headers["referer"] = "https://space.bilibili.com/%s/video" % mid_text
	query_headers["cookie"] = _build_cookie_header()

	var now = int(Time.get_unix_time_from_system())
	var params = {
		"mid": mid_text,
		"ps": 30,
		"tid": 0,
		"pn": page,
		"web_location": 1550101,
		"order_avoided": true,
		"order": "pubdate",
		"keyword": "",
		"platform": "web",
		"dm_img_list": "[]",
		"dm_img_str": "V2ViR0wgMS4wIChPcGVuR0wgRVMgMi4wIENocm9taXVtKQ",
		"dm_cover_img_str": "QU5HTEUgKE5WSURJQSwgTlZJRElBIEdlRm9yY2UgR1RYIDE2NTAgKDB4MDAwMDFGOTEpIERpcmVjdDNEMTEgdnNfNV8wIHBzXzVfMCwgRDNEMTEpR29vZ2xlIEluYy4gKE5WSURJQS",
		"dm_img_inter": "{\"ds\":[],\"wh\":[0,0,0],\"of\":[0,0,0]}",
		"wts": str(now),
	}
	var w_rid = await _get_rid(params)
	if w_rid.is_empty():
		return {"isEnd": true, "data": []}
	params["w_rid"] = w_rid

	var data = await _request_api(
		"https://api.bilibili.com/x/space/wbi/arc/search",
		params,
		query_headers
	)
	var result_data: Dictionary = (data as Dictionary).get("data", {})
	var list_info: Dictionary = result_data.get("list", {})
	var videos = _ensure_array(list_info.get("vlist", []))
	var mapped: Array = []
	for video in videos:
		mapped.append(_format_media(video))

	var page_info: Dictionary = result_data.get("page", {})
	var pn = int(page_info.get("pn", page))
	var ps = int(page_info.get("ps", 30))
	var count = int(page_info.get("count", mapped.size()))
	return {
		"isEnd": pn * ps >= count,
		"data": mapped,
	}

func get_media_source(music_item: Dictionary, quality: String) -> Dictionary:
	last_error = ""
	var cid = music_item.get("cid", null)
	if cid == null:
		var cid_data = await _get_cid(str(music_item.get("bvid", "")), music_item.get("aid", null))
		cid = (cid_data as Dictionary).get("data", {}).get("cid", null)
	if cid == null:
		if last_error.is_empty():
			last_error = "无法获取视频分 P 信息。"
		return {}

	# JSON numbers are floats in Godot; Bilibili rejects decimal/scientific IDs.
	var params = {"cid": int(cid), "fnval": 16, "fourk": 0}
	if not str(music_item.get("bvid", "")).is_empty():
		params["bvid"] = str(music_item.get("bvid", ""))
	else:
		params["aid"] = int(music_item.get("aid", 0))

	var data = await _request_api(
		"https://api.bilibili.com/x/player/playurl",
		params,
		DEFAULT_HEADERS
	)
	var payload: Dictionary = (data as Dictionary).get("data", {})
	var url = ""
	if payload.get("dash") is Dictionary:
		var dash: Dictionary = payload.get("dash", {})
		var audios = _ensure_array(dash.get("audio", []))
		audios.sort_custom(func(a, b): return int((a as Dictionary).get("bandwidth", 0)) < int((b as Dictionary).get("bandwidth", 0)))
		if not audios.is_empty():
			var quality_index = _quality_to_index(quality)
			quality_index = clampi(quality_index, 0, audios.size() - 1)
			url = str((audios[quality_index] as Dictionary).get("baseUrl", (audios[quality_index] as Dictionary).get("base_url", "")))
	if url.is_empty():
		if last_error.is_empty():
			last_error = "该视频没有可用的音频流，可能需要登录或暂不可播放。"
		return {}
	if url.begins_with("http://"):
		url = "https://" + url.trim_prefix("http://")

	var refer_id = str(music_item.get("bvid", ""))
	if refer_id.is_empty():
		refer_id = "av%d" % int(music_item.get("aid", 0))
	return {
		"url": url,
		"format": "m4a",
		"headers": {
			"user-agent": DEFAULT_HEADERS["user-agent"],
			"accept": "*/*",
			"accept-encoding": "gzip",
			"referer": "https://www.bilibili.com/video/%s" % refer_id,
		},
	}

func get_toplists() -> Array:
	var weekly_data = await _request_api(
		"https://api.bilibili.com/x/web-interface/popular/series/list",
		{},
		{"user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Safari/537.36"}
	)
	var weekly_items = _ensure_array((weekly_data as Dictionary).get("data", {}).get("list", []))
	var weekly: Array = []
	for item in weekly_items.slice(0, 8):
		var source: Dictionary = item
		weekly.append({
			"id": "popular/series/one?number=%s" % str(source.get("number", "")),
			"title": str(source.get("subject", "")),
			"description": str(source.get("name", "")),
			"coverImg": "https://s1.hdslb.com/bfs/static/jinkela/popular/assets/icon_weekly.png",
		})

	var board_keys = [
		{"id": "ranking/v2?rid=0&type=all", "title": "全站"},
		{"id": "ranking/v2?rid=3&type=all", "title": "音乐"},
		{"id": "ranking/v2?rid=1&type=all", "title": "动画"},
		{"id": "ranking/v2?rid=119&type=all", "title": "鬼畜"},
		{"id": "ranking/v2?rid=168&type=all", "title": "国创相关"},
		{"id": "ranking/v2?rid=129&type=all", "title": "舞蹈"},
		{"id": "ranking/v2?rid=4&type=all", "title": "游戏"},
		{"id": "ranking/v2?rid=36&type=all", "title": "知识"},
		{"id": "ranking/v2?rid=188&type=all", "title": "科技"},
		{"id": "ranking/v2?rid=234&type=all", "title": "运动"},
		{"id": "ranking/v2?rid=223&type=all", "title": "汽车"},
		{"id": "ranking/v2?rid=160&type=all", "title": "生活"},
		{"id": "ranking/v2?rid=211&type=all", "title": "美食"},
		{"id": "ranking/v2?rid=217&type=all", "title": "动物圈"},
		{"id": "ranking/v2?rid=155&type=all", "title": "时尚"},
		{"id": "ranking/v2?rid=5&type=all", "title": "娱乐"},
		{"id": "ranking/v2?rid=181&type=all", "title": "影视"},
		{"id": "ranking/v2?rid=0&type=origin", "title": "原创"},
		{"id": "ranking/v2?rid=0&type=rookie", "title": "新人"},
	]
	var board: Array = []
	for item in board_keys:
		var source: Dictionary = item
		var mapped = source.duplicate(true)
		mapped["coverImg"] = "https://s1.hdslb.com/bfs/static/jinkela/popular/assets/icon_rank.png"
		board.append(mapped)

	return [
		{
			"title": "每周必看",
			"data": weekly,
		},
		{
			"title": "入站必刷",
			"data": [{
				"id": "popular/precious?page_size=100&page=1",
				"title": "入站必刷",
				"coverImg": "https://s1.hdslb.com/bfs/static/jinkela/popular/assets/icon_history.png",
			}],
		},
		{
			"title": "排行榜",
			"data": board,
		},
	]

func get_toplist_detail(toplist_item: Dictionary) -> Dictionary:
	var data = await _request_api(
		"https://api.bilibili.com/x/web-interface/%s" % str(toplist_item.get("id", "")),
		{},
		{
			"user-agent": DEFAULT_HEADERS["user-agent"],
			"accept": DEFAULT_HEADERS["accept"],
			"accept-encoding": DEFAULT_HEADERS["accept-encoding"],
			"accept-language": DEFAULT_HEADERS["accept-language"],
			"referer": "https://www.bilibili.com/",
		}
	)
	var items = _ensure_array((data as Dictionary).get("data", {}).get("list", []))
	var music_list: Array = []
	for item in items:
		music_list.append(_format_media(item))
	var result = toplist_item.duplicate(true)
	result["musicList"] = music_list
	return result

func import_music_sheet(url_like: String) -> Array:
	var media_id = _extract_favorite_id(url_like)
	if media_id.is_empty():
		return []

	var music_sheet = await _get_favorite_list(media_id)
	var mapped: Array = []
	for item in music_sheet:
		var source: Dictionary = item
		mapped.append({
			"id": source.get("id", ""),
			"aid": source.get("aid", null),
			"bvid": str(source.get("bvid", "")),
			"artwork": str(source.get("cover", "")),
			"title": _strip_title_order_prefix(str(source.get("title", ""))),
			"artist": str(source.get("upper", {}).get("name", "")),
			"album": str(source.get("bvid", source.get("aid", ""))),
			"duration": _duration_to_sec(source.get("duration", 0)),
			"platform": PLATFORM,
		})
	return mapped

func _search_album(query: String, page: int) -> Dictionary:
	var result_data = await _search_base(query, page, "video")
	var result_items = _ensure_array((result_data as Dictionary).get("result", []))
	var mapped: Array = []
	for item in result_items:
		if not _is_searchable_video(item):
			continue
		var collection := _format_media(item)
		# 「专辑」标签只放真正的多曲合集，避免和「单曲」标签展示同一批视频。
		if not _is_collection_result(item, collection):
			continue
		collection["id"] = str(item.get("bvid", item.get("aid", "")))
		collection["mediaType"] = "album"
		collection["collectionType"] = "album"
		collection["album"] = "视频合集"
		collection["duration"] = 0
		mapped.append(collection)
	return {
		"isEnd": int((result_data as Dictionary).get("numResults", 0)) <= page * PAGE_SIZE,
		"data": mapped,
	}

func _search_music(query: String, page: int) -> Dictionary:
	var result_data = await _search_base(query, page, "video")
	var result_items = _ensure_array((result_data as Dictionary).get("result", []))
	var mapped: Array = []
	for item in result_items:
		if not _is_searchable_video(item):
			continue
		var music := _format_media(item)
		# 合集条目统一归到「专辑」标签，两个标签互不重复。
		# 单曲标签里点击分P视频时仍由 resolve_collection_result 自动识别并打开合集。
		if _is_collection_result(item, music):
			continue
		music["mediaType"] = "music"
		music["collectionType"] = ""
		mapped.append(music)
	return {
		"isEnd": int((result_data as Dictionary).get("numResults", 0)) <= page * PAGE_SIZE,
		"data": mapped,
	}

## 过滤搜索结果中无法直接播放的条目（付费课堂、无 bvid 的占位行）。
func _is_searchable_video(item: Variant) -> bool:
	if not (item is Dictionary):
		return false
	var source: Dictionary = item
	var item_type := str(source.get("type", ""))
	if not item_type.is_empty() and item_type != "video":
		return false
	return not str(source.get("bvid", "")).strip_edges().is_empty()

func _looks_like_collection_title(title: String) -> bool:
	var normalized := title.strip_edges()
	if normalized.is_empty():
		return false
	var count_pattern := RegEx.new()
	if count_pattern.compile("(?:[0-9０-９一二三四五六七八九十百千]+)\\s*首") == OK and count_pattern.search(normalized) != null:
		return true
	for keyword in ["合集", "歌单", "精选集", "串烧", "全辑", "全集", "多首"]:
		if normalized.contains(keyword):
			return true
	return false

func _is_collection_result(raw_item: Dictionary, mapped_item: Dictionary) -> bool:
	var title: String = str(mapped_item.get("title", ""))
	var description: String = str(raw_item.get("description", ""))
	var tags: Variant = raw_item.get("tag", "")
	var tag_text: String = ""
	if tags is Array:
		for tag in tags:
			tag_text += "|" + str(tag)
	else:
		tag_text = str(tags)
	var evidence: int = 0
	var reason: String = ""
	var count_pattern := RegEx.new()
	if count_pattern.compile("(?:[0-9０-９一二三四五六七八九十百千]+)\\s*首") == OK and count_pattern.search(title) != null:
		evidence += 4
		reason = "title-count"
	# 「【200P】」「共100P」这类写法同样表示多 P 合集；但「【1080P】」多半只是分辨率标记。
	var part_pattern := RegEx.new()
	if part_pattern.compile("【\\s*([0-9]{1,4})\\s*[Pp]\\s*】|共\\s*([0-9]{1,4})\\s*[Pp]") == OK:
		var part_match := part_pattern.search(title)
		if part_match != null:
			var part_count := part_match.get_string(1)
			if part_count.is_empty():
				part_count = part_match.get_string(2)
			if not _is_resolution_marker(part_count):
				evidence += 4
				reason = "title-count-p"
	for marker in ["合集", "选集", "歌单", "串烧", "全辑", "多首"]:
		if tag_text.contains(marker):
			# 单个 tag 不足以判定合集：258 秒单曲也常带「歌单」标签。
			evidence += 3
			reason = "tag:%s" % marker
			break
	for marker in ["合集", "选集", "歌单", "串烧", "曲目列表", "共"]:
		if description.contains(marker):
			evidence += 2
			break
	var music_context := tag_text.contains("音乐") or tag_text.contains("歌曲") or tag_text.contains("钢琴")
	if music_context and int(mapped_item.get("duration", 0)) >= 3600:
		evidence += 2
	var exclusion := title.contains("教程") or title.contains("教学") or title.contains("直播") or title.contains("演奏")
	if exclusion and evidence < 8:
		evidence -= 4
	return evidence >= 4

## 「【1080P】」「【2160P】」这类是分辨率标记，不能当成分 P 数。
const RESOLUTION_MARKERS := ["240", "360", "480", "540", "720", "1080", "1440", "2160", "4320"]

func _is_resolution_marker(value: String) -> bool:
	return value in RESOLUTION_MARKERS

func _search_artist(query: String, page: int) -> Dictionary:
	var result_data = await _search_base(query, page, "bili_user")
	var result_items = _ensure_array((result_data as Dictionary).get("result", []))
	var mapped: Array = []
	for item in result_items:
		var source: Dictionary = item
		var avatar = str(source.get("upic", ""))
		if avatar.begins_with("//"):
			avatar = "https:%s" % avatar
		mapped.append({
			"name": str(source.get("uname", "")),
			"id": _int_id(source.get("mid", 0)),
			"fans": _int_id(source.get("fans", 0)),
			"description": str(source.get("usign", "")),
			"avatar": avatar,
			"worksNum": _int_id(source.get("videos", 0)),
			"platform": PLATFORM,
		})
	return {
		"isEnd": int((result_data as Dictionary).get("numResults", 0)) <= page * PAGE_SIZE,
		"data": mapped,
	}

func _search_base(query: String, page: int, search_type: String) -> Variant:
	# 同一组条件在 TTL 内直接复用，减少对 B 站的重复请求。
	var cache_key := "search_%s" % ("%s|%d|%s" % [query, page, search_type]).md5_text()
	var cached = _read_cache(cache_key, SEARCH_CACHE_TTL_SEC)
	if cached is Dictionary and not (cached as Dictionary).is_empty():
		return cached
	await _ensure_cookie()
	var headers = SEARCH_HEADERS.duplicate(true)
	headers["cookie"] = _build_cookie_header()
	var params := {
		"context": "",
		"page": page,
		"order": "",
		"page_size": PAGE_SIZE,
		"keyword": query,
		"duration": "",
		"tids_1": "",
		"tids_2": "",
		"__refresh__": true,
		"_extra": "",
		"highlight": 1,
		"single_column": 0,
		"platform": "pc",
		"from_source": "",
		"search_type": search_type,
		"dynamic_offset": 0,
		"wts": str(int(Time.get_unix_time_from_system())),
	}
	# 旧的 x/web-interface/search/type 对未签名请求会整段 412 风控，
	# 搜索统一走 WBI 签名接口。
	var w_rid = await _get_rid(params)
	if w_rid.is_empty():
		return {}
	params["w_rid"] = w_rid
	var data = await _request_api(
		"https://api.bilibili.com/x/web-interface/wbi/search/type",
		params,
		headers
	)
	if data is Dictionary:
		var payload: Dictionary = (data as Dictionary).get("data", {})
		if payload.has("v_voucher"):
			# 风控命中时 B 站仍返回 code 0，但 data 里只有 v_voucher 而没有结果。
			last_error = "Bilibili 触发了风控验证，请稍后重试或切换网络。"
			return {}
		if not payload.is_empty():
			_write_cache(cache_key, payload)
		return payload
	return {}

func _get_favorite_list(media_id: String) -> Array:
	var result: Array = []
	var page = 1
	while true:
		var data = await _request_api(
			"https://api.bilibili.com/x/v3/fav/resource/list",
			{
				"media_id": media_id,
				"platform": "web",
				"ps": PAGE_SIZE,
				"pn": page,
			},
			DEFAULT_HEADERS
		)
		var payload: Dictionary = (data as Dictionary).get("data", {})
		var medias = _ensure_array(payload.get("medias", []))
		for media in medias:
			result.append(media)
		if not bool(payload.get("has_more", false)):
			break
		page += 1
	return result

func _get_cid(bvid: String, aid: Variant) -> Variant:
	# 分 P 与合集结构一天内不会变，缓存一天，避免用户反复点同一条视频时重复请求。
	var cache_key := "view_%s" % (bvid if not bvid.is_empty() else str(aid))
	var cached = _read_cache(cache_key, 86400)
	if cached is Dictionary and not (cached as Dictionary).is_empty():
		return cached
	var params = {}
	if not bvid.is_empty():
		params["bvid"] = bvid
	elif aid != null:
		params["aid"] = int(aid)
	var data = await _request_api(
		"https://api.bilibili.com/x/web-interface/view",
		params,
		DEFAULT_HEADERS
	)
	if data is Dictionary and int((data as Dictionary).get("code", -1)) == 0:
		_write_cache(cache_key, data)
	return data

## 注入用户 cookie（浏览器登录态或扫码登录结果）。传空串等于恢复匿名模式。
func set_user_cookie(cookie_header: String) -> void:
	var normalized := cookie_header.strip_edges()
	if normalized.begins_with("Cookie:"):
		normalized = normalized.substr(7).strip_edges()
	user_cookie_header = normalized
	_user_cookie = _parse_cookie_header(normalized)
	# 匿名 cookie 里的字段属于上一个身份，清掉内存态；设备指纹（buvid）与登录态无关，磁盘缓存保留。
	_cookie = {}
	_wbi_img = ""
	_wbi_sub = ""
	_wbi_sync_date = ""

## 返回当前注入的用户 cookie 串。
func get_user_cookie() -> String:
	return user_cookie_header

## 用当前 cookie 查询登录态，供登录弹窗校验与显示昵称。
func fetch_login_status() -> Dictionary:
	# 没有用户 cookie 时不发网络请求：匿名 nav 必然返回未登录，等它只会拖慢界面。
	if user_cookie_header.is_empty():
		return {"is_login": false, "uname": "", "mid": 0, "error": ""}
	await _ensure_cookie()
	var cookie_header := _build_cookie_header()
	# Android 上引擎的 HTTPRequest 不可靠（见 docs/2026-10-27_插件账号登录.md §4.9），
	# 改由系统网络栈代发，否则拿着有效 cookie 也会被判成未登录。
	if OS.get_name() == "Android":
		var native_result := await _fetch_nav_via_android(cookie_header)
		if not native_result.is_empty():
			return native_result
	var headers := DEFAULT_HEADERS.duplicate(true)
	if not cookie_header.is_empty():
		headers["cookie"] = cookie_header
	var response = await _http.get_json("https://api.bilibili.com/x/web-interface/nav", {}, headers)
	if not (response is Dictionary):
		return {"is_login": false, "uname": "", "mid": 0, "error": _http.last_error}
	var data: Dictionary = response.get("data", {}) if response.get("data") is Dictionary else {}
	return {
		"is_login": bool(data.get("isLogin", false)),
		"uname": str(data.get("uname", "")),
		"mid": _int_id(data.get("mid", 0)),
		"error": "",
	}

func _parse_cookie_header(cookie_header: String) -> Dictionary:
	var parsed := {}
	for pair in cookie_header.split(";", false):
		var entry := pair.strip_edges()
		if entry.is_empty():
			continue
		var separator := entry.find("=")
		if separator <= 0:
			continue
		parsed[entry.substr(0, separator).strip_edges()] = entry.substr(separator + 1).strip_edges()
	return parsed

func _cache_path(name: String) -> String:
	return "%s/%s.json" % [CACHE_DIR, name]

## 读取带时间戳的缓存；ttl_sec <= 0 表示永不过期。返回 null 表示未命中。
func _read_cache(name: String, ttl_sec: int) -> Variant:
	var path := _cache_path(name)
	if not FileAccess.file_exists(path):
		return null
	var file = FileAccess.open(path, FileAccess.READ)
	if file == null:
		return null
	var text := file.get_as_text()
	file.close()
	var parsed = JSON.parse_string(text)
	if parsed is not Dictionary:
		return null
	var entry: Dictionary = parsed
	if ttl_sec > 0:
		var saved_at := int(entry.get("saved_at", 0))
		if saved_at <= 0 or int(Time.get_unix_time_from_system()) - saved_at > ttl_sec:
			# 过期即删：否则搜过多少个词就会留下多少个永不回收的 JSON。
			DirAccess.remove_absolute(path)
			return null
	return entry.get("value", null)

func _write_cache(name: String, value: Variant) -> void:
	if DirAccess.make_dir_recursive_absolute(CACHE_DIR) != OK:
		return
	var file = FileAccess.open(_cache_path(name), FileAccess.WRITE)
	if file == null:
		return
	file.store_string(JSON.stringify({
		"saved_at": int(Time.get_unix_time_from_system()),
		"value": value,
	}))
	file.close()
	_prune_cache()

## 缓存目录按修改时间做一次 LRU 修剪：搜索 key 带 query 的 md5，
## 每搜一个新词就会多一个文件，不修剪的话会无限增长。
func _prune_cache() -> void:
	var dir := DirAccess.open(CACHE_DIR)
	if dir == null:
		return
	var entries: Array = []
	dir.list_dir_begin()
	var file_name := dir.get_next()
	while file_name != "":
		if not dir.current_is_dir() and file_name.ends_with(".json"):
			var full_path := "%s/%s" % [CACHE_DIR, file_name]
			entries.append({
				"path": full_path,
				"mtime": FileAccess.get_modified_time(full_path),
			})
		file_name = dir.get_next()
	dir.list_dir_end()
	if entries.size() <= CACHE_MAX_FILES:
		return
	entries.sort_custom(func(a, b): return int(a["mtime"]) < int(b["mtime"]))
	for index in entries.size() - CACHE_MAX_FILES:
		DirAccess.remove_absolute(str(entries[index]["path"]))


func _has_user_buvid() -> bool:
	return not str(_user_cookie.get("buvid3", "")).strip_edges().is_empty()

func _ensure_cookie() -> void:
	# 用户 cookie 自带设备指纹时不需要匿名 spi。
	if not user_cookie_header.is_empty() and (_has_user_buvid() or not _cookie.is_empty()):
		return
	if not _cookie.is_empty():
		return
	# 设备指纹长期有效：优先复用本地缓存，避免每次启动都打一次 spi。
	var cached = _read_cache("buvid", 0)
	if cached is Dictionary and not (cached as Dictionary).is_empty():
		_cookie = cached
		return
	var data = await _request_api(
		"https://api.bilibili.com/x/frontend/finger/spi",
		{},
		{"User-Agent": MOBILE_SAFARI_USER_AGENT}
	)
	if data is Dictionary:
		var data_dict: Dictionary = data
		var cookie_data = data_dict.get("data", {})
		_cookie = cookie_data if cookie_data is Dictionary else {}
	else:
		_cookie = {}
	if not _cookie.is_empty():
		_write_cache("buvid", _cookie)

func _build_cookie_header() -> String:
	if user_cookie_header.is_empty():
		if _cookie.is_empty():
			return ""
		return "buvid3=%s;buvid4=%s" % [
			str(_cookie.get("b_3", "")),
			str(_cookie.get("b_4", "")),
		]
	# 用户 cookie 优先；缺 buvid 时用匿名 spi 的值补齐，避免设备指纹不一致。
	var parts := PackedStringArray([user_cookie_header])
	if not _has_user_buvid():
		var fallback_buvid3 := str(_cookie.get("b_3", "")).strip_edges()
		if not fallback_buvid3.is_empty():
			parts.append("buvid3=%s" % fallback_buvid3)
	if str(_user_cookie.get("buvid4", "")).strip_edges().is_empty():
		var fallback_buvid4 := str(_cookie.get("b_4", "")).strip_edges()
		if not fallback_buvid4.is_empty():
			parts.append("buvid4=%s" % fallback_buvid4)
	return "; ".join(parts)

func _format_media(result: Variant) -> Dictionary:
	var source: Dictionary = result if result is Dictionary else {}
	var raw_title = str(source.get("title", ""))
	raw_title = TextUtilsScript.strip_html_emphasis(raw_title)
	raw_title = TextUtilsScript.decode_basic_html_entities(raw_title)
	raw_title = _strip_title_order_prefix(raw_title)

	var artwork = str(source.get("pic", ""))
	if artwork.begins_with("//"):
		artwork = "https:%s" % artwork

	var title_match = RegEx.new()
	var alias = ""
	if title_match.compile("《(.+?)》") == OK:
		var match = title_match.search(raw_title)
		if match != null and match.get_group_count() >= 1:
			alias = match.get_string(1)

	var tags_value = source.get("tag", "")
	var tags: Array = []
	if tags_value is String and not str(tags_value).is_empty():
		tags.assign(str(tags_value).split(","))

	var timestamp = int(source.get("pubdate", source.get("created", 0)))
	return {
		"id": source.get("cid", source.get("bvid", source.get("aid", ""))),
		"cid": source.get("cid", null),
		"aid": source.get("aid", null),
		"bvid": str(source.get("bvid", "")),
		"artist": str(source.get("author", source.get("owner", {}).get("name", ""))),
		"title": raw_title,
		"alias": alias,
		"album": str(source.get("bvid", source.get("aid", ""))),
		"artwork": artwork,
		"duration": _duration_to_sec(source.get("duration", 0)),
		"tags": tags,
		"date": TextUtilsScript.unix_to_date_string(timestamp),
		"platform": PLATFORM,
	}

func _duration_to_sec(duration: Variant) -> int:
	if duration is int:
		return int(duration)
	if duration is float:
		return int(duration)
	if duration is String:
		var parts = str(duration).split(":")
		var total = 0
		for part in parts:
			total = total * 60 + int(part) if part.is_valid_int() else total * 60
		return total
	return 0

func _get_wbi_keys() -> Dictionary:
	var today = Time.get_date_string_from_system()
	if not _wbi_img.is_empty() and not _wbi_sub.is_empty() and _wbi_sync_date == today:
		return {"img": _wbi_img, "sub": _wbi_sub}

	# 签名 key 每天轮换：当天的本地缓存拿来即用，重启后不必再打一次 nav。
	var cached = _read_cache("wbi", 0)
	if cached is Dictionary:
		var cached_dict: Dictionary = cached
		if str(cached_dict.get("date", "")) == today:
			var cached_img := str(cached_dict.get("img", ""))
			var cached_sub := str(cached_dict.get("sub", ""))
			if not cached_img.is_empty() and not cached_sub.is_empty():
				_wbi_img = cached_img
				_wbi_sub = cached_sub
				_wbi_sync_date = today
				return {"img": _wbi_img, "sub": _wbi_sub}

	# The anonymous nav response may use code -101 but still contains WBI keys.
	var data = await _http.get_json("https://api.bilibili.com/x/web-interface/nav", {}, DEFAULT_HEADERS)
	if not (data is Dictionary) or not (data.get("data") is Dictionary):
		last_error = "无法获取 Bilibili 请求签名。"
		return {}
	var nav: Dictionary = data.data.get("wbi_img", {})
	var img_url = str(nav.get("img_url", ""))
	var sub_url = str(nav.get("sub_url", ""))
	_wbi_img = _basename_without_ext(img_url)
	_wbi_sub = _basename_without_ext(sub_url)
	_wbi_sync_date = today
	_write_cache("wbi", {"date": today, "img": _wbi_img, "sub": _wbi_sub})
	return {"img": _wbi_img, "sub": _wbi_sub}

func _get_rid(params: Dictionary) -> String:
	var keys = await _get_wbi_keys()
	if str(keys.get("img", "")).is_empty() or str(keys.get("sub", "")).is_empty():
		last_error = "Bilibili 请求签名为空，请稍后重试。"
		return ""
	var mixin_key = _get_mixin_key("%s%s" % [str(keys.get("img", "")), str(keys.get("sub", ""))])
	var ordered_keys = params.keys()
	ordered_keys.sort()
	var pairs: Array[String] = []
	var invalid_chars = RegEx.new()
	invalid_chars.compile("[!'()*]")
	for key in ordered_keys:
		var value = params[key]
		if value == null:
			continue
		var value_text = ("true" if value else "false") if value is bool else str(value)
		if value is String:
			value_text = invalid_chars.sub(value_text, "", true)
		pairs.append("%s=%s" % [str(key).uri_encode(), value_text.uri_encode()])
	var query = "&".join(pairs)
	return (query + mixin_key).md5_text()

func _get_mixin_key(source: String) -> String:
	var chars: Array[String] = []
	for index in MIXIN_KEY_TABLE.size():
		var char_index = int(MIXIN_KEY_TABLE[index])
		if char_index < source.length():
			chars.append(source.substr(char_index, 1))
	return "".join(chars).substr(0, 32)

func _extract_favorite_id(url_like: String) -> String:
	var patterns = [
		"^\\s*(\\d+)\\s*$",
		"^(?:.*)fid=(\\d+).*$",
		"/playlist/pl(\\d+)",
		"/list/ml(\\d+)",
	]
	for pattern in patterns:
		var regex = RegEx.new()
		if regex.compile(pattern) != OK:
			continue
		var match = regex.search(url_like)
		if match != null and match.get_group_count() >= 1:
			return match.get_string(1)
	return ""

func _quality_to_index(quality: String) -> int:
	match quality:
		"low":
			return 0
		"standard":
			return 1
		"high":
			return 2
		"super":
			return 3
		_:
			return 1

func _basename_without_ext(url: String) -> String:
	if url.is_empty():
		return ""
	var last_slash = url.rfind("/")
	var file_name = url.substr(last_slash + 1) if last_slash >= 0 else url
	var last_dot = file_name.rfind(".")
	return file_name.substr(0, last_dot) if last_dot >= 0 else file_name

func _ensure_array(value: Variant) -> Array:
	if value is Array:
		return value
	if value is Dictionary:
		return [value]
	return []

## 去掉标题开头的「001.」「01、」类序号；剥空时保留原值。
func _strip_title_order_prefix(value: String) -> String:
	var text := value.strip_edges()
	if text.is_empty():
		return value
	var regex := RegEx.new()
	if regex.compile(TITLE_ORDER_PREFIX_PATTERN) != OK:
		return text
	var match_result = regex.search(text)
	if match_result == null or match_result.get_start() != 0:
		return text
	var stripped := text.substr(match_result.get_end()).strip_edges()
	return stripped if not stripped.is_empty() else text

## B 站 JSON 里的数字在 Godot 中是 float，直接 str() 会得到 "6963428.0"，
## 服务端会把它判成非法 ID（-400）。统一转成整数文本。
func _int_id(value: Variant) -> int:
	if value is int:
		return value
	if value is float:
		return int(value)
	var text := str(value).strip_edges()
	return text.to_int() if text.is_valid_int() else 0

func _request_api(url: String, query: Dictionary = {}, headers: Dictionary = {}) -> Dictionary:
	last_error = ""
	var response = await _http.get_json(url, query, headers)
	if not (response is Dictionary):
		last_error = _http.last_error if not _http.last_error.is_empty() else "Bilibili 返回了无效响应。"
		return {}
	var code := int(response.get("code", 0))
	if code != 0:
		last_error = "Bilibili (%d): %s" % [code, str(response.get("message", "请求失败"))]
		return {}
	if response.has("data") and not (response.get("data") is Dictionary):
		last_error = "Bilibili 返回的数据不完整。"
		return {}
	return response

## Android：把 nav 请求交给系统网络栈代发；返回空字典表示原生通道不可用，调用方自行回落。
func _fetch_nav_via_android(cookie_header: String) -> Dictionary:
	var tree = Engine.get_main_loop() as SceneTree
	if tree == null:
		return {}
	var plugin = Engine.get_singleton("GDMusicBackgroundAudio")
	if plugin == null or not plugin.has_method("has_java_method"):
		return {}
	if not plugin.has_java_method("httpGetWithCookie"):
		return {}
	if not plugin.is_connected("media_control", _on_native_http_result):
		plugin.connect("media_control", _on_native_http_result)

	var request_id := "nav-%d" % Time.get_ticks_usec()
	_native_http_pending[request_id] = {"done": false, "body": ""}
	plugin.httpGetWithCookie("https://api.bilibili.com/x/web-interface/nav", request_id, cookie_header)

	var deadline := Time.get_ticks_msec() + 9000
	while Time.get_ticks_msec() < deadline:
		var snapshot: Dictionary = _native_http_pending.get(request_id, {})
		if snapshot.is_empty() or bool(snapshot.get("done", false)):
			break
		var tick: SceneTreeTimer = tree.create_timer(0.05)
		await tick.timeout

	var finished: Dictionary = _native_http_pending.get(request_id, {})
	_native_http_pending.erase(request_id)
	if finished.is_empty() or not bool(finished.get("done", false)):
		return {}
	var parsed = JSON.parse_string(str(finished.get("body", "")))
	if not (parsed is Dictionary):
		return {}
	var data: Dictionary = parsed.get("data", {}) if parsed.get("data") is Dictionary else {}
	return {
		"is_login": bool(data.get("isLogin", false)),
		"uname": str(data.get("uname", "")),
		"mid": _int_id(data.get("mid", 0)),
		"error": "",
	}

## 原生通道回包，格式 `http_result:<请求号>:<base64 body>:<base64 headers>`。
func _on_native_http_result(action: String) -> void:
	var prefix := "http_result:"
	if not action.begins_with(prefix):
		return
	var rest := action.substr(prefix.length())
	var split_at := rest.find(":")
	if split_at <= 0:
		return
	var request_id := rest.substr(0, split_at)
	if not _native_http_pending.has(request_id):
		return
	var payload := rest.substr(split_at + 1)
	# 关心的是 body：后面即便跟着 headers 段，也只取到第一个冒号之前。
	var body_at := payload.find(":")
	var body_b64 := payload if body_at < 0 else payload.substr(0, body_at)
	_native_http_pending[request_id] = {
		"done": true,
		"body": Marshalls.base64_to_utf8(body_b64),
	}
