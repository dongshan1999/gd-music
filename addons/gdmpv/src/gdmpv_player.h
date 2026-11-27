#pragma once

// gdmpv —— 把 libmpv 作为 Godot 的音频播放引擎外挂进来。
// 设计目标：native 侧掌握全部播放状态，GDScript 侧只读，避免双状态机。

#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>
#include <godot_cpp/variant/string.hpp>

#include <mpv/client.h>

#include <atomic>
#include <mutex>
#include <string>
#include <thread>

namespace godot {

class GDMPVPlayer : public Node {
	GDCLASS(GDMPVPlayer, Node)

private:
	mpv_handle *ctx = nullptr;
	void *event_thread = nullptr; // pthread_t / std::thread 由实现文件管理
	std::atomic<bool> event_running{false};
	mutable std::mutex state_mutex;

	// 由事件线程写入、主线程读取的缓存值
	double cached_position = -1.0;
	double cached_duration = -1.0;
	bool cached_paused = true;
	bool cached_playing = false;
	bool cached_eof = false;
	// 播放列表是否由 native 侧接管。接管时 mpv 自己推进列表：
	// 一首播完自动播下一首，完全不依赖引擎主循环。
	bool playlist_active = false;
	// 上次广播出去的列表游标，用来去重（mpv 的 playlist-pos 会在停/启时抖一下）。
	int last_playlist_pos = -1;
	String last_error;
	// mpv 的 IPC（unix socket）路径。Android 息屏后引擎主循环停摆，
	// Java 侧就靠这条 socket 直接给 mpv 发暂停/切歌命令。
	String ipc_server_path;
	// 应用自建的 unix socket 控制通道（不依赖 mpv 的 input-ipc-server：
	// 实测 libmpv 嵌入式用法下该选项只接受、不建 socket）。
	// Android 息屏后引擎主循环停摆，Java 前台服务只能靠这条通道直接指挥 mpv。
	// 用 atomic 而不是裸 int：主线程关停、IPC 线程轮询，裸读写是数据竞争。
	std::atomic<int> ipc_listen_fd{-1};
	// 当前连进来的客户端 fd。关停时要能把它 shutdown 掉，
	// 否则 IPC 线程卡在 read() 上，join() 会把 shutdown() 永久挂住。
	std::atomic<int> ipc_client_fd{-1};
	std::thread ipc_thread;
	std::atomic<bool> ipc_running{false};

	bool initialized = false;
	bool shutting_down = false;

	void _event_loop();
	void _handle_mpv_event(mpv_event *ev);
	void _dispatch_finished();
	void _dispatch_state_changed(bool p_playing);
	void _dispatch_error(const String &p_message);
	void _dispatch_playlist_position_changed(int p_position);
	void _apply_playlist_mode(int p_mode);
	String _resolve_mpv_url(const String &p_url) const;
	void _start_ipc_server();
	void _stop_ipc_server();
	void _ipc_loop();
	bool _handle_ipc_command(const std::string &p_line, std::string &r_reply);

protected:
	static void _bind_methods();

public:
	GDMPVPlayer();
	~GDMPVPlayer() override;

	// 生命周期
	Error initialize();
	void shutdown();

	// 播放控制
	Error load_file(const String &p_url, const Dictionary &p_headers = Dictionary());
	void play();
	void pause();
	void toggle_pause();
	void stop();
	void seek(double p_seconds);

	// 播放列表：整条队列下放给 mpv，后台（息屏/切后台）也能自动续播。
	// p_mode 与 GDScript 的 PlaybackMode 对齐：0=列表循环 1=单曲循环 2=随机。
	Error load_playlist(const PackedStringArray &p_urls, int p_start_index, int p_mode);
	// 返回 0 表示真的追加成功，负值是 mpv 的失败码。
	// GDScript 侧必须按返回值决定要不要登记映射：失败也登记会让
	// 「列表位置 → 队列下标」整体偏移一位。
	int append_to_playlist(const String &p_url);
	void clear_playlist();
	Error play_playlist_index(int p_index);
	void set_playlist_mode(int p_mode);
	int get_playlist_position() const;
	int get_playlist_count() const;
	bool is_playlist_active() const;

	// 状态查询（非阻塞，读缓存）
	double get_position() const;
	double get_duration() const;
	bool is_playing() const;
	bool is_paused() const;
	bool is_initialized() const;
	String get_last_error() const;

	// 音量 0.0 ~ 1.0
	void set_volume(double p_ratio);
	double get_volume() const;

	// 指定 CA 证书 bundle（PEM）。ffmpeg 的 mbedTLS 后端只在显式给出 ca_file 时
	// 才加载证书，系统默认路径在 Android 上不存在；不设置则所有 HTTPS 校验失败。
	void set_tls_ca_file(const String &p_path);

	// 指定 mpv 的 IPC unix socket 路径。必须在 initialize() 之前调用——
	// input-ipc-server 属于只能在 mpv_initialize 前设置的启动选项。
	void set_ipc_server_path(const String &p_path);
};

} // namespace godot
