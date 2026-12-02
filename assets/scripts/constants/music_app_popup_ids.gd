class_name MusicAppPopupIds
extends RefCounted

## 音乐应用自己的弹窗 id 与场景登记。DX 框架不再认识这些 id。

const HOME := &"music_app.home"
const PLAYLIST := &"music_app.playlist"
const PLAYER := &"music_app.player"
const PLAYBACK_QUEUE := &"music_app.playback_queue"
const LOCAL_MUSIC := &"music_app.local_music"
const LOCAL_SCAN := &"music_app.local_scan"
const PLUGIN_BROWSER := &"music_app.plugin_browser"
const SETTINGS := &"music_app.settings"
const PLUGIN_MANAGEMENT := &"music_app.plugin_management"
const PLUGIN_FILE_PICKER := &"music_app.plugin_file_picker"
const DOWNLOAD_MANAGEMENT := &"music_app.download_management"
const TRACK_EDIT := &"music_app.track_edit"
const BILIBILI_LOGIN := &"music_app.bilibili_login"
const HISTORY := &"music_app.history"
const TITLE_RULES := &"music_app.title_rules"
const RULE_PICKER := &"music_app.rule_picker"
const DOWNLOAD_DUPLICATE := &"music_app.download_duplicate"

static var _registered := false

static func register_all() -> void:
	if _registered:
		return
	_registered = true
	DX_PopupRegistry.register(HOME, preload("res://assets/scenes/ui/music_app/home/music_app_home_page.tscn"))
	DX_PopupRegistry.register(PLAYLIST, preload("res://assets/scenes/ui/music_app/playlist/music_app_playlist_page.tscn"))
	DX_PopupRegistry.register(PLAYER, preload("res://assets/scenes/ui/music_app/player/music_app_player_page.tscn"))
	DX_PopupRegistry.register(PLAYBACK_QUEUE, preload("res://assets/scenes/ui/music_app/playback_queue/music_app_playback_queue_popup.tscn"))
	DX_PopupRegistry.register(LOCAL_MUSIC, preload("res://assets/scenes/ui/music_app/local_music/music_app_local_music_page.tscn"))
	DX_PopupRegistry.register(LOCAL_SCAN, preload("res://assets/scenes/ui/music_app/local_scan/music_app_local_scan_page.tscn"))
	DX_PopupRegistry.register(PLUGIN_BROWSER, preload("res://assets/scenes/ui/music_app/plugin_browser/music_app_plugin_browser_page.tscn"))
	DX_PopupRegistry.register(SETTINGS, preload("res://assets/scenes/ui/music_app/settings/music_app_settings_page.tscn"))
	DX_PopupRegistry.register(PLUGIN_MANAGEMENT, preload("res://assets/scenes/ui/music_app/settings/music_app_plugin_management_page.tscn"))
	DX_PopupRegistry.register(PLUGIN_FILE_PICKER, preload("res://assets/scenes/ui/music_app/settings/music_app_plugin_file_picker_page.tscn"))
	DX_PopupRegistry.register(DOWNLOAD_MANAGEMENT, preload("res://assets/scenes/ui/music_app/settings/music_app_download_management_page.tscn"))
	DX_PopupRegistry.register(TRACK_EDIT, preload("res://assets/scenes/popup/music_app_track_edit_popup.tscn"))
	DX_PopupRegistry.register(BILIBILI_LOGIN, preload("res://assets/scenes/popup/music_app_bilibili_login_popup.tscn"))
	DX_PopupRegistry.register(HISTORY, preload("res://assets/scenes/ui/music_app/history/music_app_history_page.tscn"))
	DX_PopupRegistry.register(TITLE_RULES, preload("res://assets/scenes/ui/music_app/settings/music_app_title_rules_page.tscn"))
	DX_PopupRegistry.register(RULE_PICKER, preload("res://assets/scenes/popup/music_app_rule_picker_popup.tscn"))
	DX_PopupRegistry.register(DOWNLOAD_DUPLICATE, preload("res://assets/scenes/popup/music_app_download_duplicate_popup.tscn"))
