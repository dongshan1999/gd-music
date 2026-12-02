extends Control
## 音频后端能力契约守卫。
##
## 背景：接管态下 controller 直接对 `player`（AudioBackend 的子类）调用列表方法。
## libmpv 后端曾经漏实现 play_playlist_index，运行时点队列里另一首才会报
## `Invalid call`；而 music_app_playlist_wiring_test 里的 FakePlaylistBackend
## 自己实现了同名方法，所以那个测试永远是绿的。
##
## 这里把「源码里出现过的调用 → 两个后端都必须实现」钉成断言，新增列表能力
## 时只要有一边忘了实现，这个测试就会红。
##
## 运行：
##   HOME=/tmp/godot-home godot --headless --path . \
##     res://assets/tests/music_app/music_app_backend_api_test.tscn
##
## 退出码 0 = 全过。

const AUDIO_BACKEND := "res://assets/scripts/ui/music_app/audio/audio_backend.gd"
const LIBMPV_BACKEND := "res://assets/scripts/ui/music_app/audio/libmpv_audio_backend.gd"
const AUDIO_CONTROLLER := "res://assets/scripts/ui/music_app/controllers/global/music_app_audio_controller.gd"
const PLAYLIST_WIRING_TEST := "res://assets/tests/music_app/music_app_playlist_wiring_test.gd"

const PLAYLIST_API := [
	"supports_playlist",
	"is_playlist_active",
	"get_playlist_position",
	"get_playlist_count",
	"play_playlist_index",
	"append_to_playlist",
	"clear_playlist",
	"set_playlist_mode",
]

var _failures: Array[String] = []

func _ready() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	if condition:
		print("[backend_api] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[backend_api] FAIL  %s" % message)

func _method_names(script_path: String) -> Array[String]:
	var names: Array[String] = []
	var script: Script = load(script_path)
	if script == null:
		return names
	for method in script.get_script_method_list():
		names.append(str(method.get("name", "")))
	return names

func _read_source(path: String) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var text := file.get_as_text()
	file.close()
	return text

func _run() -> void:
	var base_methods := _method_names(AUDIO_BACKEND)
	var mpv_methods := _method_names(LIBMPV_BACKEND)
	_check(not base_methods.is_empty(), "能读到 AudioBackend 的方法表")
	_check(not mpv_methods.is_empty(), "能读到 LibmpvAudioBackend 的方法表")

	for api in PLAYLIST_API:
		_check(base_methods.has(api), "AudioBackend 定义了 %s()" % api)
		_check(mpv_methods.has(api), "LibmpvAudioBackend 实现了 %s()" % api)

	# controller 里实际调用过的列表方法，必须两个后端都有实现。
	var controller_source := _read_source(AUDIO_CONTROLLER)
	_check(not controller_source.is_empty(), "能读到 audio controller 源码")
	var regex := RegEx.create_from_string("\\b(?:audio_player|active_player|player)\\.([a-z_]+)\\(")
	var used := {}
	for found in regex.search_all(controller_source):
		used[found.get_string(1)] = true

	var called_playlist_api: Array[String] = []
	for api in PLAYLIST_API:
		if used.has(api):
			called_playlist_api.append(api)
	_check(
		not called_playlist_api.is_empty(),
		"controller 确实调用了列表接口（否则本测试没有意义）"
	)
	for api in called_playlist_api:
		_check(mpv_methods.has(api), "controller 调用的 %s() 在 LibmpvAudioBackend 上存在" % api)

	# 假后端也必须覆盖同一套接口，否则接线测试会在假象上变绿。
	var wiring_source := _read_source(PLAYLIST_WIRING_TEST)
	_check(not wiring_source.is_empty(), "能读到 playlist wiring 测试源码")
	for api in PLAYLIST_API:
		_check(
			wiring_source.contains("func %s(" % api),
			"FakePlaylistBackend 实现了 %s()" % api
		)

	_finish()

func _finish() -> void:
	for failure in _failures:
		printerr("[backend_api] failure: %s" % failure)
	print("Music app backend api tests: %s failures" % _failures.size())
	get_tree().quit(OK if _failures.is_empty() else FAILED)
