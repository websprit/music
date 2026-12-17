# moonplay 应用控制与推流

[启动发送端](README.md#本机启动)后，可从浏览器访问 `/ui`，或将应用连接到 `http://127.0.0.1:8927/api/v1`。以下路径均相对 `/api/v1`，健康检查和设备 WebSocket 另列。路径中的 ID 要按单个 URL 路径段编码。以下例子使用未设令牌的本机回环实例和已授权的曲库。

## 先播放，再订阅变更

```sh
base=http://127.0.0.1:8927/api/v1
curl -fsS "$base/snapshot"
curl -fsS "$base/library/tracks?limit=10"
curl -fsS -X PATCH "$base/groups/default" -H 'Content-Type: application/json' \
  -d '{"source":{"kind":"file","uri":"demo.wav"},"playback_state":"playing"}'
curl -fsS "$base/groups/default/control" -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: request-42' -d '{"command":"volume_relative","volume_relative":-5}'
```

将 `demo.wav` 替换成授权目录内的相对路径，或将整个 `source` 替换为曲库返回的同名对象。创建一个房间并指定独立内容只需一次请求。

```json
{"id":"study","name":"书房","members":["desk"],"playlist":{"tracks":[{"kind":"file","uri":"a.wav"},{"kind":"file","uri":"b.flac"}],"repeat":"all"},"playback_state":"playing"}
```

把这个对象 POST 到 `/groups`。调用端从快照读取 `default_group_id`。当前默认组为 `default`。各组有独立的音源、位置、DSP、音量、播放状态和时间线。单个有限音源循环播放。需要播完后停止时，传一首歌的 `playlist`，注明 `repeat: "off"`。

- JSON 写入使用 `Content-Type: application/json`，DELETE 无需正文。非回环监听要求控制令牌，请发送 `Authorization: Bearer <control_token>`。`GET /healthz` 和静态 UI 文件公开。设备连接 `/moonplay` 使用设备令牌，未独立配置时沿用控制令牌。HTTP 和 WebSocket 监听使用明文，限可信隔离网络。
- `GET /snapshot` 返回 `revision`、`groups` 和 `speakers`。事务写入可带 `If-Match` 和 `Idempotency-Key`。同键同操作和内容的重试返回原结果，同键不同请求或过期版本返回 409。键在当前进程中最多保留 64 条，按序列化响应合计约 8 MiB 淘汰旧项，始终保留最近一项。重启后先读快照。
- 成功的变更返回新版本、`snapshot` 和 `event`，撤销授信返回 204。使用 `ws://127.0.0.1:8927/api/v1/events?after_revision=12` 补发版本 12 之后的事件，省略查询参数只订阅新事件。历史保留最近 256 条和约 8 MiB，保留最新一条。收到 `snapshot.required` 或版本超前返回 409 时重新取快照。浏览器 WebSocket 无法直接指定 Bearer 请求头，内置 UI 在需要时通过带认证的 HTTP 刷新。
- 事件携带 `type`、`revision` 和提交时的 `snapshot`，按操作附带 `group_id` 或 `speaker_id`。播放进度、在线变化和实时 PCM 写入不逐包产生事务事件。实时界面还应定期读取快照。
- `GET /diagnostics` 返回各设备的角色、缓冲、写耗时、丢包、接收端中断、附加提前量和组内 Opus 码率。`GET /security` 返回令牌启用情况和已授信设备，不返回密钥。
- `pending_handshakes` 是正在等待设备声明的连接数，上限 64。已注册设备上限 256。`clock_dscp_set` 和每台设备的 `audio_dscp_set` 表示系统是否接受 UDP 校时和音频 TCP 的优先级请求，未取得原始套接字时音频字段为 `null`。这两个字段无法说明路由器的实际调度。
- 普通控制正文最多 4 KiB，队列、歌单和房间 EQ 最多 256 KiB。创建和修改房间时普通元数据最多 256 KiB，带封面时整个正文最多 5,900,000 字节。校准分析最多 23,000,000 字节。错误响应以 HTTP 状态为准，JSON `code` 提供原因。

## 播放、曲库和队列

| 方法与路径 | 主要参数与语义 |
| --- | --- |
| `POST /groups` | `id` 必填，可带 `name`、`members` 和下方分组设置 |
| `PATCH /groups/{id}` | `name`、`playback_state`、`preserve_volume_offsets`、`source` 或 `playlist`、`metadata`、`progress`、`artwork_base64`、`dsp`。播放状态为 `playing`、`paused`、`stopped` |
| `DELETE /groups/{id}` | 删除空的非默认组 |
| `POST /groups/{id}/control` | `command` 为 `play`、`pause`、`stop`、`seek`、`seek_relative`。定位使用 `position_ms`，相对定位允许负数 |
| 同一控制路径 | `volume` 带同名 0 至 100 的值，`volume_relative` 带同名增量，或 `mute`、`unmute`、`toggle_mute` |
| 同一控制路径 | `next`、`previous`、`repeat_one`、`repeat_all`、`repeat_off`、`shuffle`、`unshuffle` |
| `POST /groups/{id}/queue` | `append` 和 `play_next` 带 `tracks`，`move` 带 `from_index`、`to_index`，`play_index` 和 `remove` 带 `index`，`clear` 清空。索引从 0 开始 |
| `GET /playlists`、`PUT /playlists/{name}`、`DELETE /playlists/{name}` | 列出、保存、删除命名歌单。保存传 `{"source_group":"study"}` 或完整歌单。用 `{"playlist":"歌单名"}` 修改组即可加载 |
| `GET /library/tracks` | `query` 或 `q` 搜索，`artist`、`album` 精确筛选，`offset` 和 `limit` 分页，默认 100、最多 500。从结果取 `id`、`source`、`content_hash` 及可选 `duplicate_of` |
| `POST /library/refresh` | 重新扫描已授权目录，返回索引、复用和删除统计。请求体可传 `{}` |
| `POST /library/loudness/scan`、`GET /library/loudness/status` | 后台扫描并返回 202，轮询 `running`、`scanned`、`total`、`pending`、`failed`。并发刷新或扫描返回 409 |
| `GET /library/tracks/{id}/artwork`、`GET /groups/{id}/artwork` | 获取曲目或当前房间的 JPEG / PNG 封面，缺失时返回 404 |

`playlist` 是含 `tracks` 的对象，每份 1 至 512 个有限音源。可设置 `current_index`、`repeat` 为 `off`、`one` 或 `all`，以及布尔值 `shuffle`。曲目可带自己的 `metadata`。输出中的公开曲目描述会隐藏路径或请求头，保存当前列表时优先传 `source_group`。

| `source.kind` | `source.uri` |
| --- | --- |
| `file` | 授权目录内的路径，或 `local` 引用启动文件。解析真实路径后检查目录和文件类型 |
| `library` | 曲库返回的稳定曲目标识 |
| `pcm` | `app` 引用宿主提供的可定位 PCM，其他已注册的 `clips` 用内容 ID，`live` 用于实时推流 |
| `http`、`https`、`url` | 完整的 HTTP(S) URL，协议、主机和端口需要匹配白名单 |
| `test-tone` | `tone://440`，用于测试 |

网络文件支持每曲 `http_headers`，请求头不随快照、事件和状态文件返回。避免将秘密放在 URL 或元数据内。拒绝覆盖 Host、Range 等传输头和含换行的值。按 1 MiB 范围获取，支持首个请求返回完整文件，校验分段位置、总大小和 ETag，拒绝跳转。普通文件下载上限 256 MiB 和 60 秒，下载完成后再解码。无限流由宿主解码后推送 PCM。运行中切源失败时原曲继续播放。

HLS 点播支持同源、未加密、以 `#EXT-X-ENDLIST` 结束的媒体列表，允许上一级主列表并选取首个变体。每份列表最多 1 MiB，至多 512 个分段，媒体合计 256 MiB，下载总时限 120 秒。支持 MPEG-TS 和带单个 `EXT-X-MAP` 的 fMP4。拒绝外站、密钥、字节范围列表和需要切换初始化段的流。命令行通过 FFmpeg 解码本地合并的媒体文件，嵌入时需提供相应解码器或推送 PCM。

## 实时写入

1. PATCH 房间，选择实时源并启动播放。

```json
{"source":{"kind":"pcm","uri":"live","sample_rate":48000,"channels":2,"bit_depth":16,"overflow":"wait","timeout_ms":250,"idle_timeout_ms":15000},"playback_state":"playing","metadata":{"title":"直播"}}
```

2. 从 `snapshot.groups.default.live.stream_id` 获取流编号。正文使用原始交错小端 PCM，按完整采样帧分块，每个请求不超过 1 MiB。48 kHz 双声道 S16 的 20 ms 正文为 3,840 字节。

```sh
curl -fsS -H 'Content-Type: application/octet-stream' -H "X-Stream-Id: $STREAM_ID" \
  --data-binary @chunk.pcm "$base/groups/default/pcm/push"
```

3. 音频支持 1 至 8 声道、16/24/32 位整数，或 `bit_depth=32` 与 `encoding="float"`。采样率 8,000 至 384,000 Hz。`sample_rate` 为写入采样率，`playback_sample_rate` 为房间内部采样率。每 20 ms 帧数有余数时，按连续相位转换到 48 kHz。缓冲容量为两秒，最多 4,096 块。`overflow` 可选 `reject`、`wait`、`drop_oldest` 或 `drop_newest`。`wait` 等待上限 `timeout_ms` 为 0 至 5,000 ms。`idle_timeout_ms` 默认 0 表示不自动结束。读取 `buffered_frames`、`received_frames`、`dropped_frames`、`overflows`、`timeouts`、`idle_expired` 和 `underruns` 了解实际状态。
4. 满缓冲拒绝或等待超时返回 429，流已替换或已结束返回 409。可通过 PATCH 的 `progress` 对象提供 `position_ms`、`duration_ms`，传 `null` 清除。`artwork_base64` 支持编码后的 JPEG 和 PNG，传 `null` 移除。
5. POST 组控制 `{"command":"flush","stream_id":"…"}` 清空待播数据，或 `{"command":"end","stream_id":"…"}` 结束输入并排空。实时流不支持随机定位。宿主可通过进程内请求完成相同操作，见[实时 PCM 接入](server/embed/README.md#运行中控制与实时-pcm)。

## 音箱和房间

| 方法与路径 | 请求内容 |
| --- | --- |
| `PUT /groups/{id}/members` | `{"members":["left","right"]}` 替换成员，其余成员回默认组 |
| `PUT /topology` | `{"topology":{"default":["desk"],"study":["left","right"]}}` 原子调整，重复分配会失败 |
| `POST /speakers/{id}/switch-group` | `{"group_id":"study"}`，传 `{}` 轮换房间 |
| `PUT /groups/{id}/stereo-pair` | `{"left_speaker_id":"left","right_speaker_id":"right"}` |
| `POST /groups/{id}/stereo-pair/swap`、`DELETE /groups/{id}/stereo-pair` | 互换或解除。快照中的 `mode`、`warnings` 可提示缺失、重复声道或多余成员 |
| `PUT /speakers/{id}/channel-role` | `{"channel_role":"left"}`，支持 `left`、`right`、`mono`、`stereo` |
| `POST /speakers/{id}/identify` | `{}` 发出短提示音 |
| `POST /speakers/{id}/control`、`POST /groups/{id}/speaker-control` | 单台或整组下发 `volume`、`mute`、`set_channel_role` 或 `set_acoustic_delay`。分别使用 `volume`、`mute`、`channel_role`、`acoustic_delay_us` 参数，延时范围 0 至 5,000,000 µs |
| `POST /security/trusted-devices` | `{"client_id":"desk","name":"书桌音箱","trust_level":"native"}` 授予控制角色，设备在下次握手时协商 |
| `DELETE /security/trusted-devices/{id}` | 撤销权限，控制器断开。开启强制授权时，播放设备也会断开 |

设备 ID 不得为空、带首尾空白或超过 128 个 UTF-8 字节。发送端使用 `MOONPLAY_REQUIRE_TRUSTED_DEVICE=1` 或宿主的 `require_trusted_device` 开启授权列表。此时即使设备令牌正确，未登记的 ID 也会收到 `untrusted_device`。应用可用 `GET /security` 确认开关和已登记列表。

授权时建议明确传入 `trust_level`。界面默认为 `player-only`，旧接口省略该字段时按 `native` 处理。`player-only`、`readonly` 均允许按设备声明接收音频和元数据，无法通过媒体键控制房间。只有 `native` 可以协商 `controller@v1`。降权时已获得控制角色的连接断开，设备需重新握手。授权列表随房间配置保存。

设备上报只支持部分命令时，其他命令返回 409 和 `unsupported_command`。控制成功表示发送端已接受设置，检查设备回报和待确认字段才能判断是否已应用。相同 ID 的新连接通过设备令牌验证并完成握手后会接管之前的会话。回环未启用认证时拒绝重复上线。共用设备令牌不能证明单个物理设备身份，部署时应控制凭据发放。

## 音效、均衡和校准

PATCH 房间的 `dsp` 使用完整对象，传空对象关闭。增益和三段 EQ 单位为 dB。`crossfade_ms` 最多 10,000 ms，适用于歌单自动衔接。响度归一使用曲目 `replay_gain_db` 或离线分析给出的推荐增益。

```json
{"dsp":{"gain_db":-3,"eq":{"low_db":1,"mid_db":0,"high_db":-1},"peq_bands":[{"type":"peaking","freq_hz":800,"q":1,"gain_db":-2}],"limiter_enabled":true,"loudness_normalization":true,"crossfade_ms":1500}}
```

- `GET`、`PUT`、`DELETE /speakers/{id}/room-eq` 读取、设置和清除设备 EQ。PUT 使用 `{"enabled":true,"preamp_db":-3,"bands":[{"freq_hz":1000,"q":1,"gain_db":-2}]}` 或 `{"rew_text":"Filter 1: ON PK Fc 1000 Hz Gain -2 dB Q 1"}`。最多 16 段。在线设备须支持 `set_room_eq`。
- `POST /groups/{id}/calibration/start` 传 `{}`，需 2 至 16 台可用、支持声学延时的音箱。开始录音后再发请求。返回 `session_id`、设备顺序、各探测时刻与总时长。首台音箱重复发声用于估计录音时钟漂移。
- `POST /groups/{id}/calibration/analyze` 传 `{"session_id":"…","audio_base64":"…"}`，录音为 16 至 96 kHz、最长 30 秒的受支持 WAV。检查 `quality_passed` 和逐台质量，低质量需重新测量。
- `POST /groups/{id}/calibration/apply` 只传 `session_id`。设备换组、重连、延时已变化或会话已应用时拒绝过期结果。多台设备的延时在同一次事务中更新。

## 仅供宿主进程使用

[发送端宿主](server/embed/README.md)可通过 `LocalControl` 或其 C、Swift、Java 封装提交 JSON。`method` 和 `path` 使用完整的 `/api/v1/…`，可带 `body`、`id`、`idempotency_key` 和 `revision`。支持上述事务写入、实时 PCM、快照、状态、歌单、曲库扫描和查询。二进制封面由受认证 HTTP 接口读取。大体积校准录音请通过 HTTP 上传。

| 命令 | 效果 |
| --- | --- |
| `POST /api/v1/speakers/connect` | `{"client_id":"desk","host":"127.0.0.1","port":8929,"token":"…"}` 注册被动音箱并重试连接，202 表示已安排。非回环设备必须提供令牌。凭据拒绝时停止重试并发送 `speaker.auth_failed` |
| `DELETE /api/v1/speakers/desk/connection` | 移除主动连接并停止后续重试 |
| `POST /api/v1/network/changed` | 通知会话重新校时并重新解析目标地址。绑定网卡地址改变时，请由宿主重建监听器 |
