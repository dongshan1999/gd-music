class_name MusicAppMiniPlayerView
extends Panel

const MusicAppScriptPathsType := preload("res://assets/scripts/constants/music_app_script_paths.gd")
const MusicAppIconsType := preload("res://assets/scripts/constants/music_app_icons.gd")
const PlaybackStartedEventScript := preload(MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_STARTED_EVENT)
const PlaybackFinishedEventScript := preload(MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_FINISHED_EVENT)
const PlaybackProgressChangedEventScript := preload(
	MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_PROGRESS_CHANGED_EVENT
)
const PlaybackQueueChangedEventScript := preload(
	MusicAppScriptPathsType.MUSIC_APP_PLAYBACK_QUEUE_CHANGED_EVENT
)
const REMOTE_ARTWORK_TIMEOUT_SECONDS := 10.0
const DEFAULT_COVER_BG := Color(0.203922, 0.215686, 0.247059, 1)
const DEFAULT_COVER_FG := Color(0.968627, 0.968627, 0.972549, 1)

var _controller: MusicAppShowcaseController
var _mini_player_controller: MusicAppMiniPlayerController
var _is_bound := false
var _artwork_source := ""
var _artwork_request_id := 0
var _artwork_texture_cache := {}
## 当前已渲染的「曲目 + 封面来源」标识，用于避免每秒进度刷新时重建封面。
var _artwork_key := ""

@onready var mini_cover_panel: Panel = %MiniCoverPanel
@onready var mini_cover_texture_rect: TextureRect = %MiniCoverTextureRect
@onready var mini_cover_icon_rect: TextureRect = %MiniCoverIconRect
@onready var mini_track_label: Label = %MiniTrackLabel
@onready var mini_artist_label: Label = %MiniArtistLabel
@onready var mini_play_ring: Control = %MiniPlayRing
@onready var mini_play_button: Button = %MiniPlayButton
@onready var mini_list_button: Button = %MiniListButton
@onready var mini_open_button: Button = %MiniOpenButton

## 注入迷你播放器控制器并完成首次绑定与渲染。
func setup(controller: MusicAppShowcaseController) -> void:
	_controller = controller
	_mini_player_controller = MusicAppMiniPlayerController.new(controller)
	bind()
	refresh()

## 绑定迷你播放器按钮事件。
func bind() -> void:
	if _is_bound:
		return
	_is_bound = true
	$Margin/Row/MiniPlaySlot.item_rect_changed.connect(_update_open_hit_area)
	_update_open_hit_area.call_deferred()

	mini_play_button.pressed.connect(_toggle_playback)
	mini_list_button.pressed.connect(_show_playback_queue)
	mini_open_button.pressed.connect(_open_player_from_current)
	DX.signals.subscribe(PlaybackStartedEventScript, _on_playback_started)
	DX.signals.subscribe(PlaybackFinishedEventScript, _on_playback_finished)
	DX.signals.subscribe(PlaybackProgressChangedEventScript, _on_playback_progress_changed)
	DX.signals.subscribe(PlaybackQueueChangedEventScript, _on_playback_queue_changed)

func _update_open_hit_area() -> void:
	# Stop before the play control, even after container layout or window resize.
	mini_open_button.offset_right = $Margin/Row/MiniPlaySlot.global_position.x - global_position.x - size.x - 6.0

## 根据当前播放状态刷新迷你播放器文案、图标和封面。
func refresh() -> void:
	if _controller == null:
		return

	if not _mini_player_controller.has_tracks():
		_reset_cover_state()
		mini_track_label.text = tr("music_app.mini_player.empty")
		mini_artist_label.text = tr("music_app.ui.mini_hint")
		mini_play_ring.progress = 0.0
		MusicAppIconsType.apply_icon_button(mini_play_button, MusicAppIconsType.PLAY, false, false)
		return

	var track: TrackData = _mini_player_controller.get_current_track()
	_refresh_cover(track)
	var display_title := track.get_display_title()
	mini_track_label.text = display_title if not display_title.is_empty() else tr("music_app.player.empty_title")
	mini_artist_label.text = _mini_player_controller.get_track_display_artist(track)
	mini_play_ring.progress = _mini_player_controller.get_playback_progress_ratio()
	MusicAppIconsType.apply_icon_button(
		mini_play_button,
		MusicAppIconsType.PAUSE
		if _mini_player_controller.is_playing()
		else MusicAppIconsType.PLAY,
		false,
		false
	)

func _toggle_playback() -> void:
	if not _mini_player_controller.has_tracks():
		return
	_mini_player_controller.toggle_playback()
	refresh()

func _show_playback_queue() -> void:
	# 队列被清空后也要能打开弹窗，用弹窗里的空态告诉用户「确实清掉了」，
	# 而不是让列表按钮变成点了没反应。
	_mini_player_controller.show_playback_queue()

func _open_player_from_current() -> void:
	_mini_player_controller.open_player_page()

func _exit_tree() -> void:
	DX.signals.unsubscribe(PlaybackStartedEventScript, _on_playback_started)
	DX.signals.unsubscribe(PlaybackFinishedEventScript, _on_playback_finished)
	DX.signals.unsubscribe(PlaybackProgressChangedEventScript, _on_playback_progress_changed)
	DX.signals.unsubscribe(PlaybackQueueChangedEventScript, _on_playback_queue_changed)

func _on_playback_started(_event: MusicAppPlaybackStartedEvent) -> void:
	refresh()

func _on_playback_finished(_event: MusicAppPlaybackFinishedEvent) -> void:
	refresh()

func _on_playback_progress_changed(_event: MusicAppPlaybackProgressChangedEvent) -> void:
	refresh()

func _on_playback_queue_changed(_event: MusicAppPlaybackQueueChangedEvent) -> void:
	refresh()

## 刷新当前曲目的封面展示，必要时触发异步加载。
##
## 这个方法每秒都会被进度事件调到一次，所以只有「曲目 + 封面来源」真正变化时才重建，
## 否则会把已经显示出来的封面每秒清空一次。
func _refresh_cover(track: TrackData) -> void:
	if track == null:
		_reset_cover_state()
		return

	var source := _mini_player_controller.get_track_artwork_source(track)
	var artwork_key := "%s|%s" % [track.id, source]
	if artwork_key == _artwork_key:
		return
	_artwork_key = artwork_key
	_artwork_source = source
	_artwork_request_id += 1

	mini_cover_texture_rect.texture = null
	mini_cover_texture_rect.visible = false
	if source.is_empty():
		_apply_cover_placeholder(track)
		return

	if _artwork_texture_cache.has(source):
		_display_cover_texture(_artwork_texture_cache[source])
		return
	_apply_cover_placeholder(track)
	_load_cover_artwork(source, _artwork_request_id)

## 重置封面到默认占位状态。
func _reset_cover_state() -> void:
	_artwork_source = ""
	_artwork_key = ""
	mini_cover_texture_rect.texture = null
	mini_cover_texture_rect.visible = false
	mini_cover_icon_rect.visible = true
	_apply_cover_colors(DEFAULT_COVER_BG, DEFAULT_COVER_FG)

## 根据当前曲目主色与标记生成封面占位样式。
func _apply_cover_placeholder(_track: TrackData) -> void:
	mini_cover_icon_rect.visible = true
	_apply_cover_colors(DEFAULT_COVER_BG, DEFAULT_COVER_FG)

## 更新封面背景色和占位文字色。
func _apply_cover_colors(background_color: Color, foreground_color: Color) -> void:
	var panel_style := mini_cover_panel.get_theme_stylebox("panel")
	if panel_style is StyleBoxFlat:
		var style_copy := (panel_style as StyleBoxFlat).duplicate() as StyleBoxFlat
		style_copy.bg_color = background_color
		mini_cover_panel.add_theme_stylebox_override("panel", style_copy)
	mini_cover_icon_rect.modulate = foreground_color

## 将成功解析到的封面纹理应用到界面。
func _display_cover_texture(texture: Texture2D) -> void:
	if texture == null:
		mini_cover_texture_rect.texture = null
		mini_cover_texture_rect.visible = false
		mini_cover_icon_rect.visible = true
		return

	mini_cover_texture_rect.texture = texture
	mini_cover_texture_rect.visible = true
	mini_cover_icon_rect.visible = false

## 异步加载指定来源的封面，并校验请求是否仍然有效。
func _load_cover_artwork(source: String, request_id: int) -> void:
	var texture := await _resolve_cover_texture(source, request_id)
	if request_id != _artwork_request_id or source != _artwork_source:
		return
	if texture == null:
		return
	_artwork_texture_cache[source] = texture
	_display_cover_texture(texture)

## 按来源类型选择本地加载或远程下载封面纹理。
func _resolve_cover_texture(source: String, request_id: int) -> Texture2D:
	if source.begins_with("http://") or source.begins_with("https://"):
		return await _load_remote_cover_texture(source, request_id)
	return _load_local_cover_texture(source)

## 从本地图片路径读取封面纹理。
func _load_local_cover_texture(path: String) -> Texture2D:
	if path.is_empty() or not FileAccess.file_exists(path):
		return null
	var image := Image.load_from_file(path)
	if image == null or image.is_empty():
		return null
	return ImageTexture.create_from_image(image)

## 通过 HTTP 请求下载远程封面，并在返回后校验请求上下文。
func _load_remote_cover_texture(url: String, request_id: int) -> Texture2D:
	if _mini_player_controller == null:
		return null

	var body: PackedByteArray = await _mini_player_controller.fetch_remote_bytes(url)
	if request_id != _artwork_request_id or url != _artwork_source:
		return null
	if body.is_empty():
		return null

	return _load_texture_from_buffer(body, url)

## 根据资源后缀或兜底尝试，将二进制图片数据解码成纹理。
func _load_texture_from_buffer(buffer: PackedByteArray, source: String) -> Texture2D:
	var image := Image.new()
	var lower_source := source.to_lower()
	var err := ERR_FILE_UNRECOGNIZED

	if lower_source.ends_with(".png"):
		err = image.load_png_from_buffer(buffer)
	elif lower_source.ends_with(".jpg") or lower_source.ends_with(".jpeg"):
		err = image.load_jpg_from_buffer(buffer)
	elif lower_source.ends_with(".webp"):
		err = image.load_webp_from_buffer(buffer)
	else:
		for loader in [
			func() -> int: return image.load_png_from_buffer(buffer),
			func() -> int: return image.load_jpg_from_buffer(buffer),
			func() -> int: return image.load_webp_from_buffer(buffer),
		]:
			err = loader.call()
			if err == OK:
				break

	if err != OK or image.is_empty():
		return null
	return ImageTexture.create_from_image(image)
