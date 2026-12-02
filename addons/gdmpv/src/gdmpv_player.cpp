#include "gdmpv_player.h"

#ifdef __ANDROID__
#include <dlfcn.h>
#include <jni.h>

/*
 * 把 JVM 交给 FFmpeg。
 *
 * mpv 的 audiotrack 输出后端要拿 JVM 才能建 AudioTrack —— 它走的是 FFmpeg 的
 * JNI 层（mpv 源码 misc/jni.c 里 av_jni_get_java_vm）。GDExtension 由 Godot 用
 * dlopen 载入，不会触发 JNI_OnLoad，所以没人注册过 JVM，mpv 初始化时会报
 *   [ao/audiotrack/error] No Java virtual machine has been registered
 * 并且整条音频输出链直接失效（表现为播放进度在走、但全程静音）。
 * 这里主动把已存在的 JVM 注册进去。符号一律 dlsym 取，避免依赖链接期库。
 */
static void _register_java_vm() {
	auto get_created_vms = reinterpret_cast<jint (*)(JavaVM **, jsize, jsize *)>(
			dlsym(RTLD_DEFAULT, "JNI_GetCreatedJavaVMs"));
	if (get_created_vms == nullptr) {
		void *nativehelper = dlopen("libnativehelper.so", RTLD_NOW | RTLD_NOLOAD);
		if (nativehelper != nullptr) {
			get_created_vms = reinterpret_cast<jint (*)(JavaVM **, jsize, jsize *)>(
					dlsym(nativehelper, "JNI_GetCreatedJavaVMs"));
		}
	}
	if (get_created_vms == nullptr) {
		return;
	}

	void *avcodec = dlopen("libavcodec.so", RTLD_NOW | RTLD_NOLOAD);
	if (avcodec == nullptr) {
		avcodec = dlopen("libavcodec.so", RTLD_NOW);
	}
	void *set_java_vm = nullptr;
	if (avcodec != nullptr) {
		set_java_vm = dlsym(avcodec, "av_jni_set_java_vm");
	}
	if (set_java_vm == nullptr) {
		// libavcodec 已作为 libmpv 的依赖载入，全局符号表里通常能直接找到。
		set_java_vm = dlsym(RTLD_DEFAULT, "av_jni_set_java_vm");
	}
	if (set_java_vm == nullptr) {
		return;
	}

	JavaVM *vm = nullptr;
	jsize count = 0;
	if (get_created_vms(&vm, 1, &count) != JNI_OK || count <= 0 || vm == nullptr) {
		return;
	}
	reinterpret_cast<void (*)(void *, void *)>(set_java_vm)(vm, nullptr);
}
#endif

#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include <cstdio>
#include <cstring>
#include <string>
#include <thread>

#if defined(__APPLE__) || defined(__ANDROID__)
#include <poll.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>
#endif

using namespace godot;

// ── 生命周期 ──────────────────────────────────────────────

GDMPVPlayer::GDMPVPlayer() = default;

GDMPVPlayer::~GDMPVPlayer() {
	shutdown();
}

void GDMPVPlayer::_bind_methods() {
	ClassDB::bind_method(D_METHOD("initialize"), &GDMPVPlayer::initialize);
	ClassDB::bind_method(D_METHOD("shutdown"), &GDMPVPlayer::shutdown);

	ClassDB::bind_method(D_METHOD("load_file", "url", "headers"), &GDMPVPlayer::load_file, DEFVAL(Dictionary()));
	ClassDB::bind_method(D_METHOD("play"), &GDMPVPlayer::play);
	ClassDB::bind_method(D_METHOD("pause"), &GDMPVPlayer::pause);
	ClassDB::bind_method(D_METHOD("toggle_pause"), &GDMPVPlayer::toggle_pause);
	ClassDB::bind_method(D_METHOD("stop"), &GDMPVPlayer::stop);
	ClassDB::bind_method(D_METHOD("seek", "seconds"), &GDMPVPlayer::seek);

	// 播放列表：整条队列下放给 mpv，后台不跑主循环也能自动续播
	ClassDB::bind_method(D_METHOD("load_playlist", "urls", "start_index", "mode"), &GDMPVPlayer::load_playlist);
	ClassDB::bind_method(D_METHOD("append_to_playlist", "url"), &GDMPVPlayer::append_to_playlist);
	ClassDB::bind_method(D_METHOD("clear_playlist"), &GDMPVPlayer::clear_playlist);
	ClassDB::bind_method(D_METHOD("play_playlist_index", "index"), &GDMPVPlayer::play_playlist_index);
	ClassDB::bind_method(D_METHOD("set_playlist_mode", "mode"), &GDMPVPlayer::set_playlist_mode);
	ClassDB::bind_method(D_METHOD("get_playlist_position"), &GDMPVPlayer::get_playlist_position);
	ClassDB::bind_method(D_METHOD("get_playlist_count"), &GDMPVPlayer::get_playlist_count);
	ClassDB::bind_method(D_METHOD("is_playlist_active"), &GDMPVPlayer::is_playlist_active);

	ClassDB::bind_method(D_METHOD("get_position"), &GDMPVPlayer::get_position);
	ClassDB::bind_method(D_METHOD("get_duration"), &GDMPVPlayer::get_duration);
	ClassDB::bind_method(D_METHOD("is_playing"), &GDMPVPlayer::is_playing);
	ClassDB::bind_method(D_METHOD("is_paused"), &GDMPVPlayer::is_paused);
	ClassDB::bind_method(D_METHOD("is_initialized"), &GDMPVPlayer::is_initialized);
	ClassDB::bind_method(D_METHOD("get_last_error"), &GDMPVPlayer::get_last_error);
	ClassDB::bind_method(D_METHOD("set_volume", "ratio"), &GDMPVPlayer::set_volume);
	ClassDB::bind_method(D_METHOD("get_volume"), &GDMPVPlayer::get_volume);
	ClassDB::bind_method(D_METHOD("set_tls_ca_file", "path"), &GDMPVPlayer::set_tls_ca_file);
	ClassDB::bind_method(D_METHOD("set_ipc_server_path", "path"), &GDMPVPlayer::set_ipc_server_path);

	ADD_SIGNAL(MethodInfo("finished"));
	ADD_SIGNAL(MethodInfo("state_changed", PropertyInfo(Variant::BOOL, "playing")));
	ADD_SIGNAL(MethodInfo("error_occurred", PropertyInfo(Variant::STRING, "message")));
	ADD_SIGNAL(MethodInfo("playlist_position_changed", PropertyInfo(Variant::INT, "position")));
}

Error GDMPVPlayer::initialize() {
	if (initialized) {
		return OK;
	}

#ifdef __ANDROID__
	// 必须在 mpv_initialize 之前：AO 探测发生在初始化阶段。
	_register_java_vm();
#endif

	ctx = mpv_create();
	if (ctx == nullptr) {
		last_error = "mpv_create 失败";
		return ERR_CANT_CREATE;
	}

	// 这些选项必须在 mpv_initialize 之前设置
	mpv_set_option_string(ctx, "vo", "null");               // 纯音频，不要视频输出
	mpv_set_option_string(ctx, "vid", "no");                // 不解析视频轨
	mpv_set_option_string(ctx, "audio-exclusive", "no");    // 与 Godot AudioServer 共存
	mpv_set_option_string(ctx, "audio-client-name", "gd-music");
	mpv_set_option_string(ctx, "cache", "yes");             // 网络流缓存
	mpv_set_option_string(ctx, "demuxer-max-bytes", "150MiB");
	mpv_set_option_string(ctx, "demuxer-readahead-secs", "30");
	mpv_set_option_string(ctx, "idle", "yes");              // 无文件时不退出实例
	// 移动端没有可执行的 youtube-dl，ytdl_hook 起子进程必然失败；它的失败清理路径
	// 会触发 fdsan abort（SIGABRT），直接把整个应用带走。彻底关掉。
	mpv_set_option_string(ctx, "ytdl", "no");
	mpv_set_option_string(ctx, "keep-open", "no");
	// 只在错误级别出声：上游的零音轨问题已修完，全部打开会刷屏并拖慢主线程。
	mpv_set_option_string(ctx, "msg-level", "all=error");
	if (mpv_initialize(ctx) < 0) {
		last_error = "mpv_initialize 失败";
		mpv_terminate_destroy(ctx);
		ctx = nullptr;
		return ERR_CANT_CREATE;
	}

	// 观察属性：由事件线程维护缓存，主线程只读
	mpv_observe_property(ctx, 1, "time-pos", MPV_FORMAT_DOUBLE);
	mpv_observe_property(ctx, 2, "duration", MPV_FORMAT_DOUBLE);
	mpv_observe_property(ctx, 3, "pause", MPV_FORMAT_FLAG);
	mpv_observe_property(ctx, 4, "eof-reached", MPV_FORMAT_FLAG);
	mpv_observe_property(ctx, 5, "paused-for-cache", MPV_FORMAT_FLAG);
	// 播放列表游标：mpv 自己推进列表时靠它把「现在播到第几首」同步回 GDScript。
	mpv_observe_property(ctx, 6, "playlist-pos", MPV_FORMAT_INT64);

	// 让 mpv 把日志作为事件抛出，由事件线程转发进 logcat。
	// 只请求 error 及以上：status 级会把每条 cplayer/info 都转发上来，稳定播放时白白刷屏。
	mpv_request_log_messages(ctx, "error");

	event_running.store(true);
	std::thread([this] { _event_loop(); }).detach();

	_start_ipc_server();

	initialized = true;
	return OK;
}

void GDMPVPlayer::shutdown() {
	if (shutting_down) {
		return;
	}
	shutting_down = true;

	if (event_running.exchange(false)) {
		// 唤醒处于 wait_event 阻塞中的事件线程
		if (ctx != nullptr) {
			mpv_wakeup(ctx);
		}
		// 事件线程会在下一次循环发现 event_running == false 后自然退出
		std::this_thread::sleep_for(std::chrono::milliseconds(30));
	}

	_stop_ipc_server();

	if (ctx != nullptr) {
		mpv_terminate_destroy(ctx);
		ctx = nullptr;
	}
	initialized = false;
}

// ── 事件线程 ──────────────────────────────────────────────

void GDMPVPlayer::_event_loop() {
	while (event_running.load()) {
		mpv_event *ev = mpv_wait_event(ctx, 0.5);
		if (ev == nullptr) {
			continue;
		}
		if (ev->event_id == MPV_EVENT_NONE) {
			continue;
		}
		_handle_mpv_event(ev);
	}
}

void GDMPVPlayer::_handle_mpv_event(mpv_event *ev) {
	switch (ev->event_id) {
		case MPV_EVENT_FILE_LOADED: {
			bool resumed = false;
			{
				std::lock_guard<std::mutex> lock(state_mutex);
				cached_eof = false;
				cached_duration = -1.0;
				// 列表模式下 mpv 自动切到下一首时，GDScript 不会（也没机会）再调 play()。
				// 文件真正加载完成就把 playing 置回来，否则 is_playing() 会一直返回 false，
				// 上层巡检会以为「播放器停了」而反复下发同步请求。
				if (playlist_active && !cached_paused) {
					cached_playing = true;
					resumed = true;
				}
			}
			if (resumed) {
				_dispatch_state_changed(true);
			}
			break;
		}
		case MPV_EVENT_PROPERTY_CHANGE: {
			auto *prop = static_cast<mpv_event_property *>(ev->data);
			if (prop == nullptr || prop->data == nullptr) {
				break;
			}
			int new_playlist_pos = -1000; // 哨兵：-1000 表示这次没有列表游标变化
			{
				std::lock_guard<std::mutex> lock(state_mutex);
				const std::string name = prop->name != nullptr ? prop->name : "";
				if (name == "time-pos") {
					cached_position = *static_cast<double *>(prop->data);
				} else if (name == "duration") {
					cached_duration = *static_cast<double *>(prop->data);
				} else if (name == "pause") {
					cached_paused = *static_cast<int *>(prop->data) != 0;
				} else if (name == "eof-reached") {
					cached_eof = *static_cast<int *>(prop->data) != 0;
				} else if (name == "paused-for-cache") {
					// 缓冲中：暂不改变 playing 状态，供上层展示 loading
				} else if (name == "playlist-pos") {
					const int pos = static_cast<int>(*static_cast<int64_t *>(prop->data));
					if (pos != last_playlist_pos) {
						last_playlist_pos = pos;
						new_playlist_pos = pos;
					}
				}
			}
			if (new_playlist_pos != -1000) {
				_dispatch_playlist_position_changed(new_playlist_pos);
			}
			break;
		}
		case MPV_EVENT_LOG_MESSAGE: {
			auto *msg = static_cast<mpv_event_log_message *>(ev->data);
			if (msg != nullptr && msg->text != nullptr) {
				UtilityFunctions::print("[gdmpv][", msg->prefix, "/", msg->level, "] ", String(msg->text).strip_edges());
			}
			break;
		}
		case MPV_EVENT_END_FILE: {
			auto *end = static_cast<mpv_event_end_file *>(ev->data);
			const int reason = end != nullptr ? (int)end->reason : -1;
			// ⚠ STOP 不是「播完了」。切歌或手动 stop 时 mpv 也会发 END_FILE(STOP)，
			// 早期版本把任何 END_FILE 都当成播放结束，导致「切歌 → STOP →
			// finished → 切歌」的死循环（表现为歌曲无限快进）。只有 EOF 才算自然播完。
			const bool natural_eof = reason == MPV_END_FILE_REASON_EOF;
			const bool failed = reason == MPV_END_FILE_REASON_ERROR;
			if (failed) {
				UtilityFunctions::print("[gdmpv] end-file 失败 error=",
						end != nullptr ? (int)end->error : 0);
			}
			{
				std::lock_guard<std::mutex> lock(state_mutex);
				if (natural_eof || failed) {
					cached_eof = true;
					cached_playing = false;
				} else {
					// STOP / REDIRECT / QUIT 是我们主动打断（切歌、stop()、重新 loadfile），
					// 不是播放结束。若这里也置 eof，is_playing() 会永久返回 false，
					// 表现为「暂停后再点播放没有任何反应、也永远不会恢复」。
					cached_eof = false;
					cached_playing = false;
					cached_paused = false;
					cached_position = 0.0;
				}
				if (failed) {
					last_error = end->error < 0 ? String(mpv_error_string(end->error)) : String("播放结束（异常）");
				}
			}
			if (failed) {
				_dispatch_error(last_error);
			}
			_dispatch_state_changed(false);
			// STOP / REDIRECT / QUIT 都是我们主动打断，不是一次「播放结束」。
			if (natural_eof || failed) {
				_dispatch_finished();
			}
			break;
		}
		case MPV_EVENT_SHUTDOWN: {
			event_running.store(false);
			break;
		}
		default:
			break;
	}
}

void GDMPVPlayer::_dispatch_finished() {
	// 事件线程 → 主线程：必须走 call_deferred，MessageQueue 本身是线程安全的
	call_deferred("emit_signal", StringName("finished"));
}

void GDMPVPlayer::_dispatch_state_changed(bool p_playing) {
	call_deferred("emit_signal", StringName("state_changed"), p_playing);
}

void GDMPVPlayer::_dispatch_error(const String &p_message) {
	call_deferred("emit_signal", StringName("error_occurred"), p_message);
}

void GDMPVPlayer::_dispatch_playlist_position_changed(int p_position) {
	call_deferred("emit_signal", StringName("playlist_position_changed"), p_position);
}

String GDMPVPlayer::_resolve_mpv_url(const String &p_url) const {
	// mpv 不认识 res:// 和 user://，必须先落成真实文件系统路径。
	if (p_url.begins_with("res://") || p_url.begins_with("user://")) {
		return ProjectSettings::get_singleton()->globalize_path(p_url);
	}
	return p_url;
}

void GDMPVPlayer::_apply_playlist_mode(int p_mode) {
	if (ctx == nullptr) {
		return;
	}
	// p_mode 与 GDScript 侧 MusicAppStateData.PlaybackMode 对齐：
	// 0 = LOOP_ALL（列表循环） 1 = REPEAT_ONE（单曲循环） 2 = SHUFFLE（随机）
	switch (p_mode) {
		case 1: {
			mpv_set_property_string(ctx, "loop-file", "inf");
			mpv_set_property_string(ctx, "loop-playlist", "no");
			break;
		}
		case 2: {
			// 随机顺序由 GDScript 侧洗牌后按顺序 append 决定，这里绝不能再调
			// playlist-shuffle：它会把列表重排并移动 playlist-pos，
			// 而 GDScript 的「列表位置 → 队列下标」映射是按追加顺序建立的。
			mpv_set_property_string(ctx, "loop-file", "no");
			mpv_set_property_string(ctx, "loop-playlist", "inf");
			break;
		}
		default: {
			mpv_set_property_string(ctx, "loop-file", "no");
			mpv_set_property_string(ctx, "loop-playlist", "inf");
			break;
		}
	}
}

// ── 播放控制 ──────────────────────────────────────────────

Error GDMPVPlayer::load_file(const String &p_url, const Dictionary &p_headers) {
	if (ctx == nullptr) {
		return ERR_UNCONFIGURED;
	}

	// http-header-fields 是 mpv 的 string list 选项：逗号是分隔符，值里的逗号
	// 必须用反斜杠转义。user-agent 更特殊——Chrome UA 自带
	// "(KHTML, like Gecko)" 逗号，而 mpv 本来就有独立的 user-agent 选项，
	// 不走 list 解析，所以 UA 单独设置；其余 header 才进 http-header-fields。
	// 不拆的话 UA 会被切成两行（后半段没有冒号），部分 CDN（腾讯云 estgcos）
	// 会直接返回 403。
	String user_agent;
	String header_line;
	Array keys = p_headers.keys();
	for (int i = 0; i < keys.size(); i++) {
		const String name = String(keys[i]);
		const String value = String(p_headers[keys[i]]);
		if (name.to_lower() == "user-agent") {
			user_agent = value;
			continue;
		}
		if (!header_line.is_empty()) {
			header_line += ",";
		}
		header_line += name;
		header_line += String(": ");
		header_line += value.replace(",", "\\,");
	}

	{
		CharString ua_utf8 = user_agent.utf8();
		const int rc = mpv_set_property_string(ctx, "user-agent", ua_utf8.get_data());
		if (rc < 0) {
			UtilityFunctions::print("[gdmpv] 设置 user-agent 失败 rc=", rc);
		}
	}
	if (!header_line.is_empty()) {
		CharString header_utf8 = header_line.utf8();
		const int rc = mpv_set_property_string(ctx, "http-header-fields", header_utf8.get_data());
		if (rc < 0) {
			UtilityFunctions::print("[gdmpv] 设置 http-header-fields 失败 rc=", rc);
		}
	} else {
		const int rc = mpv_set_property_string(ctx, "http-header-fields", "");
		if (rc < 0) {
			UtilityFunctions::print("[gdmpv] 清空 http-header-fields 失败 rc=", rc);
		}
	}

	{
		std::lock_guard<std::mutex> lock(state_mutex);
		cached_position = 0.0;
		cached_eof = false;
		last_error = "";
	}

	const CharString url_utf8 = _resolve_mpv_url(p_url).utf8();
	const char *cmd[] = { "loadfile", url_utf8.get_data(), nullptr };
	int rc = mpv_command(ctx, cmd);
	if (rc < 0) {
		last_error = String("loadfile 失败: ") + mpv_error_string(rc);
		UtilityFunctions::print("[gdmpv] loadfile 失败 rc=", rc,
				" url=", String(url_utf8.get_data()));
		return ERR_CANT_OPEN;
	}
	return OK;
}

// ── 播放列表 ──────────────────────────────────────────────

Error GDMPVPlayer::load_playlist(const PackedStringArray &p_urls, int p_start_index, int p_mode) {
	if (ctx == nullptr) {
		return ERR_UNCONFIGURED;
	}
	const int count = p_urls.size();
	if (count <= 0) {
		clear_playlist();
		return OK;
	}
	if (count == 1) {
		// 单曲没必要走列表：load_file 的 header 处理与日志都现成，行为更稳。
		{
			std::lock_guard<std::mutex> lock(state_mutex);
			playlist_active = false;
			last_playlist_pos = -1;
		}
		return load_file(p_urls[0], Dictionary());
	}

	// 空列表里第一条 `loadfile ... append` 会立刻开始播放，因此全程保持 pause，
	// 整条列表装完后把游标定位到起始位置再放开。
	{
		const char *stop_cmd[] = { "stop", nullptr };
		mpv_command(ctx, stop_cmd);
	}
	mpv_command_string(ctx, "playlist-clear");
	mpv_set_property_string(ctx, "pause", "yes");

	const int start = p_start_index < 0 ? 0 : (p_start_index >= count ? count - 1 : p_start_index);
	int appended = 0;
	for (int i = 0; i < count; i++) {
		const CharString url_utf8 = _resolve_mpv_url(p_urls[i]).utf8();
		const char *cmd[] = { "loadfile", url_utf8.get_data(), "append", nullptr };
		const int rc = mpv_command(ctx, cmd);
		if (rc < 0) {
			UtilityFunctions::print("[gdmpv] load_playlist 追加失败 rc=", rc, " index=", i);
			continue;
		}
		appended++;
	}

	if (appended == 0) {
		mpv_set_property_string(ctx, "pause", "no");
		last_error = "播放列表装载失败：所有条目都打不开";
		return ERR_CANT_OPEN;
	}

	int64_t pos = start;
	mpv_set_property(ctx, "playlist-pos", MPV_FORMAT_INT64, &pos);
	_apply_playlist_mode(p_mode);

	{
		std::lock_guard<std::mutex> lock(state_mutex);
		playlist_active = true;
		last_playlist_pos = start;
		cached_position = 0.0;
		cached_eof = false;
		cached_paused = false;
		cached_playing = true;
		last_error = "";
	}
	mpv_set_property_string(ctx, "pause", "no");
	_dispatch_state_changed(true);
	return OK;
}

int GDMPVPlayer::append_to_playlist(const String &p_url) {
	if (ctx == nullptr) {
		return -1;
	}
	const CharString url_utf8 = _resolve_mpv_url(p_url).utf8();
	// append-play：追加到末尾；只有当前没有文件在播时才会开始播放，不打断正在播的歌。
	const char *cmd[] = { "loadfile", url_utf8.get_data(), "append-play", nullptr };
	const int rc = mpv_command(ctx, cmd);
	if (rc < 0) {
		UtilityFunctions::print("[gdmpv] append_to_playlist 失败 rc=", rc);
		return rc;
	}
	std::lock_guard<std::mutex> lock(state_mutex);
	playlist_active = true;
	return 0;
}

void GDMPVPlayer::clear_playlist() {
	if (ctx == nullptr) {
		return;
	}
	// mpv 的 playlist-clear 会保留「正在播放的那一项」，直接用它清不干净：
	// 列表里剩一首之后，下一次 load_source 会把它挤成列表第 2 项，游标映射整体错位。
	// stop 命令的语义是「停止播放并清空播放列表」，正好是这里要的效果。
	const char *stop_cmd[] = { "stop", nullptr };
	mpv_command(ctx, stop_cmd);
	mpv_command_string(ctx, "playlist-clear");
	std::lock_guard<std::mutex> lock(state_mutex);
	playlist_active = false;
	last_playlist_pos = -1;
	cached_playing = false;
	cached_paused = false;
	cached_position = 0.0;
	cached_eof = false;
}

Error GDMPVPlayer::play_playlist_index(int p_index) {
	if (ctx == nullptr) {
		return ERR_UNCONFIGURED;
	}
	int64_t pos = p_index;
	const int rc = mpv_set_property(ctx, "playlist-pos", MPV_FORMAT_INT64, &pos);
	if (rc < 0) {
		last_error = String("切换列表游标失败: ") + mpv_error_string(rc);
		UtilityFunctions::print("[gdmpv] play_playlist_index 失败 rc=", rc, " index=", p_index);
		return ERR_INVALID_PARAMETER;
	}
	{
		std::lock_guard<std::mutex> lock(state_mutex);
		last_playlist_pos = p_index;
		cached_eof = false;
	}
	mpv_set_property_string(ctx, "pause", "no");
	return OK;
}

void GDMPVPlayer::set_playlist_mode(int p_mode) {
	_apply_playlist_mode(p_mode);
}

int GDMPVPlayer::get_playlist_position() const {
	if (ctx == nullptr) {
		return -1;
	}
	int64_t pos = -1;
	if (mpv_get_property(ctx, "playlist-pos", MPV_FORMAT_INT64, &pos) < 0) {
		return -1;
	}
	return static_cast<int>(pos);
}

int GDMPVPlayer::get_playlist_count() const {
	if (ctx == nullptr) {
		return 0;
	}
	int64_t count = 0;
	if (mpv_get_property(ctx, "playlist-count", MPV_FORMAT_INT64, &count) < 0) {
		return 0;
	}
	return static_cast<int>(count);
}

bool GDMPVPlayer::is_playlist_active() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return playlist_active;
}

void GDMPVPlayer::play() {
	if (ctx == nullptr) {
		return;
	}
	mpv_set_property_string(ctx, "pause", "no");
	{
		std::lock_guard<std::mutex> lock(state_mutex);
		cached_paused = false;
		cached_playing = true;
	}
	_dispatch_state_changed(true);
}

void GDMPVPlayer::pause() {
	if (ctx == nullptr) {
		return;
	}
	mpv_set_property_string(ctx, "pause", "yes");
	{
		std::lock_guard<std::mutex> lock(state_mutex);
		cached_paused = true;
		cached_playing = false;
	}
	_dispatch_state_changed(false);
}

void GDMPVPlayer::toggle_pause() {
	if (is_paused()) {
		play();
	} else {
		pause();
	}
}

void GDMPVPlayer::stop() {
	if (ctx == nullptr) {
		return;
	}
	const char *cmd[] = { "stop", nullptr };
	mpv_command(ctx, cmd);
	{
		std::lock_guard<std::mutex> lock(state_mutex);
		// 主动 stop 之后必须把所有标志复位：否则 cached_eof / cached_paused
		// 会残留成「上一首已播完 / 处于暂停」，下一次 play() 看起来毫无效果。
		cached_playing = false;
		cached_paused = false;
		cached_eof = false;
		cached_position = 0.0;
		// stop 会把 mpv 的播放列表一起清空，列表接管状态也要复位。
		playlist_active = false;
		last_playlist_pos = -1;
	}
	_dispatch_state_changed(false);
}

void GDMPVPlayer::seek(double p_seconds) {
	if (ctx == nullptr) {
		return;
	}
	// absolute+exact：精确跳转，避免关键帧对齐造成的偏差
	String cmd = "seek " + String::num(p_seconds, 3) + " absolute+exact";
	CharString cmd_utf8 = cmd.utf8();
	int seek_rc = mpv_command_string(ctx, cmd_utf8.get_data());
	if (seek_rc < 0) {
		UtilityFunctions::print("[gdmpv] seek 失败 rc=", seek_rc, " cmd=", cmd);
	}

	// TODO(Phase 1)：seek 之后先标记 seeking，等 MPV_EVENT_SEEK /
	// MPV_EVENT_PLAYBACK_RESTART 再允许上层回读位置，防止进度条回弹。
}

// ── 状态查询 ──────────────────────────────────────────────

double GDMPVPlayer::get_position() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return cached_position;
}

double GDMPVPlayer::get_duration() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return cached_duration;
}

bool GDMPVPlayer::is_playing() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return cached_playing && !cached_eof;
}

bool GDMPVPlayer::is_paused() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return cached_paused;
}

bool GDMPVPlayer::is_initialized() const {
	return initialized;
}

String GDMPVPlayer::get_last_error() const {
	std::lock_guard<std::mutex> lock(state_mutex);
	return last_error;
}

void GDMPVPlayer::set_volume(double p_ratio) {
	if (ctx == nullptr) {
		return;
	}
	const double clamped = p_ratio < 0.0 ? 0.0 : (p_ratio > 1.0 ? 1.0 : p_ratio);
	// mpv 的 volume 量纲是 0~100；mpv_set_property 要非 const 的 void*，故用局部变量。
	double mpv_volume = clamped * 100.0;
	mpv_set_property(ctx, "volume", MPV_FORMAT_DOUBLE, &mpv_volume);
}

void GDMPVPlayer::set_ipc_server_path(const String &p_path) {
	ipc_server_path = p_path;
}

// ── 自建 unix socket 控制通道 ─────────────────────────────
//
// 为什么不用 mpv 的 --input-ipc-server：实测在 libmpv 嵌入式用法下该选项
// mpv_set_option_string 返回 0（被接受），但 mpv 从未真正 bind 出 socket 文件
// （CLI 的 mpv 二进制则一切正常，说明是 CLI 专属初始化路径）。后台控制通道
// 只能由扩展自己实现。
//
// 协议：一行一条命令，服务端回一行结果。
//   pause / play / toggle / next / prev / stop
//   seek:<秒>      绝对定位
//   status         返回状态 JSON
// 这样 Java 前台服务用 LocalSocket 发一行文本即可，不需要解析 JSON。

void GDMPVPlayer::_start_ipc_server() {
#if defined(__APPLE__) || defined(__ANDROID__)
	if (ipc_server_path.is_empty()) {
		return;
	}
	if (ipc_running.load() || ipc_listen_fd.load() >= 0) {
		return;
	}

	const CharString path_utf8 = ipc_server_path.utf8();
	const char *socket_path = path_utf8.get_data();
	if (socket_path == nullptr || socket_path[0] == '\0') {
		return;
	}

	// 上次异常退出可能留下同名文件，bind 会 EADDRINUSE。
	::unlink(socket_path);

	const int listen_fd = ::socket(AF_UNIX, SOCK_STREAM, 0);
	if (listen_fd < 0) {
		printf("[gdmpv] ipc: socket() failed errno=%d\n", errno);
		fflush(stdout);
		return;
	}
	ipc_listen_fd.store(listen_fd);

	struct sockaddr_un addr;
	std::memset(&addr, 0, sizeof(addr));
	addr.sun_family = AF_UNIX;
	std::strncpy(addr.sun_path, socket_path, sizeof(addr.sun_path) - 1);

	if (::bind(listen_fd, reinterpret_cast<struct sockaddr *>(&addr), sizeof(addr)) != 0) {
		printf("[gdmpv] ipc: bind(%s) failed errno=%d\n", socket_path, errno);
		fflush(stdout);
		::close(listen_fd);
		ipc_listen_fd.store(-1);
		return;
	}
	if (::listen(listen_fd, 4) != 0) {
		printf("[gdmpv] ipc: listen() failed errno=%d\n", errno);
		fflush(stdout);
		::close(listen_fd);
		ipc_listen_fd.store(-1);
		::unlink(socket_path);
		return;
	}

	ipc_running.store(true);
	ipc_thread = std::thread([this] { _ipc_loop(); });
	printf("[gdmpv] ipc: listening at %s\n", socket_path);
	fflush(stdout);
#endif
}

void GDMPVPlayer::_stop_ipc_server() {
	if (!ipc_running.exchange(false)) {
		return;
	}
#if defined(__APPLE__) || defined(__ANDROID__)
	const int listen_fd = ipc_listen_fd.exchange(-1);
	if (listen_fd >= 0) {
		// 先 shutdown 再 close：让 poll()/accept() 立刻返回，线程不用等超时。
		::shutdown(listen_fd, SHUT_RDWR);
		::close(listen_fd);
	}
#endif
	if (ipc_thread.joinable()) {
		// 线程内部的客户端读循环用 200ms 的 poll 超时并检查 ipc_running，
		// 所以这里的 join 最多等一个轮询周期，不会因为客户端不关闭而永久挂住。
		ipc_thread.join();
	}
#if defined(__APPLE__) || defined(__ANDROID__)
	if (!ipc_server_path.is_empty()) {
		::unlink(ipc_server_path.utf8().get_data());
	}
#endif
}

void GDMPVPlayer::_ipc_loop() {
#if defined(__APPLE__) || defined(__ANDROID__)
	std::string pending;
	char chunk[512];

	while (ipc_running.load()) {
		const int listen_fd = ipc_listen_fd.load();
		if (listen_fd < 0) {
			break;
		}
		struct pollfd pfd;
		pfd.fd = listen_fd;
		pfd.events = POLLIN;
		pfd.revents = 0;
		const int ready = ::poll(&pfd, 1, 200);
		if (ready <= 0) {
			continue;
		}

		const int client_fd = ::accept(listen_fd, nullptr, nullptr);
		if (client_fd < 0) {
			continue;
		}
		ipc_client_fd.store(client_fd);

		pending.clear();
		int idle_rounds = 0;
		while (ipc_running.load()) {
			// 客户端读必须带超时：裸 read() 会一直阻塞，shutdown() 时
			// ipc_thread.join() 就跟着永久挂住（应用退不掉、ANR）。
			struct pollfd client_pfd;
			client_pfd.fd = client_fd;
			client_pfd.events = POLLIN;
			client_pfd.revents = 0;
			const int client_ready = ::poll(&client_pfd, 1, 200);
			if (client_ready < 0) {
				break;
			}
			if (client_ready == 0) {
				// 5 秒没收到任何字节就当成死连接（Java 侧是发完一行就关）。
				idle_rounds += 1;
				if (idle_rounds >= 25) {
					break;
				}
				continue;
			}
			idle_rounds = 0;
			const ssize_t got = ::read(client_fd, chunk, sizeof(chunk));
			if (got <= 0) {
				break;
			}
			pending.append(chunk, static_cast<size_t>(got));
			size_t newline = std::string::npos;
			while ((newline = pending.find('\n')) != std::string::npos) {
				std::string line = pending.substr(0, newline);
				pending.erase(0, newline + 1);
				if (!line.empty() && line.back() == '\r') {
					line.pop_back();
				}
				std::string reply;
				_handle_ipc_command(line, reply);
				const std::string out = reply + "\n";
				(void)::write(client_fd, out.data(), out.size());
			}
		}
		ipc_client_fd.store(-1);
		::close(client_fd);
	}
#endif
}

bool GDMPVPlayer::_handle_ipc_command(const std::string &p_line, std::string &r_reply) {
	if (ctx == nullptr) {
		r_reply = "err:no-context";
		return false;
	}
	if (p_line.empty()) {
		r_reply = "err:empty";
		return false;
	}

	// 注意：libmpv 允许从任意线程调 mpv_*（mpv_wait_event 除外），
	// 所以这里直接指挥 mpv，不用绕回 Godot 主线程。
	if (p_line == "pause") {
		r_reply = mpv_set_property_string(ctx, "pause", "yes") < 0 ? "err:pause" : "ok";
		return true;
	}
	if (p_line == "play") {
		r_reply = mpv_set_property_string(ctx, "pause", "no") < 0 ? "err:play" : "ok";
		return true;
	}
	if (p_line == "toggle") {
		int paused = 0;
		mpv_get_property(ctx, "pause", MPV_FORMAT_FLAG, &paused);
		paused = paused ? 0 : 1;
		r_reply = mpv_set_property(ctx, "pause", MPV_FORMAT_FLAG, &paused) < 0 ? "err:toggle" : "ok";
		return true;
	}
	if (p_line == "next") {
		const char *cmd[] = { "playlist-next", "weak", nullptr };
		r_reply = mpv_command(ctx, cmd) < 0 ? "err:next" : "ok";
		return true;
	}
	if (p_line == "prev") {
		const char *cmd[] = { "playlist-prev", "weak", nullptr };
		r_reply = mpv_command(ctx, cmd) < 0 ? "err:prev" : "ok";
		return true;
	}
	if (p_line == "stop") {
		const char *cmd[] = { "stop", nullptr };
		const int rc = mpv_command(ctx, cmd);
		// 与 GDMPVPlayer::stop() 保持一致：mpv 的 stop 会清空播放列表，
		// 这层的接管标志也要跟着复位，否则下次 load_source 会误判成列表还在。
		{
			std::lock_guard<std::mutex> lock(state_mutex);
			playlist_active = false;
			last_playlist_pos = -1;
		}
		r_reply = rc < 0 ? "err:stop" : "ok";
		return true;
	}
	if (p_line.rfind("seek:", 0) == 0) {
		const std::string seconds = p_line.substr(5);
		const char *cmd[] = { "seek", seconds.c_str(), "absolute+exact", nullptr };
		r_reply = mpv_command(ctx, cmd) < 0 ? "err:seek" : "ok";
		return true;
	}
	if (p_line == "status") {
		double position = 0.0;
		double duration = 0.0;
		int paused = 0;
		int64_t playlist_pos = -1;
		int64_t playlist_count = 0;
		mpv_get_property(ctx, "time-pos", MPV_FORMAT_DOUBLE, &position);
		mpv_get_property(ctx, "duration", MPV_FORMAT_DOUBLE, &duration);
		mpv_get_property(ctx, "pause", MPV_FORMAT_FLAG, &paused);
		mpv_get_property(ctx, "playlist-pos", MPV_FORMAT_INT64, &playlist_pos);
		mpv_get_property(ctx, "playlist-count", MPV_FORMAT_INT64, &playlist_count);
		char buffer[256];
		std::snprintf(buffer, sizeof(buffer),
				"{\"position\":%.3f,\"duration\":%.3f,\"paused\":%s,\"playlist_pos\":%lld,\"playlist_count\":%lld}",
				position, duration, paused ? "true" : "false",
				static_cast<long long>(playlist_pos), static_cast<long long>(playlist_count));
		r_reply = buffer;
		return true;
	}

	r_reply = "err:unknown";
	return false;
}

void GDMPVPlayer::set_tls_ca_file(const String &p_path) {
	if (ctx == nullptr || p_path.is_empty()) {
		return;
	}
	// tls-ca-file 是网络层的运行时 option：stream_lavf 会把它转成 ffmpeg 的
	// ca_file，stream_curl 会转成 CURLOPT_CAINFO。必须在 load_file 之前设置。
	mpv_set_property_string(ctx, "tls-ca-file", p_path.utf8().get_data());
}

double GDMPVPlayer::get_volume() const {
	if (ctx == nullptr) {
		return 1.0;
	}
	double mpv_volume = 100.0;
	if (mpv_get_property(ctx, "volume", MPV_FORMAT_DOUBLE, &mpv_volume) < 0) {
		return 1.0;
	}
	return mpv_volume / 100.0;
}
