# moonplay

moonplay 是基于 MoonBit Native 的多房间同步音频项目。`server` 是**音频发送端**。它可以运行在手机 App、macOS App、Windows App 或 Linux 进程里。应用决定何时启动和停止、使用哪个网络接口、向音箱展示什么名称，以及从哪里取得音乐。发送端负责协调房间和时钟，同步向多个音箱播放音频。

**接入应用**请从[发送端接入指南](server/embed/README.md)开始。可以直接调用 [MoonBit 接口](server/host.mbt)，也可以使用 [Swift](server/embed/platform/apple/MoonplaySender.swift)、[Android Java/JNI](server/embed/platform/android/MoonplaySender.java) 或 [Windows C 接口](server/embed/examples/windows/host.c)。命令行示例可独立运行。

- [core](core) 实现 v1 帧、控制消息、校时包、FLAC 和共享 DSP。
- [server](server) 负责音源读取、重采样、编码、分组、播放时间线和控制接口。
- [speaker](speaker) 负责校时、缓冲、播放调度、音量、声道、漂移补偿与重连。

[迁移评估和测试记录](MIGRATION.md) 包含原项目对照、代码占比、已知差异和设备验证计划。

使用预编译包时，解压 `moonplay-sdk.zip`，在其中的 `moonplay` 目录运行命令，跳过下文的 `cd music/moonplay`。压缩包包含源码、示例、Apple XCFramework、Android AAR 和 Windows x64 动态库。[打包与校验方法](server/embed/README.md#本地-sdk-压缩包)列出了各平台文件的位置。

## 本机启动

在工作区根目录打开两个终端。验证环境使用 `moon 0.1.20261126`、`moonc v1.0.0-rc1+3c0520448`、`moonbitlang/async 0.22.11`，需要本机 C 工具链。首次构建需能获取 `moon.mod` 中的依赖。

终端一运行发送端。省略音源会循环发送 48 kHz 的 440 Hz 测试音。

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

## 输入与输出

发送端位置参数依次为 WebSocket 和 HTTP 共用的 TCP 端口、校时 UDP 端口、可选的本地音频路径。端口 `0` 表示由系统分配，UDP 端口通过 `server/hello` 下发。支持 44100、48000、88200、96000 和 192000 Hz。

| 输入 | 处理方式 |
| --- | --- |
| RIFF/WAVE | 1 至 8 声道整数 PCM，16、24、32 位，含 PCM 格式的 WAVE_FORMAT_EXTENSIBLE。内部转换为 24 位立体声 |
| 原生 FLAC | 单声道或立体声，16 或 24 位。要求 STREAMINFO 有总样本数，单帧至多 1 MiB。跳过封面等元数据，按帧校验 CRC |
| 应用 PCM | 宿主按采样帧位置提供可跳转的 1 至 8 声道有符号小端 PCM，支持 16、24、32 位。可直接读取内存或媒体解码器缓存 |
| 测试音 | 48 kHz 立体声。支持暂停、继续和停止，文件和应用 PCM 另支持跳转 |

文件和应用 PCM 循环播放。发送端根据文件头识别格式，运行时读取 WAV 和 FLAC 均不依赖 FFmpeg。HTTP 只能引用启动时提供的音源或测试音，不能指定任意本地路径。

音箱参数顺序如下。

```text
moon run speaker/cmd -- [host] [port] [chunks] [output] [format] [client-id]
```

| 参数 | 默认值和可选项 |
| --- | --- |
| `host`、`port` | `127.0.0.1`、`8927` |
| `chunks` | 默认 100。`0` 表示持续接收，分组暂停或停止期间保留会话 |
| `output` | 默认 `-`。文件名、`play` 调用 ffplay、Linux 的 `alsa:default` 或 `alsa:null` |
| `format` | `0` 自动协商 PCM 位深，`16`、`24`、`flac`、`flac16`、`flac24`、`opus` |
| `client-id` | 默认 `moonplay-speaker`。同时在线的音箱需分别指定不同 ID |

PCM 和 FLAC 无需额外编解码库。Opus 使用 48 kHz 双声道、16 位输入和 192 kbps 编码，使用动态链接时，macOS 可加载 `libopus.0.dylib`，Linux 可加载 `libopus.so.0`，Windows 可从应用目录或系统目录加载 `opus.dll`、`libopus-0.dll` 或 `libopus.dll`。移动端示例使用 PCM 和 FLAC。Linux ALSA 需要构建时存在 `alsa/asoundlib.h`，运行时可加载 `libasound.so.2`。`play` 是试听模式，ffplay 自身的缓冲不受 moonplay 的声卡时钟控制。

声卡端提前 25 ms 送样，通过 `snd_pcm_delay`、PI 控制和异步重采样修正漂移。首包会补静音，帧数包含预填充与重采样尾部。`alsa:null` 没有真实 DAC 反馈。文件模式保留按序收到的过期包并计入 `late_kept`，实时模式跳过整包已过期的音频并计入 `late`。两者都有容量上限。`max_late_us` 是相对播放时间的最大迟到量。`out_of_order`、`queue_overruns`、`no_clock` 和 `playout_cuts` 分别记录乱序、队列满、时钟失效和播放校正导致的丢弃。

## 访问与重连

默认仅监听回环地址。跨机测试时将 `MOONPLAY_BIND_IP` 设为发送端局域网 IP，非回环地址必须设置 `MOONPLAY_CONTROL_TOKEN`。当前使用 HTTP 和 ws 明文传输，限可信隔离网络，避免直接暴露到公网。

| 环境变量 | 作用 |
| --- | --- |
| `MOONPLAY_BIND_IP` | 发送端监听地址，默认 `127.0.0.1` |
| `MOONPLAY_SERVER_ID` | 稳定的公开标识，默认 `moonplay-local`。多台发送端请分别指定 |
| `MOONPLAY_NAME` | 音箱在握手中收到的显示名，命令行默认取发现名称或 `moonplay` |
| `MOONPLAY_MDNS_NAME` | 可选的局域网发现名称。省略时关闭发现 |
| `MOONPLAY_STATE_FILE` | 可选的发送端分组状态文件。使用已有可写目录下的新文件路径，或同一音源的 moonplay 状态文件 |
| `MOONPLAY_CONTROL_TOKEN` | 发送端控制接口的 Bearer 令牌，`/healthz` 公开 |
| `MOONPLAY_DEVICE_TOKEN` | 发送端的 WebSocket 设备令牌，省略时沿用控制令牌。moonplay 音箱需显式设置与发送端有效设备令牌相同的值 |
| `MOONPLAY_WS_PATH` | 仅用于音箱直连其他路径的发送端。默认 `/moonplay`，只接受路径，不包含地址或查询参数 |
| `MOONPLAY_AUDIO_LATENCY_US` | 音箱固定输出延迟，0 至 5000000 微秒，不含已测量的声卡队列 |
| `MOONPLAY_RETRIES` | 连续网络失败重试上限。有限包数默认 0，持续接收默认 -1 即持续重试。间隔依次为 1、2、4、8 秒，之后保持 8 秒 |

认证拒绝、格式错误或输出设备失败会直接报错。重连会丢弃旧连接的缓冲并重新校时。跨发送端重启时，首尾时间戳可能属于不同的时钟起点。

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

该实现使用单个 IPv4 接口和一次性 PTR 查询，只接受同一回复中能匹配的 PTR、SRV、TXT 和 A 记录。名称为不含句点或控制字符的单个标签，UTF-8 最多 63 字节。当前没有实现名称冲突探测或多接口缓存。平台已提供发现服务时，也可以由宿主登记实际端口。协议参照 [RFC 6762 第 6.7 节](https://www.rfc-editor.org/rfc/rfc6762.html#section-6.7) 和 [RFC 6763 第 6 节](https://www.rfc-editor.org/rfc/rfc6763.html#section-6)。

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
| `PATCH /api/v1/groups/{id}` | 名称、播放状态、是否保留成员间音量差 |
| `PUT /api/v1/groups/{id}/members` | 替换成员。支持离线预分组。移出普通分组的音箱回到 `default`，在线音箱始终有分组 |
| `DELETE /api/v1/groups/{id}` | 仅删除空的非默认组 |
| `POST /api/v1/groups/{id}/control` | `play`、`pause` 和 `stop` 无附加参数，`seek` 与 `seek_relative` 使用 `position_ms`，`volume` 与 `volume_relative` 使用同名参数，`mute`、`unmute`、`toggle_mute` 无附加参数 |
| `POST /api/v1/speakers/{id}/control` | `volume` 取 0 至 100，`mute` 取布尔值。`set_channel_role` 使用 `channel_role`，取 `left`、`right`、`mono` 或 `stereo`。`set_acoustic_delay` 使用 `acoustic_delay_us`，取 0 至 5000000 |

分组变更和分组控制支持 `If-Match`，可使用快照返回的 `ETag`。过期版本返回 409。音箱独立控制和在线状态变化不递增分组版本。控制请求体上限为 4096 字节。默认配置保存在进程内，重启后清空。`source_error=read_failed` 表示播放中音源读取失败，控制服务仍会响应。

## 重启后恢复分组

启用保存时，请为每个实例选择独立的文件路径。下面的示例使用测试音。以相同参数重启后，读取最后一次成功的分组操作保存的状态。

```sh
mkdir -p _build/demo
MOONPLAY_STATE_FILE="$PWD/_build/demo/rooms.json" moon run server/cmd -- 8927 8928
```

- 保留分组版本、名称、显式指定的成员、音源、组音量与静音设置、是否保留音量差、播放状态和采样帧位置。进度在分组操作时记录。连续播放期间不会周期写盘。
- 发送端重启后音箱需重新连接。已分配的设备先显示离线。未显式分组的临时连接、单台设备的控制命令、校时状态、硬件延迟和令牌不保存。
- 状态为 moonplay 专用 JSON，限制为 1 MiB。文件音源会记录绝对路径、大小、修改时间、采样率和帧数。应用 PCM 记录内容 ID、采样格式和帧数。启动参数必须匹配。文件损坏、音源变化或实例冲突会使启动失败。请为其他音源另选路径，保留原文件以便恢复。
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

### 与原项目互通

[interop.mbtx](interop.mbtx) 通过 `MOONPLAY_REFERENCE_RUST` 和 `MOONPLAY_REFERENCE_CPP` 分别指定原 Rust 发送端和 C++ 音箱的可执行文件。默认 WebSocket 路径已改为 `/moonplay`，旧路径不会自动匹配。原 Rust 程序固定了 WebSocket 路径，运行前请将 `MOONPLAY_REFERENCE_PATH` 设置为它实际监听的路径。C++ 音箱通过 `--url` 访问新版 `/moonplay`。脚本使用随机测试令牌、本地回环端口、临时目录和虚拟输出，需要主机 libopus。

```sh
moon run --target native interop.mbtx
```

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

产物在 `_build/linux`。`server-arm64`、`server-amd64` 静态链接 Opus 编码器。`speaker-arm64`、`speaker-amd64` 用于本机架构的接收和发现。`speaker-rk3308` 支持 PCM 和 FLAC，并尝试动态加载 Opus。可选的第四条构建命令从原 SDK 归档链接 Opus 解码器，生成 `speaker-rk3308-opus`。armhf 使用[局部对齐兼容头](speaker/rk3308/include/moonbit_runtime.h)和 `-mno-unaligned-access`，避免对非对齐的协议字段直接执行 64 位读写。

[cross_test.mbtx](cross_test.mbtx) 只在隔离的容器回环网络内运行 Linux 发送端和 QEMU ARM 音箱。先用对应 Linux 架构的音箱核对发送端发现结果。每个 QEMU 音箱以 `alsa:null` 播放 250 包，中途暂停再继续，并核对容器临时文件系统中保存的版本和播放状态。缺少静态解码器版本时会明确跳过 Opus。
