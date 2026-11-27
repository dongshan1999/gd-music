class_name DX_SaveData
extends DX_JsonObject

## 存档根对象基类。
##
## 具体项目的数据段（例如音乐库、播放设置）应由应用侧子类定义，并实现
## `normalize()` 与可选的 `sanitize_payload(payload)`。子类通过 ProjectSettings
## 的 `dx/save/data_script` 指定；DX 只负责 JSON 往返、原子写与版本兜底，
## 不再认识任何应用字段。
