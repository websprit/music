# moonplay

moonplay 是基于 MoonBit Native 的多房间同步音频项目。`server` 是**音频发送端**。它可以运行在手机 App、macOS App、Windows App 或 Linux 进程里。应用决定何时启动和停止、使用哪个网络接口、向音箱展示什么名称，以及从哪里取得音乐。发送端负责协调房间和时钟，同步向多个音箱播放音频。

**接入应用**请从[发送端接入指南](server/embed/README.md)开始。可以直接调用 [MoonBit 接口](server/host.mbt)，也可以使用 [Swift](server/embed/platform/apple/MoonplaySender.swift)、[Android Java/JNI](server/embed/platform/android/MoonplaySender.java) 或 [Windows C 接口](server/embed/examples/windows/host.c)。命令行示例可独立运行。

- [core](core) 实现 v1 帧、控制消息、校时包、FLAC 和共享 DSP。
- [server](server) 负责音源读取、重采样、编码、分组、播放时间线和控制接口。
- [speaker](speaker) 负责校时、缓冲、播放调度、音量、声道、漂移补偿与重连。

[应用控制与推流](API.md) 提供分组、曲库、播放队列、设备控制、DSP、校准及事件示例。[音箱嵌入指南](speaker/embed/README.md) 说明原生 SDK 的接入方式。[迁移评估](MIGRATION.md) 和[验收记录](VERIFICATION.md) 列出代码占比、复现方法和验证边界。

使用预编译包时，解压 `moonplay-sdk.zip`，在其中的 `moonplay` 目录运行命令，跳过下文的 `cd music/moonplay`。压缩包包含源码、示例、Apple XCFramework、Android AAR 和 Windows x64 动态库。[打包与校验方法](server/embed/README.md#本地-sdk-压缩包)列出了各平台文件的位置。

## 本机启动

在工作区根目录打开两个终端。验证环境使用 `moon 0.1.20261126`、`moonc v1.0.0-rc1+3c0520448`、`moonbitlang/async 0.22.11`、`moonbitlang/x 0.5.7`，需要本机 C 工具链。首次构建需能获取 `moon.mod` 中的依赖。

终端一运行发送端。命令行演示省略音源会播放 48 kHz 的 440 Hz 测试音。设置 `MOONPLAY_TEST_TONE=0` 可静默启动。嵌入 App 的 `@server.run`、C、Swift 和 Java 默认静默启动。

```sh
cd music/moonplay
moon run server/cmd -- 8927 8928
```

终端二模拟一台音箱，接收 100 个 20 ms 音频包后退出。输出目标 `-` 不访问声卡。

```sh
cd music/moonplay
moon run speaker/cmd -- 127.0.0.1 8927 100 - flac16 kitchen
```

成功时可以看到 `chunks=100 frames=96000 bytes=384000`，并能检查 `dropped`、`udp_samples` 和 `ws_samples`。要试自己的音乐，停止第一个发送端，改用下面的命令。请将示例路径替换为已有文件。

```sh
moon run server/cmd -- 8927 8928 /path/to/music.flac
```

接收端可以保存音频。文件必须是新文件，`.wav` 带文件头，其他文件名写入裸 PCM。

```sh
moon run speaker/cmd -- 127.0.0.1 8927 100 capture.wav flac16 kitchen
```

## 浏览器控制台

在本机打开 [http://127.0.0.1:8927/ui](http://127.0.0.1:8927/ui)，可以直接分房间选曲、查看音箱和队列。下面的命令从空闲状态启动，使用指定音乐目录和可选索引。若已运行同端口的演示，请先退出该进程。

```sh
mkdir -p _build/demo
MOONPLAY_LIBRARY_ROOT="$HOME/Music" MOONPLAY_LIBRARY_INDEX="$PWD/_build/demo/index.json" \
MOONPLAY_TEST_TONE=0 moon run server/cmd -- 8927 8928
```

配置了控制令牌时在界面中登录。令牌只在当前页面内使用。控制台支持搜索、封面、响度扫描、保存歌单、插播、声道配对、设备寻音、EQ 和延时校准。录音校准需用户主动授权麦克风，也可上传 WAV。

## 输入与输出

发送端位置参数依次为 WebSocket 和 HTTP 共用的 TCP 端口、校时 UDP 端口、可选的本地音频路径或 HTTP(S) 地址。端口 `0` 表示由系统分配，UDP 端口通过 `server/hello` 下发。WAV 和应用 PCM 接受 8,000 至 384,000 Hz 的整数采样率，每包 20 ms。11,025 Hz 等每包帧数有余数的输入连续转换到 48 kHz。输出按音箱能力协商。

| 输入 | 处理方式 |
| --- | --- |
| RIFF/WAVE | 1 至 8 声道整数 PCM 16、24、32 位或 IEEE Float32，含支持的 WAVE_FORMAT_EXTENSIBLE。内部转换为 24 位立体声 |
| 原生 FLAC | 单声道或立体声，16 或 24 位。要求 STREAMINFO 有总样本数，单帧至多 1 MiB。跳过封面等元数据，按帧校验 CRC |
| 应用 PCM | 宿主按采样帧位置提供可跳转的 1 至 8 声道有符号小端 PCM，支持 16、24、32 位 |
| 实时 PCM | 每组一个两秒缓冲区，支持整数及 Float32。宿主可连续写入、刷新、结束或设置空闲超时 |
| 其他文件 | 命令行通过 FFmpeg 解码 MP3、AAC、ALAC、AIFF、Vorbis、Opus、WMA、APE、原始 DSD 的 DSF 和 DFF 等。App 可使用系统解码器或自定义 `decode_file` |
| HTTP(S) 文件 | 启动参数可显式指定 URL，控制请求使用宿主设置的来源白名单。先完整下载至私有临时文件，再用文件解码路径 |
| HLS 点播 | 同源、未加密、有结束标记的 MPEG-TS 或 fMP4 列表。命令行可使用 FFmpeg 解码，详见[输入限制](API.md) |
| 测试音 | 48 kHz 立体声。支持暂停、继续和停止，文件和应用 PCM 另支持跳转 |

单个文件和可跳转的应用 PCM 默认循环，歌单按重复模式播放。直接支持的 WAV 和原生 FLAC 解码无需 FFmpeg。其他输入走命令行解码器时，先生成 48 kHz 双声道 24 位临时 WAV，达到 1 GiB 或耗时超过 120 秒时拒绝载入。具体格式取决于本机 FFmpeg 的构建选项。命令行使用 ffprobe 读取附加标签，用 FFmpeg 读取嵌入式封面。控制端通过 `MOONPLAY_LIBRARY_ROOT` 获得指定目录的读权限。在回环地址指定本地启动文件且未设目录时，命令行默认使用该文件的父目录。嵌入接口始终由宿主显式授权。

音箱参数顺序如下。

```text
moon run speaker/cmd -- [host] [port] [chunks] [output] [format] [client-id]
```

| 参数 | 默认值和可选项 |
| --- | --- |
| `host`、`port` | `127.0.0.1`、`8927` |
| `chunks` | 默认 100。`0` 表示持续接收，分组暂停或停止期间保留会话 |
| `output` | 默认 `-`。也可用文件名、`play` 调用 ffplay、`portaudio`、`portaudio:设备编号`，Linux 还可用 `alsa:default` 或 `alsa:null` |
| `format` | `0` 自动协商 PCM 位深，`16`、`24`、`mono16`、`mono24`、`flac`、`flac16`、`flac24`、`opus`、`auto`。`auto` 优先 Opus 并提供 PCM16 回退 |
| `client-id` | 默认 `moonplay-speaker`。同时在线的音箱需分别指定不同 ID |

可协商的 PCM 与 FLAC 采样率有 8、12、16、22.05、24、32、44.1、48、88.2、96、176.4 和 192 kHz。`mono16` 和 `mono24` 在发送端混成单声道 PCM，接收后复制到左右声道。Opus 固定在 48 kHz 双声道。音箱可用 PLC 补偿连续一到两包 Opus 缺口。

换曲时发送端根据握手结果重采样。重新协商改变了格式时，`-`、`play`、ALSA 和 PortAudio 可继续输出，播放器或设备会重新打开。文件输出固定为首段格式，拒绝把两种格式写进同一文件。

PCM 和 FLAC 无需额外编解码库。Opus 使用 48 kHz 双声道、16 位输入，起始码率 192 kbps，拥塞时调整到 64 至 256 kbps。动态加载支持 macOS 的 `libopus.0.dylib`、Linux 的 `libopus.so.0` 和 Windows 的 `opus.dll`、`libopus-0.dll` 或 `libopus.dll`。Apple、Android、Windows 可选静态编入 Opus。Linux ALSA 构建需要 `alsa/asoundlib.h`，运行时加载 `libasound.so.2`。`MOONPLAY_ALSA_S32=1` 可选择 S32_LE。`play` 是试听模式，ffplay 自身的缓冲不受 moonplay 的声卡时钟控制。

`moon run speaker/cmd -- --devices` 列出 PortAudio 输出设备。编译时需要 PortAudio 头文件，运行时动态加载平台共享库。PortAudio 按回调时钟估计排队帧数，预留 60 ms。ALSA 预留 25 ms，使用单调时间戳及队列深度，缺少可靠时间戳时使用延迟估计。两条路径均可通过 MoonBit 接口切换设备。

声卡输出使用 PI 控制和异步重采样修正漂移。首包会补静音，帧数包含预填充与重采样尾部。`alsa:null` 没有真实 DAC 反馈。文件模式保留按序收到的过期包并计入 `late_kept`，实时模式跳过整包已过期的音频并计入 `late`。两者都有容量上限。`max_late_us` 是相对播放时间的最大迟到量。`out_of_order`、`queue_overruns`、`no_clock` 和 `playout_cuts` 分别记录乱序、队列满、时钟失效和播放校正导致的丢弃。

## 访问与重连

默认仅监听回环地址。跨机测试时将 `MOONPLAY_BIND_IP` 设为发送端局域网 IP，非回环地址必须设置 `MOONPLAY_CONTROL_TOKEN`。当前使用 HTTP 和 ws 明文传输，限可信隔离网络，避免直接暴露到公网。

| 环境变量 | 作用 |
| --- | --- |
| `MOONPLAY_BIND_IP` | 发送端监听地址，默认 `127.0.0.1` |
| `MOONPLAY_SERVER_ID` | 稳定的公开标识，默认 `moonplay-local`。多台发送端请分别指定 |
| `MOONPLAY_IDENTITY_FILE` | 可选的独立文件。首次启动创建随机公开 ID，后续启动复用，优先于 `MOONPLAY_SERVER_ID`。请指定应用可写目录，与房间状态、索引分别存放 |
| `MOONPLAY_NAME` | 音箱在握手中收到的显示名，命令行默认取发现名称或 `moonplay` |
| `MOONPLAY_MDNS_NAME` | 可选的局域网发现名称。省略时关闭发现 |
| `MOONPLAY_STATE_FILE` | 可选的分组及设备状态文件，父目录必须可写 |
| `MOONPLAY_LIBRARY_ROOT`、`MOONPLAY_LIBRARY_INDEX` | 曲库目录，可选的本地缓存文件 |
| `MOONPLAY_NETWORK_ORIGINS` | 允许的网络音源，按逗号分隔的协议、主机、端口组合 |
| `MOONPLAY_LISTEN=1`、`MOONPLAY_SPEAKER_MDNS_NAME` | 将音箱置于监听模式，可选发布音箱名称 |
| `MOONPLAY_SPEAKER_HOST`、`MOONPLAY_SPEAKER_PORT`、`MOONPLAY_SPEAKER_ID`、`MOONPLAY_SPEAKER_TOKEN` | 发送端主动连接一台已确认的音箱，默认端口 8929 |
| `MOONPLAY_CONTROL_TOKEN` | 发送端控制接口的 Bearer 令牌，`/healthz` 公开 |
| `MOONPLAY_REQUIRE_TRUSTED_DEVICE=1` | 只允许授权列表内的设备握手。先在控制台的“管理 → 设备授权”或通过 [设备授权接口](API.md#音箱和房间)登记设备。设置 `MOONPLAY_STATE_FILE` 可跨重启保存授权 |
| `MOONPLAY_DEVICE_TOKEN` | 发送端的 WebSocket 设备令牌，省略时沿用控制令牌。moonplay 音箱需显式设置与发送端有效设备令牌相同的值 |
| `MOONPLAY_WS_PATH` | 仅用于音箱直连其他路径的发送端。默认 `/moonplay`，只接受路径，不包含地址或查询参数 |
| `MOONPLAY_AUDIO_LATENCY_US` | 音箱固定输出延迟，0 至 5000000 微秒，不含已测量的声卡队列 |
| `MOONPLAY_RETRIES` | 连续网络失败重试上限。有限包数默认 0，持续接收默认 -1 即持续重试。间隔依次为 1、2、4、8 秒，之后保持 8 秒 |
| `MOONPLAY_CONTINUOUS` | `1` 在单段结束后保持连接并累计接收包数，`0` 在单段排空后退出。默认 `chunks=0` 时为 `1`，有限包数时为 `0` |
| `MOONPLAY_SPEAKER_STATE_FILE` | 每台音箱独用的状态文件，保存上次握手确认的公开发送端 ID、声学延时和房间 EQ。与发送端状态文件分开 |
| `MOONPLAY_INTERFACE_IP`、`MOONPLAY_TARGET_ID`、`MOONPLAY_TARGET_NAME` | 使用 `auto` 地址时指定本地 IPv4，可按发送端 ID 和名称子串筛选 |
| `MOONPLAY_APPROVED_SENDER` | 自动连接并携带令牌时必须设为应用已确认的 `IPv4:端口` |

认证拒绝、格式错误或输出设备失败会直接报错。重连会丢弃旧连接的缓冲并重新校时。跨发送端重启时，首尾时间戳可能属于不同的时钟起点。多台音箱共享一个令牌时，该令牌不能证明单台设备的身份。已认证且声明有效的新会话可接管同 ID 的在线设备。

## 查找发送端

在支持组播的接口上启用发现。下面假设两台设备已在可信测试网络中，发送端的 `MOONPLAY_CONTROL_TOKEN` 与 `MOONPLAY_DEVICE_TOKEN` 已分别设好。把 `SENDER_IP` 和 `SPEAKER_IP` 换成各自设备的本地 IPv4 地址。

```sh
MOONPLAY_BIND_IP="$SENDER_IP" MOONPLAY_SERVER_ID="player-1" \
MOONPLAY_NAME="我的手机" MOONPLAY_MDNS_NAME="客厅音乐" moon run server/cmd -- 0 0
```

在接收端执行一次查询。

```sh
moon run speaker/cmd -- --discover "$SPEAKER_IP"
```

`_moonplay-server._tcp.local` 返回的 JSON 数组包含 `name`、`server_id`、`host`、`port`、`path` 和 `auth`。查询默认等待 1.5 秒，仅读取发现信息，不发送令牌或自动连接。确认结果后，使用已知设备令牌连接选定的地址和端口。发现结果本身不能证明设备身份。

指定 `auto` 后，音箱每次连接都在指定接口查询，按目标 ID 或上次连接的 ID 筛选，只有唯一匹配时才拨号。下例假设宿主已通过可信的配置渠道确认对端地址和端口，并设置了 `MOONPLAY_DEVICE_TOKEN`。无令牌时只匹配声明无需认证的服务。目标改变可显式指定新的 ID，只有握手成功才更新记忆。

```sh
MOONPLAY_INTERFACE_IP="$SPEAKER_IP" MOONPLAY_TARGET_ID="player-1" \
MOONPLAY_APPROVED_SENDER="$SENDER_IP:$SENDER_PORT" \
MOONPLAY_SPEAKER_STATE_FILE="$HOME/desk-speaker.json" \
moon run speaker/cmd -- auto 0 0 - auto desk
```

`--watch` 持续发现发送端，`--discover-speakers` 和 `--watch-speakers` 查询被动音箱。MoonBit 宿主可通过 `@discovery.watch` 在每轮传入当前网卡。每次查询使用一个 IPv4 接口，只接受同一回复中能匹配的 PTR、SRV、TXT 和 A 记录。名称为不含句点或控制字符的单个标签，UTF-8 最多 63 字节。当前没有实现名称冲突探测或多接口缓存。平台已提供发现服务时，也可以由宿主登记实际端口。协议参照 [RFC 6762 第 6.7 节](https://www.rfc-editor.org/rfc/rfc6762.html#section-6.7) 和 [RFC 6763 第 6 节](https://www.rfc-editor.org/rfc/rfc6763.html#section-6)。

## HTTP 控制示例

保持发送端和 `moon run speaker/cmd -- 127.0.0.1 8927 0 - flac16 kitchen` 运行。在第三个终端执行下列命令。开启认证时给每个控制请求附加 `-H "Authorization: Bearer $MOONPLAY_CONTROL_TOKEN"`。

```sh
base=http://127.0.0.1:8927/api/v1
curl -fsS "$base/snapshot"
curl -fsS -H 'Content-Type: application/json' -d '{"command":"volume","volume":42}' "$base/speakers/kitchen/control"
curl -fsS -H 'Content-Type: application/json' -d '{"id":"room2","name":"书房","members":["kitchen"]}' "$base/groups"
curl -fsS -H 'Content-Type: application/json' -d '{"command":"pause"}' "$base/groups/room2/control"
curl -fsS -H 'Content-Type: application/json' -d '{"command":"play"}' "$base/groups/room2/control"
curl -fsS -X PUT -H 'Content-Type: application/json' -d '{"members":[]}' "$base/groups/room2/members"
curl -fsS -X DELETE "$base/groups/room2"
```

| 路由 | 支持范围 |
| --- | --- |
| `GET /healthz`、`GET /api/v1/snapshot` | 进程健康状态、分组、成员、播放位置和音箱状态 |
| `POST /api/v1/groups` | 指定 `id`，可带 `name`、`playback_state`、`members`、`preserve_volume_offsets`。默认沿用启动音源，可指定 `{"kind":"test-tone","uri":"tone://440"}`、`{"kind":"file","uri":"local"}` 或 `{"kind":"pcm","uri":"app"}`。后两种需与启动音源匹配 |
| `PATCH /api/v1/groups/{id}` | 名称、状态、音源、歌单、元数据、实时进度、封面、DSP 和组内相对音量 |
| `PUT /api/v1/groups/{id}/members` | 替换成员。支持离线预分组。移出普通分组的音箱回到 `default`，在线音箱始终有分组 |
| `DELETE /api/v1/groups/{id}` | 仅删除空的非默认组 |
| `POST /api/v1/groups/{id}/control` | `play`、`pause` 和 `stop` 无附加参数，`seek` 与 `seek_relative` 使用 `position_ms`，`volume` 与 `volume_relative` 使用同名参数，`mute`、`unmute`、`toggle_mute` 无附加参数 |
| `POST /api/v1/speakers/{id}/control` | `volume` 取 0 至 100，`mute` 取布尔值。`set_channel_role` 使用 `channel_role`，取 `left`、`right`、`mono` 或 `stereo`。`set_acoustic_delay` 使用 `acoustic_delay_us`，取 0 至 5000000 |

写操作支持 `If-Match` 和 `Idempotency-Key`。版本过期返回 409，使用同一键重试相同请求会返回首次成功结果。单箱控制也产生版本和事件。在线状态及实时 PCM 数据包不增加版本。详见[请求限制和事件订阅](API.md)。`source_error=read_failed` 表示音源读取失败，控制服务仍会响应。

## 重启后恢复分组

启用保存时，请为每个实例选择独立的文件路径。下面的示例使用测试音。以相同参数重启后，读取最后一次成功的分组操作保存的状态。

```sh
mkdir -p _build/demo
MOONPLAY_STATE_FILE="$PWD/_build/demo/rooms.json" moon run server/cmd -- 8927 8928
```

- 保留版本、名称、成员、各组音源和歌单、队列、组音量、静音、相对音量策略、DSP、播放状态、设备设置、配对、授信及房间 EQ。采样帧位置在控制事务提交时记录。连续播放期间不会周期写盘。
- 设备重连后重新校时并按支持的命令恢复音量、静音、延时和声道。已配置的组音量和静音优先。实时 PCM、未持久化的临时连接、认证令牌、曲目 HTTP 请求头、幂等缓存与事件历史均不写入文件。
- 状态使用 moonplay 专用 JSON，限制为 1 MiB。文件路径、媒体标识和网络 URL 可能写入状态文件，请将文件保存在应用私有目录，避免把密钥放进 URL。切换启动音源后保留房间配置，原曲进度只对匹配的内容生效。已选择的独立曲目若无法重新打开，对应房间停止并上报读取失败。损坏的状态文件和并发写入冲突会阻止启动。
- 使用同目录独占锁文件 `.lock`、权限为 `0600` 的临时文件、文件同步和原子替换。目录需由发送端管理。避免多个进程编辑同一文件。保存失败时返回 HTTP 503 和 `state_save_failed`，原分组和版本保持不变。文件同步不包括父目录，断电恢复需额外验证。
- 示例写入 `_build`，清理构建目录会删除示例状态。需要长期保留时选择构建目录以外的位置。不要复用原 Rust 工程的状态文件。

## 构建与验收

在 `music/moonplay` 目录执行。包含可选测试时需要 PATH 中的 `ffmpeg`。

```sh
moon fmt --check
moon fmt --check *.mbtx
moon check --target native --deny-warn
moon info --target native
moon test --target native --deny-warn
moon test --target native --deny-warn --include-skipped
moon test --target native --release --deny-warn --include-skipped
moon build --target native --release --deny-warn
moon run --target native host_test.mbtx
```

最后一条在 macOS 或 Linux 上用 C 工具链链接并运行嵌入示例。Apple、Android 和 Windows 的打包与回归命令见[发送端接入指南](server/embed/README.md)。

主机可执行文件位于 `_build/native/release/build/{server,speaker}/cmd/cmd.exe`。`_build` 和 `.mooncakes` 已忽略。`pkg.generated.mbti` 是 `moon info` 生成的公开接口。

[双房间测试](playback_test.mbtx)会用四个本机音箱反复切歌、移组、暂停、恢复和定位，参数是每台音箱的目标包数。需要 `ffmpeg` 和 libopus。可设 `MOONPLAY_TEST_FFPLAY=1` 让第一台音箱经 ffplay 和 SDL 虚拟驱动输出。

```sh
moon run --target native playback_test.mbtx -- 3000
```

### 与原项目互通

[interop.mbtx](interop.mbtx) 通过 `MOONPLAY_REFERENCE_RUST` 和 `MOONPLAY_REFERENCE_CPP` 分别指定原 Rust 发送端和 C++ 音箱的可执行文件。默认 WebSocket 路径已改为 `/moonplay`，旧路径不会自动匹配。原 Rust 程序固定了 WebSocket 路径，运行前请将 `MOONPLAY_REFERENCE_PATH` 设置为它实际监听的路径。C++ 音箱通过 `--url` 访问新版 `/moonplay`。脚本使用随机测试令牌、本地回环端口、临时目录和虚拟输出，需要主机 libopus。

```sh
moon run --target native interop.mbtx
moon run --target native parity_test.mbtx -- all > _build/parity.jsonl
```

[功能对照脚本](parity_test.mbtx)复用上面三个环境变量，并使用 FFmpeg 生成测试音频。对照场景、验收结果和保留的差异见[验收记录](VERIFICATION.md)。

### 可选的 Linux 双端和 RK3308 音箱构建

[cross_build.mbtx](cross_build.mbtx) 使用已存在的 Docker 镜像，关闭自动拉取和构建容器网络。Linux 双端默认使用 `moonplay-linux-builder:arm64` 和 `moonplay-linux-builder:amd64`，也可用 `MOONPLAY_LINUX_IMAGE` 指定匹配架构的现有镜像。构建和测试需要 GCC、静态 libopus、curl、timeout。RK3308 使用带 Buildroot 工具链与 QEMU 的 `rk3308-buildroot-sdk:local`。脚本依赖当前工具链与 async 源文件布局，升级依赖后需复测。

```sh
moon run --target native cross_build.mbtx -- arm64
moon run --target native cross_build.mbtx -- amd64
moon run --target native cross_build.mbtx -- rk3308
MOONPLAY_OPUS_ARCHIVE=/path/to/armhf/libopus.a moon run --target native cross_build.mbtx -- rk3308
moon run --target native cross_test.mbtx -- arm64
moon run --target native cross_test.mbtx -- amd64
```

产物在 `_build/linux`。`server-arm64` 和 `server-amd64` 静态链接 Opus 编码器。`speaker-arm64`、`speaker-amd64` 用于本机架构的接收和发现。RK3308 会构建 `speaker-rk3308`、`relay-rk3308`、`libmoonplay_speaker.a` 和 C 示例 `receiver-rk3308`。提供对应架构的 libopus 归档后生成带 `-opus` 后缀的版本。armhf 使用[局部对齐兼容头](speaker/rk3308/include/moonbit_runtime.h)和 `-mno-unaligned-access`，避免对非对齐的协议字段直接执行 64 位读写。

[cross_test.mbtx](cross_test.mbtx) 的 Linux 测试在隔离的容器回环网络内运行 Linux 发送端和 QEMU ARM 音箱。先用对应 Linux 架构的音箱核对发送端发现结果。每个 QEMU 音箱以 `alsa:null` 播放 250 包，中途暂停再继续，并核对容器临时文件系统中保存的版本和播放状态。缺少静态解码器版本时会明确跳过 Opus。脚本还会检查不同回环 IP 的正向与反向连接、UDP 和 WebSocket 校时，以及 ARM 上的 C 入口。

[音箱接入指南](speaker/embed/README.md)还包括 ESP-IDF 组件构建、主音箱中继、媒体键、焦点恢复和硬件输出队列。
