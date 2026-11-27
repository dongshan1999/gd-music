extends Control
## 静态引用守卫：
## 1) MusicAppScriptPaths 里每个 res:// 常量都必须指向真实存在的文件；
## 2) 每个常量都必须至少被一处源码引用（防止「常量集中营」里堆积死常量）；
## 3) 失败时逐条列出，方便直接删。
##
## 运行：godot --headless --path . res://assets/tests/music_app/music_app_static_refs_test.tscn

const SCRIPT_PATHS := "res://assets/scripts/constants/music_app_script_paths.gd"
const SCAN_ROOTS := ["res://assets", "res://dx", "res://plugins"]
const SCAN_EXTS := ["gd", "tscn"]

var _failures: Array[String] = []

func _ready() -> void:
	call_deferred("_run")

func _run() -> void:
	var script: Script = load(SCRIPT_PATHS)
	if script == null:
		_check(false, "无法加载 %s" % SCRIPT_PATHS)
		_finish()
		return

	var constants: Dictionary = script.get_script_constant_map()
	_check(constants.size() > 0, "常量表为空，get_script_constant_map 不可用？")

	var sources := _collect_sources()
	_check(sources.size() > 0, "没有扫描到任何源码文件")

	var missing_paths: Array[String] = []
	var dead: Array[String] = []
	for name in constants:
		var value: Variant = constants[name]
		var referenced := _is_referenced(sources, name)
		if not referenced:
			dead.append(name)
		if not (value is String):
			continue
		var text: String = value
		if text.begins_with("res://") and not ResourceLoader.exists(text):
			missing_paths.append("%s -> %s" % [name, text])

	for item in missing_paths:
		_check(false, "常量指向的文件不存在：%s" % item)
	for name in dead:
		_check(false, "常量没有任何引用（死常量）：%s" % name)

	if missing_paths.is_empty() and dead.is_empty():
		print("扫描 %d 个源码文件，%d 个常量全部有效且有引用" % [sources.size(), constants.size()])
	_finish()

func _is_referenced(sources: Array[String], name: String) -> bool:
	var regex := RegEx.new()
	# 用词边界避免 TRACK_DATA 命中 MUSIC_TRACK_DATA 这类子串。
	var err := regex.compile("\\b%s\\b" % name)
	if err != OK:
		return true
	for source in sources:
		if regex.search(source) != null:
			return true
	return false

func _collect_sources() -> Array[String]:
	var out: Array[String] = []
	for root in SCAN_ROOTS:
		_walk(root, out)
	return out

func _walk(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if entry.begins_with("."):
			entry = dir.get_next()
			continue
		var full := dir_path.path_join(entry)
		if dir.current_is_dir():
			_walk(full, out)
		else:
			var ext := entry.get_extension().to_lower()
			if ext in SCAN_EXTS and full != SCRIPT_PATHS:
				var file := FileAccess.open(full, FileAccess.READ)
				if file != null:
					out.append(file.get_as_text())
					file.close()
		entry = dir.get_next()
	dir.list_dir_end()

func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_failures.append(message)
	push_error(message)

func _finish() -> void:
	if _failures.is_empty():
		print("Music app static refs tests: 0 failures")
		get_tree().quit(OK)
		return
	print("Music app static refs tests: %d failures" % _failures.size())
	for failure in _failures:
		print("  - %s" % failure)
	get_tree().quit(FAILED)
