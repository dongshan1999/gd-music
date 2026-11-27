class_name MusicAppScriptPaths
extends RefCounted

## 只保留真实被脚本引用的路径常量。
## 场景文件（.tscn）通过 ExtResource 直接引用资源路径，不经过这里。
## 未引用的常量由 assets/tests/music_app/music_app_static_refs_test.tscn 守卫。

# 全局控制器
const MUSIC_APP_PLAYBACK_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_playback_controller.gd"
const MUSIC_APP_PLAYBACK_STATE_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_audio_controller.gd"
const MUSIC_APP_PLAYLIST_STATE_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_playlist_state_controller.gd"
const MUSIC_APP_HISTORY_STATE_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_history_state_controller.gd"
const MUSIC_APP_POPUP_ROUTER_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_popup_router_controller.gd"
const MUSIC_APP_PLUGIN_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_plugin_controller.gd"
const MUSIC_APP_DOWNLOAD_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_download_controller.gd"

# 页面控制器
const MUSIC_APP_PLAYBACK_QUEUE_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/music_app_playback_queue_controller.gd"
const MUSIC_APP_SETTINGS_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/music_app_settings_controller.gd"
const MUSIC_APP_PLUGIN_MANAGEMENT_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/music_app_plugin_management_controller.gd"
const MUSIC_APP_DOWNLOAD_MANAGEMENT_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/music_app_download_management_controller.gd"

# 事件
const MUSIC_APP_PLAYBACK_STARTED_EVENT := "res://assets/scripts/ui/music_app/events/music_app_playback_started_event.gd"
const MUSIC_APP_PLAYBACK_FINISHED_EVENT := "res://assets/scripts/ui/music_app/events/music_app_playback_finished_event.gd"
const MUSIC_APP_PLAYBACK_PROGRESS_CHANGED_EVENT := "res://assets/scripts/ui/music_app/events/music_app_playback_progress_changed_event.gd"
const MUSIC_APP_PLAYBACK_QUEUE_CHANGED_EVENT := "res://assets/scripts/ui/music_app/events/music_app_playback_queue_changed_event.gd"

# 视图脚本
const MUSIC_APP_HOME_FEATURE_CARD_VIEW := "res://assets/scripts/ui/music_app/views/home/music_app_home_feature_card.gd"
const MUSIC_APP_PLAYBACK_QUEUE_ROW_VIEW := "res://assets/scripts/ui/music_app/views/playback_queue/music_app_playback_queue_row.gd"

# 数据
const TRACK_DATA := "res://assets/scripts/save/music/track_data.gd"

# 场景路径
const HOME_PLAYLIST_ROW := "res://assets/scenes/ui/music_app/home/home_playlist_row.tscn"
const LOCAL_MUSIC_ROW := "res://assets/scenes/ui/music_app/local_music/local_music_row.tscn"
const HISTORY_ROW := "res://assets/scenes/ui/music_app/history/history_row.tscn"
const LOCAL_SCAN_FOLDER_ROW := "res://assets/scenes/ui/music_app/local_scan/local_music_scan_folder_row.tscn"
const PLUGIN_BROWSER_HISTORY_TAG := "res://assets/scenes/ui/music_app/plugin_browser/plugin_history_tag.tscn"
const PLUGIN_BROWSER_SEARCH_TAB := "res://assets/scenes/ui/music_app/plugin_browser/plugin_search_tab.tscn"
const PLUGIN_BROWSER_RESULT_ROW := "res://assets/scenes/ui/music_app/plugin_browser/plugin_result_row.tscn"
const PLUGIN_MANAGEMENT_ITEM := "res://assets/scenes/ui/music_app/settings/music_app_plugin_management_item.tscn"
const DOWNLOAD_ROW := "res://assets/scenes/ui/music_app/settings/music_app_download_row.tscn"
const PLAYBACK_QUEUE_ROW := "res://assets/scenes/ui/music_app/playback_queue/playback_queue_row.tscn"
const PLAYLIST_SONG_ROW := "res://assets/scenes/ui/music_app/playlist/playlist_song_row.tscn"
