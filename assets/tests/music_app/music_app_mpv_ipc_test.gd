extends Node
## 验证扩展自建的 unix socket 控制通道能被外部进程直接控制。
##
## 背景：Android 息屏/切后台后，GLSurfaceView 会 pauseGLThread()，Godot 主循环停摆。
## 所以 Java 前台服务收到的「通知栏/锁屏按暂停」「切上一首/下一首」如果还走
## GodotPlugin.emitSignal（内部是 GLSurfaceView.queueEvent），就永远排队不执行。
##
## mpv 自带的 --input-ipc-server 在 libmpv 嵌入式用法下不建 socket（实测选项
## 返回 0 但文件不出现），所以扩展自己开了 AF_UNIX 监听，协议是一行一条文本：
##   pause / play / toggle / next / prev / stop / seek:<秒> / status
##
## 这个用例验证：socket 被建出来、外部下发的命令能改到 player 状态。
##
## 运行：
##   HOME=/tmp/godot-home godot --headless --path . res://assets/tests/music_app/music_app_mpv_ipc_test.tscn
##
## 退出码 0 = 全过。

const GDMPV_CLASS := "GDMPVPlayer"
const FIXTURE := "res://assets/tests/music_app/fixtures/tone.m4a"
const SOCKET_PATH := "/tmp/gdmpv-ipc-test.sock"

var _failures: Array[String] = []
var _player: Variant = null

func _ready() -> void:
	call_deferred("_run")

func _check(condition: bool, message: String) -> void:
	if condition:
		print("[mpv-ipc] OK    %s" % message)
	else:
		_failures.append(message)
		printerr("[mpv-ipc] FAIL  %s" % message)

## 通过 python3 连 socket 发一行 JSON 命令，返回 mpv 的回复行。
func _send_ipc(command: String) -> String:
	var python := """
import socket, sys, time
path = sys.argv[1]
cmd = sys.argv[2]
sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(100):
    try:
        sock.connect(path)
        break
    except Exception:
        time.sleep(0.05)
else:
    print('CONNECT_FAILED')
    sys.exit(1)
sock.sendall((cmd + chr(10)).encode())
data = sock.recv(4096)
sock.close()
print(data.decode().strip())
"""
	var output: Array = []
	var exit_code := OS.execute("python3", ["-c", python, SOCKET_PATH, command], output, true)
	if exit_code != 0 or output.is_empty():
		return ""
	return str(output[0]).strip_edges()

func _run() -> void:
	if not ClassDB.class_exists(GDMPV_CLASS):
		printerr("[mpv-ipc] FAIL  GDMPVPlayer 未注册（先编译 addons/gdmpv）")
		_finish()
		return
	DirAccess.remove_absolute(SOCKET_PATH)

	_player = ClassDB.instantiate(GDMPV_CLASS)
	add_child(_player)
	_check(_player.has_method("set_ipc_server_path"), "扩展暴露了 set_ipc_server_path")
	_player.set_ipc_server_path(SOCKET_PATH)
	var init_err: int = _player.initialize()
	_check(init_err == OK, "gdmpv 初始化成功（err=%d）" % init_err)

	if init_err != OK:
		_finish()
		return


	# 两首的列表：playlist-next 在只有一首时返回 err:next，测不到切歌通道。
	var urls := PackedStringArray([FIXTURE, FIXTURE])
	_check(_player.load_playlist(urls, 0, 0) == OK, "装载两首测试音频")
	await get_tree().create_timer(0.5).timeout
	_check(_player.get_playlist_count() == 2, "mpv 列表里有 2 首")

	# 外部下发暂停：等价于 Android 通知栏的 ACTION_MEDIA_PAUSE。
	var pause_reply := _send_ipc("pause")
	_check(pause_reply == "ok", "IPC 下发暂停被接受（%s）" % pause_reply)
	await get_tree().create_timer(0.3).timeout
	_check(_player.is_paused(), "外部暂停生效：player.is_paused() 为 true")

	# status 能把状态读回去，Java 侧要靠它刷新通知栏。
	var status := _send_ipc("status")
	_check(status.find("\"paused\":true") >= 0, "IPC status 返回暂停状态（%s）" % status)

	# 外部下发继续：等价于通知栏的 ACTION_MEDIA_PLAY。
	var play_reply := _send_ipc("play")
	_check(play_reply == "ok", "IPC 下发继续被接受（%s）" % play_reply)
	await get_tree().create_timer(0.3).timeout
	_check(not _player.is_paused(), "外部继续生效：player.is_paused() 为 false")

	# 外部下发切下一首：等价于通知栏的 ACTION_MEDIA_NEXT。
	var next_reply := _send_ipc("next")
	_check(next_reply == "ok", "IPC 能收下切歌命令（%s）" % next_reply)

	# 未命令必须明确报错，避免 Java 侧误以为指令生效。
	var unknown_reply := _send_ipc("bogus-command")
	_check(unknown_reply.begins_with("err:"), "未知命令返回错误（%s）" % unknown_reply)

	_player.shutdown()
	DirAccess.remove_absolute(SOCKET_PATH)
	_finish()

func _finish() -> void:
	if _player != null and is_instance_valid(_player):
		_player.queue_free()
	if _failures.is_empty():
		print("Mpv IPC tests: 0 failures")
	else:
		printerr("Mpv IPC tests: %d failures" % _failures.size())
	get_tree().quit(0 if _failures.is_empty() else 1)
