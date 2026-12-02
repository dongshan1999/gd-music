class_name MusicAppDownloadManagementController
extends "res://assets/scripts/ui/music_app/controllers/music_app_controller_base.gd"

## 下载管理页控制器：只做数据聚合与动作（播放、打开目录、删除、去搜索）。

var last_error := ""

## 「以后都用已下载的」当前是否开启。
func is_prefer_existing_download() -> bool:
	var downloads = get_download_controller()
	return downloads != null and downloads.prefer_existing_download()

func set_prefer_existing_download(enabled: bool) -> void:
	var downloads = get_download_controller()
	if downloads == null:
		return
	downloads.set_prefer_existing_download(enabled)

func get_downloads() -> Array[MusicDownloadRecordData]:
	var downloads = get_download_controller()
	if downloads == null:
		last_error = "下载控制器不可用。"
		return []
	last_error = ""
	return downloads.get_records()

func has_downloads() -> bool:
	return not get_downloads().is_empty()

func get_total_bytes() -> int:
	var downloads = get_download_controller()
	if downloads == null:
		return 0
	return downloads.get_total_bytes()

## 占空间文案，供统计卡直接展示（"0 B" / "12.4 MB" / "1.2 GB"）。
func get_total_size_text() -> String:
	return format_bytes(get_total_bytes())

func get_download_directory() -> String:
	var downloads = get_download_controller()
	if downloads == null:
		return ""
	return downloads.get_download_directory()

func open_download_directory() -> void:
	var directory := get_download_directory()
	if directory.is_empty():
		last_error = "下载目录不可用。"
		return
	var result: Dictionary = DX.files.open_path(directory)
	if not bool(result.get("ok", false)):
		last_error = str(result.get("error", "无法打开下载目录。"))
		show_toast(last_error)

func remove_download(track_id: String) -> Dictionary:
	var downloads = get_download_controller()
	if downloads == null:
		last_error = "下载控制器不可用。"
		return {"ok": false, "error": last_error}
	var result: Dictionary = downloads.remove_download(track_id)
	last_error = str(result.get("error", ""))
	return result

## 直接播放已下载曲目：整个下载列表按当前顺序进播放队列，从点中的那首开始播。
## playlist_track_ids 为空时退化成只播这一首（兼容旧调用）。
func play_download(track_id: String, playlist_track_ids: Array[String] = []) -> bool:
	var normalized := track_id.strip_edges()
	if normalized.is_empty():
		return false
	if get_track_by_id(normalized) == null:
		last_error = "曲库里找不到这首歌，无法播放。"
		show_toast(last_error)
		return false
	var playback = get_playback_controller()
	if playback == null:
		last_error = "播放控制器不可用。"
		show_toast(last_error)
		return false
	var queue_ids: Array[String] = []
	for raw_id in playlist_track_ids:
		var trimmed := str(raw_id).strip_edges()
		if trimmed.is_empty() or queue_ids.has(trimmed):
			continue
		if get_track_by_id(trimmed) == null:
			continue
		queue_ids.append(trimmed)
	if queue_ids.is_empty():
		queue_ids.append(normalized)
	var queue_index := queue_ids.find(normalized)
	if queue_index < 0:
		queue_index = 0
	if not playback.set_playback_queue(queue_ids, queue_index):
		last_error = "无法加入播放队列。"
		show_toast(last_error)
		return false
	if not playback.play_queue_index(queue_index, true):
		last_error = "播放失败。"
		show_toast(last_error)
		return false
	show_popup(MusicAppPopupIds.PLAYER)
	return true

## 空态里的「去搜索音乐」：直达插件搜索页。
func open_plugin_browser() -> void:
	show_popup(MusicAppPopupIds.PLUGIN_BROWSER)

static func format_bytes(bytes: int) -> String:
	if bytes <= 0:
		return "0 B"
	if bytes < 1024:
		return "%d B" % bytes
	if bytes < 1024 * 1024:
		return "%.1f KB" % (float(bytes) / 1024.0)
	if bytes < 1024 * 1024 * 1024:
		return "%.1f MB" % (float(bytes) / (1024.0 * 1024.0))
	return "%.2f GB" % (float(bytes) / (1024.0 * 1024.0 * 1024.0))
