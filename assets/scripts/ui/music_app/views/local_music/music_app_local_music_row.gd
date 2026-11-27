class_name MusicAppLocalMusicRow
extends Panel

## 「已下载」标签的配色：比中性灰更有状态感，但不抢洋红强调色。
const BADGE_BG := Color(0.121569, 0.207843, 0.219608, 1.0)
const BADGE_TEXT_COLOR := Color(0.588235, 0.839216, 0.807843, 1.0)

signal play_requested(index: int)

var _is_bound := false
var _slot_index := -1

var _index_label: Label
var _title_label: Label
var _subtitle_label: Label
var _source_chip: Panel
var _source_label: Label
var _open_button: Button
var _chip_default_style: StyleBox
var _badge_style: StyleBoxFlat

func setup() -> void:
	if _is_bound:
		return
	_is_bound = true

	_index_label = $Margin/Row/IndexLabel
	_title_label = $Margin/Row/Info/TitleLabel
	_subtitle_label = $Margin/Row/Info/SubtitleLabel
	_source_chip = $Margin/Row/SourceChip
	_source_label = $Margin/Row/SourceChip/Margin/SourceLabel
	_open_button = $OpenButton
	_chip_default_style = _source_chip.get_theme_stylebox("panel")

	_open_button.pressed.connect(_on_open_pressed)

## badge 非空时覆盖来源 chip 文案（例如已下载曲目显示「已下载」）。
func configure(slot_index: int, track: TrackData, badge: String = "") -> void:
	setup()
	if track == null:
		visible = false
		return
	_slot_index = slot_index
	_index_label.text = str(slot_index + 1)
	var display_title := track.get_display_title()
	_title_label.text = display_title if not display_title.is_empty() else "未知曲目"
	_subtitle_label.text = _build_subtitle(track)
	var chip_text := badge.strip_edges()
	var is_badge := not chip_text.is_empty()
	if not is_badge:
		chip_text = track.source if not track.source.is_empty() else "LOCAL"
	_source_label.text = chip_text
	_apply_chip_style(is_badge)

func _apply_chip_style(is_badge: bool) -> void:
	if is_badge:
		if _badge_style == null:
			_badge_style = StyleBoxFlat.new()
			_badge_style.bg_color = BADGE_BG
			_badge_style.set_corner_radius_all(999)
		_source_chip.add_theme_stylebox_override("panel", _badge_style)
		_source_label.add_theme_color_override("font_color", BADGE_TEXT_COLOR)
		return
	if _chip_default_style != null:
		_source_chip.add_theme_stylebox_override("panel", _chip_default_style)
	else:
		_source_chip.remove_theme_stylebox_override("panel")
	_source_label.remove_theme_color_override("font_color")

func _build_subtitle(track: TrackData) -> String:
	var subtitle := track.artist
	if not track.subtitle.is_empty() and track.subtitle != track.artist:
		subtitle = "%s - %s" % [subtitle, track.subtitle] if not subtitle.is_empty() else track.subtitle
	if subtitle.is_empty():
		subtitle = tr("music_app.track.local_file") if not track.file_path.is_empty() else "已下载到本地"
	return subtitle

func _on_open_pressed() -> void:
	if _slot_index < 0:
		return
	play_requested.emit(_slot_index)
