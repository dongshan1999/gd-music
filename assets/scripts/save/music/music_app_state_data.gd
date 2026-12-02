class_name MusicAppStateData
extends "res://dx/runtime/scripts/serializer/json_object.gd"

const PlaybackStateDataScript := preload("res://assets/scripts/save/music/music_app_playback_state_data.gd")

## 版本号必须保持不变：MusicAppSaveData.sanitize_payload() 用严格相等比对版本，
## 升版本会把旧存档里的整个 music 节点直接丢弃（曲目、歌单、下载记录全丢）。
## 新增字段对旧存档天然向后兼容（缺字段走默认值），因此按新增字段而不升版本。
const SAVE_VERSION := "0.0.2"
const SYSTEM_FAVORITE_PLAYLIST_ID := "__music_app.favorite_playlist__"
## 播放历史最多保留多少首曲目；超出时丢弃最久未播放的记录。
const PLAY_HISTORY_LIMIT := 500

enum PlaybackMode {
	LOOP_ALL,
	REPEAT_ONE,
	SHUFFLE
}

var version: String = SAVE_VERSION
var registered_version: String = ""
var registered_time: String = ""
var tracks: Array[TrackData] = []
var playlists: Array[PlaylistData] = []
var playback_state = PlaybackStateDataScript.new()
var plugin_search_history: Array[String] = []
var local_music_folders: Array[String] = []
## 已下载音乐索引；与 tracks 解耦，曲目被移除后下载文件仍保留。
var downloads: Array[MusicDownloadRecordData] = []

## 遇到同一首歌已经下载过时，默认直接复用已下载文件，不再重复下载。
var download_prefer_existing: bool = false
## 播放历史统计；与 tracks 解耦，按 track_id 聚合播放次数与最近播放时间。
## 进入存档时按「最近播放」降序排列，读档后无需再排一次。
var play_history: Array[MusicPlayHistoryData] = []
## 曲目 ID -> TrackData 的运行时索引，避免列表刷新时对全库做线性查找。
var _track_index: Dictionary = {}
var _track_index_size: int = -1
## 曲目 ID -> MusicDownloadRecordData 的运行时索引。
var _download_index: Dictionary = {}
var _download_index_size: int = -1

## 运行时索引不写入存档，避免存档体积翻倍。
func _get_save_ignored_fields() -> Array:
	return [
		"_track_index",
		"_track_index_size",
		"_download_index",
		"_download_index_size",
	]

static func is_system_favorite_playlist(playlist) -> bool:
	return playlist != null and playlist.title == SYSTEM_FAVORITE_PLAYLIST_ID

static func compare_versions(left: String, right: String) -> int:
	var left_parts := _parse_version_parts(left)
	var right_parts := _parse_version_parts(right)
	var max_size := maxi(left_parts.size(), right_parts.size())
	for index in max_size:
		var left_value := left_parts[index] if index < left_parts.size() else 0
		var right_value := right_parts[index] if index < right_parts.size() else 0
		if left_value < right_value:
			return -1
		if left_value > right_value:
			return 1
	return 0

static func _parse_version_parts(version_text: String) -> Array[int]:
	var result: Array[int] = []
	for part in version_text.strip_edges().split("."):
		result.append(int(part) if str(part).is_valid_int() else 0)
	return result

func _init() -> void:
	version = SAVE_VERSION
	registered_version = _get_current_app_version()
	registered_time = _get_current_time_string()
	tracks = _build_default_tracks()
	playlists = _build_default_playlists()
	playback_state = PlaybackStateDataScript.new()
	plugin_search_history = []
	local_music_folders = []
	downloads = []
	play_history = []
	normalize()

func normalize() -> void:
	version = SAVE_VERSION
	if registered_version.strip_edges().is_empty():
		registered_version = _get_current_app_version()
	if registered_time.strip_edges().is_empty():
		registered_time = _get_current_time_string()

	_normalize_tracks()
	var track_id_map := _build_track_id_map()
	_normalize_playlists(track_id_map)
	if playback_state == null:
		playback_state = PlaybackStateDataScript.new()
	playback_state.normalize(track_id_map, 0, playlists.size())
	var current_track := get_track_by_id(playback_state.selected_track_id)
	if current_track != null:
		playback_state.elapsed_seconds = clampi(playback_state.elapsed_seconds, 0, current_track.duration)
	plugin_search_history = _normalize_string_array(plugin_search_history, 10)
	local_music_folders = _normalize_path_array(local_music_folders)
	_normalize_downloads()
	_normalize_play_history()

func get_track_by_id(track_id: String) -> TrackData:
	var normalized_id := track_id.strip_edges()
	if normalized_id.is_empty():
		return null
	if _track_index_size != tracks.size():
		_rebuild_track_index()
	var cached: TrackData = _track_index.get(normalized_id)
	if cached != null and is_instance_valid(cached):
		return cached
	# 外部直接改写 track.id 会让索引失效，回退重建一次保证结果正确。
	_rebuild_track_index()
	return _track_index.get(normalized_id)

## 重建曲目 ID 索引。
func _rebuild_track_index() -> void:
	_track_index.clear()
	_track_index_size = tracks.size()
	for track in tracks:
		if track != null and not track.id.is_empty():
			_track_index[track.id] = track

func has_track_id(track_id: String) -> bool:
	return get_track_by_id(track_id) != null

func _normalize_tracks() -> void:
	var result: Array[TrackData] = []
	var seen_ids := {}
	for track in tracks:
		if track == null:
			continue
		track.normalize()
		if track.id.is_empty():
			track.id = TrackData.make_generated_id()
		if seen_ids.has(track.id):
			continue
		seen_ids[track.id] = true
		result.append(track)
	tracks = result
	_rebuild_track_index()

func _normalize_playlists(track_id_map: Dictionary) -> void:
	var result: Array[PlaylistData] = []
	var has_favorite_playlist := false
	for playlist in playlists:
		if playlist == null:
			continue
		# Plugin album/artist detail uses a transient playlist view; it must never
		# become a user playlist after save/reload.
		if playlist.mark == "__plugin_collection__":
			continue

		var is_favorite_playlist := is_system_favorite_playlist(playlist)
		if is_favorite_playlist:
			if has_favorite_playlist:
				continue
			has_favorite_playlist = true

		var cleaned_tracks: Array[String] = []
		for track_id in playlist.tracks:
			var normalized_id := str(track_id).strip_edges()
			if normalized_id.is_empty() or not track_id_map.has(normalized_id):
				continue
			if is_favorite_playlist and cleaned_tracks.has(normalized_id):
				continue
			cleaned_tracks.append(normalized_id)

		playlist.tracks = cleaned_tracks
		playlist.count = cleaned_tracks.size()
		if is_favorite_playlist:
			playlist.title = SYSTEM_FAVORITE_PLAYLIST_ID
			playlist.mark = ""
			playlist.deletable = false
		result.append(playlist)

	_ensure_default_favorite_playlist(result)
	playlists = result

func _normalize_string_array(source: Array, max_count: int = -1) -> Array[String]:
	var result: Array[String] = []
	for item in source:
		var text := str(item).strip_edges()
		if text.is_empty() or result.has(text):
			continue
		result.append(text)
		if max_count > 0 and result.size() >= max_count:
			break
	return result

func _normalize_path_array(source: Array) -> Array[String]:
	var result: Array[String] = []
	for item in source:
		var path := str(item).strip_edges().replace("\\", "/")
		if path.ends_with("/") and path.length() > 1 and not path.ends_with(":/"):
			path = path.left(path.length() - 1)
		if path.is_empty() or result.has(path):
			continue
		result.append(path)
	return result

## 读取某个曲目的下载记录。
func get_download_record(track_id: String) -> MusicDownloadRecordData:
	var normalized_id := track_id.strip_edges()
	if normalized_id.is_empty():
		return null
	if _download_index_size != downloads.size():
		_rebuild_download_index()
	return _download_index.get(normalized_id)

func has_download(track_id: String) -> bool:
	return get_download_record(track_id) != null

## 写入或替换一条下载记录（按 track_id 去重）。
func set_download_record(record: MusicDownloadRecordData) -> void:
	if record == null:
		return
	record.normalize()
	if record.track_id.is_empty():
		return
	for index in downloads.size():
		if downloads[index] != null and downloads[index].track_id == record.track_id:
			downloads[index] = record
			_rebuild_download_index()
			return
	downloads.append(record)
	_rebuild_download_index()

## 删除一条下载记录，返回被删除的记录（不存在时返回 null）。
func remove_download_record(track_id: String) -> MusicDownloadRecordData:
	var normalized_id := track_id.strip_edges()
	for index in downloads.size():
		var record := downloads[index]
		if record == null or record.track_id != normalized_id:
			continue
		downloads.remove_at(index)
		_rebuild_download_index()
		return record
	return null

func get_download_records() -> Array[MusicDownloadRecordData]:
	var result: Array[MusicDownloadRecordData] = []
	for record in downloads:
		if record != null:
			result.append(record)
	return result

func _rebuild_download_index() -> void:
	_download_index.clear()
	_download_index_size = downloads.size()
	for record in downloads:
		if record != null and not record.track_id.is_empty():
			_download_index[record.track_id] = record

func _normalize_downloads() -> void:
	var result: Array[MusicDownloadRecordData] = []
	var seen := {}
	for record in downloads:
		if record == null:
			continue
		record.normalize()
		if record.track_id.is_empty() or record.path.is_empty():
			continue
		if seen.has(record.track_id):
			continue
		seen[record.track_id] = true
		result.append(record)
	downloads = result
	_rebuild_download_index()

## 读取某首曲目的播放统计，没有记录时返回 null。
func get_play_history_entry(track_id: String) -> MusicPlayHistoryData:
	var normalized_id := track_id.strip_edges()
	if normalized_id.is_empty():
		return null
	for entry in play_history:
		if entry != null and entry.track_id == normalized_id:
			return entry
	return null

## 返回播放历史数组引用（已按最近播放降序）。
func get_play_history_entries() -> Array[MusicPlayHistoryData]:
	return play_history

## 记录一次起播：累计次数 +1、刷新最近播放时间，并移到数组最前。
## played_at 为 Unix 秒；传 -1 表示取当前系统时间（测试可注入固定值）。
func record_play(track_id: String, played_at: int = -1) -> MusicPlayHistoryData:
	var normalized_id := track_id.strip_edges()
	if normalized_id.is_empty():
		return null
	var timestamp := played_at if played_at > 0 else int(Time.get_unix_time_from_system())
	var entry := get_play_history_entry(normalized_id)
	if entry == null:
		entry = MusicPlayHistoryData.new()
		entry.track_id = normalized_id
		play_history.append(entry)
	entry.play_count += 1
	entry.last_played_at = maxi(entry.last_played_at, timestamp)
	# 保持「最近播放的最靠前」，读档后不必再排序。
	play_history.erase(entry)
	play_history.insert(0, entry)
	_trim_play_history()
	return entry

## 累计播放次数（只统计仍在资料库里的曲目，口径与历史页一致）。
func get_total_play_count(valid_track_ids: Dictionary = {}) -> int:
	var total := 0
	for entry in play_history:
		if entry == null:
			continue
		if not valid_track_ids.is_empty() and not valid_track_ids.has(entry.track_id):
			continue
		total += maxi(0, entry.play_count)
	return total

## 清空全部播放历史，返回被清掉的条数。
func clear_play_history() -> int:
	var removed := play_history.size()
	play_history.clear()
	return removed

func _trim_play_history() -> void:
	if play_history.size() <= PLAY_HISTORY_LIMIT:
		return
	# 数组按最近播放降序，末尾就是最久没听的，直接截断。
	play_history.resize(PLAY_HISTORY_LIMIT)

func _normalize_play_history() -> void:
	var result: Array[MusicPlayHistoryData] = []
	var seen := {}
	for entry in play_history:
		if entry == null:
			continue
		entry.normalize()
		if entry.track_id.is_empty() or seen.has(entry.track_id):
			continue
		seen[entry.track_id] = true
		result.append(entry)
	# 历史顺序以「最近播放时间」为准：旧存档没有做维持序，读档时补排一次。
	result.sort_custom(func(left: MusicPlayHistoryData, right: MusicPlayHistoryData) -> bool:
		return left.last_played_at > right.last_played_at
	)
	if result.size() > PLAY_HISTORY_LIMIT:
		result.resize(PLAY_HISTORY_LIMIT)
	play_history = result

func _build_track_id_map() -> Dictionary:
	var result := {}
	for track in tracks:
		if track != null and not track.id.is_empty():
			result[track.id] = true
	return result

func _clamp_index(index: int, size: int) -> int:
	if size <= 0:
		return 0
	return clampi(index, 0, size - 1)

func _build_default_tracks() -> Array[TrackData]:
	return []

func _build_default_playlists() -> Array[PlaylistData]:
	return [
		_make_playlist(SYSTEM_FAVORITE_PLAYLIST_ID, "", [], false)
	]

func _ensure_default_favorite_playlist(target_playlists: Array[PlaylistData]) -> void:
	var favorite_index := -1
	var favorite_playlist: PlaylistData = null
	for index in target_playlists.size():
		if not is_system_favorite_playlist(target_playlists[index]):
			continue
		favorite_index = index
		favorite_playlist = target_playlists[index]
		break

	if favorite_playlist == null:
		favorite_playlist = _make_playlist(SYSTEM_FAVORITE_PLAYLIST_ID, "", [], false)
	else:
		favorite_playlist.title = SYSTEM_FAVORITE_PLAYLIST_ID
		favorite_playlist.mark = ""
		favorite_playlist.deletable = false
		favorite_playlist.count = favorite_playlist.tracks.size()
		if favorite_index > 0:
			target_playlists.remove_at(favorite_index)

	if favorite_index != 0:
		target_playlists.insert(0, favorite_playlist)

func _make_playlist(
	title: String,
	mark: String,
	track_ids: Array[String],
	deletable: bool
) -> PlaylistData:
	var playlist := PlaylistData.new()
	playlist.title = title
	playlist.mark = mark
	var copied_tracks: Array[String] = []
	for track_id in track_ids:
		copied_tracks.append(track_id)
	playlist.tracks = copied_tracks
	playlist.count = copied_tracks.size()
	playlist.deletable = deletable
	return playlist

func _get_current_app_version() -> String:
	return str(ProjectSettings.get_setting("application/config/version", ""))

func _get_current_time_string() -> String:
	return Time.get_datetime_string_from_system()
