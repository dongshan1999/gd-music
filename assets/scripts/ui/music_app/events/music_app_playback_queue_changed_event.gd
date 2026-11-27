class_name MusicAppPlaybackQueueChangedEvent
extends DX_SignalEvent

## 播放列表结构发生变化（整体替换、追加、删除、清空）时发出。
## 与 PlaybackStarted / PlaybackFinished / PlaybackProgressChanged 不同，
## 这个事件在「没有曲目」时同样会发出 —— 清空队列后界面要靠它回到空态，
## 而那三个事件都拿不到 track，会直接 return。
var has_tracks := false

func _init(has_tracks_value: bool = false) -> void:
	has_tracks = has_tracks_value
