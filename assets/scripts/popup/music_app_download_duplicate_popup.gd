class_name MusicAppDownloadDuplicatePopup
extends "res://assets/scripts/ui/music_app/music_app_page.gd"

## 同一首歌已经下载过时，让玩家在「复用已有文件」和「再下一份」之间选。
## 左上角返回等同于取消：什么都不做，直接关掉。

@onready var back_button: Button = %DuplicateBackButton
@onready var message_label: Label = %MessageLabel
@onready var reuse_button: Button = %ReuseButton
@onready var download_new_button: Button = %DownloadNewButton

var _on_reuse := Callable()
var _on_download_new := Callable()
var _is_bound := false

func setup(_controller) -> void:
	bind()

func bind() -> void:
	if _is_bound:
		return
	_is_bound = true
	back_button.pressed.connect(_on_back_pressed)
	reuse_button.pressed.connect(_on_reuse_pressed)
	download_new_button.pressed.connect(_on_download_new_pressed)

## record_name 是已下载那份的显示名，source 是插件 id（可为空）。
func open_for(record_name: String, source: String, on_reuse: Callable, on_download_new: Callable) -> void:
	bind()
	_on_reuse = on_reuse
	_on_download_new = on_download_new
	var text := "曲库里已经有一份「%s」" % record_name
	if not source.is_empty():
		text = "%s（来源 %s）" % [text, source]
	message_label.text = "%s。要怎么做？" % text

func _on_back_pressed() -> void:
	close_popup()

func _on_reuse_pressed() -> void:
	var callback := _on_reuse
	close_popup()
	if callback.is_valid():
		callback.call()

func _on_download_new_pressed() -> void:
	var callback := _on_download_new
	close_popup()
	if callback.is_valid():
		callback.call()
