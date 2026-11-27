class_name DownloadProgressRing
extends Control

## 播放页下载按钮的进度指示：静态图标、环形确定进度、不确定旋转弧与失败提示。
## 只负责绘制，点击交互交给叠加在上面的透明 Button。

enum Mode {
	ICON,
	PROGRESS,
	INDETERMINATE,
	FAILED,
}

## 绘制尺寸与播放页 44×44 的按钮槽位匹配。
const ICON_PIXEL_SIZE := 22.0
const PROGRESS_ICON_PIXEL_SIZE := 13.0
const RING_WIDTH := 2.5
const RING_MARGIN := 4.5
const ARC_SEGMENTS := 64
const INDETERMINATE_ARC := TAU * 0.24
const INDETERMINATE_SPEED := 2.4
const PROGRESS_TWEEN_SECONDS := 0.18

@export var icon: Texture2D:
	set(value):
		icon = value
		queue_redraw()

@export var track_color := Color(1.0, 1.0, 1.0, 0.12):
	set(value):
		track_color = value
		queue_redraw()

@export var progress_color := Color(0.968627, 0.968627, 0.972549, 1.0):
	set(value):
		progress_color = value
		queue_redraw()

@export var failed_color := Color(0.98, 0.45, 0.45, 1.0):
	set(value):
		failed_color = value
		queue_redraw()

var _mode := Mode.ICON
var _display_progress := 0.0
var _sweep := -PI * 0.5
var _progress_tween: Tween

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	set_process(false)
	resized.connect(queue_redraw)

## 显示静态图标：未下载的下载图标、已下载的对勾。
func show_icon(value: Texture2D) -> void:
	_stop_progress_tween()
	_mode = Mode.ICON
	icon = value
	_display_progress = 0.0
	set_process(false)
	queue_redraw()

## 显示确定进度环；图标缩小放在圆环中心。
func show_progress(ratio: float, value: Texture2D) -> void:
	var clamped := clampf(ratio, 0.0, 1.0)
	_mode = Mode.PROGRESS
	icon = value
	set_process(false)
	if not is_inside_tree():
		_display_progress = clamped
		queue_redraw()
		return
	if is_equal_approx(clamped, _display_progress):
		return
	_stop_progress_tween()
	_progress_tween = create_tween()
	_progress_tween.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	_progress_tween.tween_method(_set_display_progress, _display_progress, clamped, PROGRESS_TWEEN_SECONDS)

## 服务器没给总大小时，用一段旋转弧表达"仍在进行"。
func show_indeterminate(value: Texture2D) -> void:
	_stop_progress_tween()
	_mode = Mode.INDETERMINATE
	icon = value
	_display_progress = 0.0
	set_process(true)
	queue_redraw()

## 失败时画整圈红色提示，图标变红，便于用户重试。
func show_failed(value: Texture2D) -> void:
	_stop_progress_tween()
	_mode = Mode.FAILED
	icon = value
	_display_progress = 1.0
	set_process(false)
	queue_redraw()

func _process(delta: float) -> void:
	if _mode != Mode.INDETERMINATE:
		set_process(false)
		return
	_sweep = fposmod(_sweep + delta * INDETERMINATE_SPEED, TAU)
	queue_redraw()

func _draw() -> void:
	var center := size * 0.5
	var radius := minf(size.x, size.y) * 0.5 - RING_MARGIN
	if radius <= RING_WIDTH:
		return
	match _mode:
		Mode.ICON:
			_draw_icon(center, ICON_PIXEL_SIZE, Color.WHITE)
		Mode.PROGRESS:
			_draw_track(center, radius)
			if _display_progress > 0.0:
				_draw_arc_ring(
					center,
					radius,
					-PI * 0.5,
					-PI * 0.5 + TAU * _display_progress,
					progress_color
				)
			_draw_icon(center, PROGRESS_ICON_PIXEL_SIZE, Color(1.0, 1.0, 1.0, 0.86))
		Mode.INDETERMINATE:
			_draw_track(center, radius)
			_draw_arc_ring(center, radius, _sweep, _sweep + INDETERMINATE_ARC, progress_color)
			_draw_icon(center, PROGRESS_ICON_PIXEL_SIZE, Color(1.0, 1.0, 1.0, 0.86))
		Mode.FAILED:
			_draw_arc_ring(center, radius, -PI * 0.5, PI * 1.5, failed_color)
			_draw_icon(center, PROGRESS_ICON_PIXEL_SIZE, failed_color)

func _draw_track(center: Vector2, radius: float) -> void:
	draw_arc(center, radius, 0.0, TAU, ARC_SEGMENTS, track_color, RING_WIDTH, true)

func _draw_arc_ring(center: Vector2, radius: float, from_angle: float, to_angle: float, color: Color) -> void:
	var sweep := to_angle - from_angle
	if sweep <= 0.0:
		return
	if sweep >= TAU - 0.001:
		draw_arc(center, radius, 0.0, TAU, ARC_SEGMENTS, color, RING_WIDTH, true)
		return
	var segments := maxi(8, int(ceilf(ARC_SEGMENTS * (sweep / TAU))))
	draw_arc(center, radius, from_angle, to_angle, segments, color, RING_WIDTH, true)
	# draw_arc 没有圆头，用两个小圆补上，环线端点才不显得被切断。
	var cap_radius := RING_WIDTH * 0.5
	draw_circle(_point_on_circle(center, radius, from_angle), cap_radius, color)
	draw_circle(_point_on_circle(center, radius, to_angle), cap_radius, color)

func _draw_icon(center: Vector2, pixel_size: float, color: Color) -> void:
	if icon == null:
		return
	var half := pixel_size * 0.5
	draw_texture_rect(icon, Rect2(center - Vector2(half, half), Vector2(pixel_size, pixel_size)), false, color)

func _point_on_circle(center: Vector2, radius: float, angle: float) -> Vector2:
	return center + Vector2(cos(angle), sin(angle)) * radius

func _set_display_progress(value: float) -> void:
	_display_progress = value
	queue_redraw()

func _stop_progress_tween() -> void:
	if _progress_tween != null and _progress_tween.is_valid():
		_progress_tween.kill()
	_progress_tween = null
