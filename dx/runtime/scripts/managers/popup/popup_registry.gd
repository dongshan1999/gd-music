class_name DX_PopupRegistry
extends RefCounted

## 框架侧只登记通用弹窗；应用弹窗由应用在进入场景树时通过 register() 注册。
## 用 StringName 而不是 int 枚举，避免不同模块的 id 都从 0 开始互相撞值。

const COMMON_DIALOG := &"dx.common_dialog"
const COMMON_TOAST := &"dx.common_toast"
const DX_DEBUG := &"dx.debug"

static var _scenes: Dictionary = {
	COMMON_DIALOG: preload("res://assets/scenes/popup/common_dialog_popup.tscn"),
	COMMON_TOAST: preload("res://assets/scenes/popup/common_toast_popup.tscn"),
	DX_DEBUG: preload("res://dx/runtime/scenes/debug/dx_debug_popup.tscn"),
}

static func register(popup_id: StringName, scene: PackedScene) -> void:
	if popup_id.is_empty() or scene == null:
		push_error("DX_PopupRegistry.register 参数无效：%s" % popup_id)
		return
	_scenes[popup_id] = scene

static func has_popup(popup_id: StringName) -> bool:
	return _scenes.has(popup_id)

static func get_scene(popup_id: StringName) -> PackedScene:
	if not _scenes.has(popup_id):
		return null
	return _scenes[popup_id] as PackedScene

static func get_registered_ids() -> Array:
	return _scenes.keys()
