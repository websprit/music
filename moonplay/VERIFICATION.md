# moonplay 功能验收

本轮以 Rust 发送端 `8f68dc4` 和 C++ 音箱 `6f5da13` 为参照，复核 moonplay `2949d64` 之后的工作区。验收顺序与[迁移清单](MIGRATION.md#按审查顺序修复的功能)一致。发送端可以是手机或桌面 App 内的服务。下文的 CLI 是本地测试入口。

| 验收项 | 可观察的结果 | 证据与复现 |
| --- | --- | --- |
| 连续播放 | 原发送端换源、下一首、自然衔接、移组、暂停后恢复，以及新版移组、恢复，七个场景的新版音箱进程都在线。切换后 450 ms 新增 84,480 至 88,320 字节 PCM | [跨进程对照](parity_test.mbtx) 中 `*-process` 与 `after-*-new`。补充[流清空与旧帧失效](speaker/player_wbtest.mbt)和[主动关闭](speaker/goodbye_test.mbt) |
| 设备控制 | 音量 40 加 5，两次同键请求都返回 45 和版本 5。并发八次同键只提交一次。相对定位与静音翻转重发时，既返回原响应，又保留后续新状态 | [事务回归](server/reliability_wbtest.mbt)、[保存失败与回滚](server/store_wbtest.mbt)。同键不同请求和过期版本返回 409 |
| 能力与恢复 | 不支持声道设置返回 409 和 `unsupported_command`，仍显示立体声。已认证的同 ID 新会话接管。重连恢复音量 33、左声道、声学延时 15,000 µs。更改启动文件后保留 Study 房间、成员、音量 42 及暂停状态 | `unsupported-channel`、`displayed-channel`、`same-id`、`on-reconnect`、`reload-other`。区分下发意图与实际回报 |
| 独立房间 | 同一发送进程同时发送两首不同的歌。换源失败时继续原曲，成功时另一组的 55 包 PCM 未改变。嵌入应用无源启动保持静默 | [两房间与实时源](speaker/sources_test.mbt)、[无源启动](server/reliability_wbtest.mbt) |
| 实时音频 | 验证分帧、三种缓冲策略、超时、清空、排空、结束和旧流写入拒绝。宿主经进程内命令提交 PCM 并接收状态与事件。末包不足 20 ms 仍交付 | [缓冲回归](server/live_wbtest.mbt)、[非整帧率](server/packetizer_wbtest.mbt)、[C 宿主](host_test.mbtx)、[接口约定](API.md#实时写入) |
| 角色与焦点 | 可信设备同时启用 player、controller、metadata、artwork、color、visualizer。仅声明 metadata 也可上线。设备按键可暂停、恢复。宿主拒绝焦点时换源不能抢占，重新授权只交付新曲目 | [设备测试](speaker/device_test.mbt)、[权限与撤销](server/identity_wbtest.mbt)、[音箱 SDK](speaker/embed/README.md) |
| 连接与输出 | 验证 mDNS、固定或记忆发送端、网络代次变化、主动连接和监听、断线重连、设备设置保存。中继输入立体声 PCM，左右分别走 PCM 与 FLAC16，两路各 24,000 帧逐样本匹配且首尾时间戳一致 | [网络重连](speaker/connection_test.mbt)、[发现测试](core/mdns/dns_wbtest.mbt)、[中继验收](host_test.mbtx) |
| 兼容与弱网 | 48 kHz 单声道、32 kHz 双声道 PCM 均可开流。无 Opus 时自动回退。模拟写入压力触发逐级降码率和提前发送，恢复后逐级升档。短缺口最多用 Opus 补两包 | [协商](server/session_wbtest.mbt)、[网络反馈](server/network_wbtest.mbt)、[补包](speaker/conceal_wbtest.mbt)、[采样率](speaker/rates_test.mbt) |
| 曲库、队列和拓扑 | 七种列表控制和六种队列操作全部返回 200。命名歌单、顺序与随机状态可恢复。验证曲库扫描、去重、搜索、封面、响度分析、缓存、配对交换、拆对、整组转移和设备寻音 | [歌单](speaker/playlist_test.mbt)、[曲库](server/catalog_wbtest.mbt)、[拓扑](server/topology_wbtest.mbt)、[接口逐项验收](#接口逐项验收) |
| 音效与测量 | 测试三档采样率的 100 ms 交叉淡化、增益、参数均衡、高低通、限幅、响度和真峰值。合成录音与实际传输的双锚点探测均还原约 18 ms 相对延时。重复应用测量返回 409 | [滤波](core/dsp/filter_test.mbt)、[响度](core/dsp/meter_test.mbt)、[探测录音](speaker/probe_test.mbt)、[漂移、反相、无效测量](server/calibration_wbtest.mbt) |
| 浏览器与事件 | `/healthz` 返回 JSON。断点订阅先收到版本 1，再收到新提交的版本 2。浏览器实测 1240、390、320 像素宽度，检查中文搜索、歌单、队列、房间、左右交换、增益及授权降级和撤销 | [浏览器控制台](README.md#浏览器控制台)、[订阅回归](speaker/sources_test.mbt)。网页尺寸和交互属于手工浏览器验收 |

## 接口逐项验收

前缀为 `/api/v1/`。每一行代表一个方法和路径模板的一次正常请求。修复前有 7 个样本的状态码与参照相同，另 28 个返回 404。本次 35 个样本的状态码均与参照相同。参照写入响应中有 14 个 `event.type`，全部一致。另 7 个响应新增了事件字段。表中的破折号表示该样本响应未携带事件类型，WebSocket 事件订阅另测。

| 操作 | 修复前 | 参照 | 当前 | 当前响应中的事件 | 对照记录 case |
| --- | ---: | ---: | ---: | --- | --- |
| `GET snapshot` | 200 | 200 | 200 | — | `snapshot` |
| `GET diagnostics` | 404 | 200 | 200 | — | `diagnostics` |
| `GET security` | 404 | 200 | 200 | — | `security` |
| `POST security/trusted-devices` | 404 | 201 | 201 | `security.changed`（新增） | `trust` |
| `DELETE security/trusted-devices/{id}` | 404 | 204 | 204 | — | `revoke` |
| `GET library/tracks` | 404 | 200 | 200 | — | `library-query` |
| `GET library/tracks/{id}/artwork` | 404 | 200 | 200 | — | `track-artwork` |
| `POST library/refresh` | 404 | 200 | 200 | — | `refresh` |
| `GET library/loudness/status` | 404 | 200 | 200 | — | `loudness` |
| `POST library/loudness/scan` | 404 | 202 | 202 | — | `loudness-scan` |
| `GET playlists` | 404 | 200 | 200 | — | `playlists` |
| `PUT playlists/{name}` | 404 | 200 | 200 | `playlist.saved` | `playlist-put` |
| `DELETE playlists/{name}` | 404 | 200 | 200 | `playlist.deleted` | `playlist-delete` |
| `POST groups` | 201 | 201 | 201 | `group.created` | `create` |
| `PATCH groups/{id}` | 200 | 200 | 200 | `group.updated` | `rename` |
| `DELETE groups/{id}` | 200 | 200 | 200 | `group.deleted` | `delete` |
| `PUT groups/{id}/members` | 200 | 200 | 200 | `topology.changed` | `members` |
| `POST groups/{id}/control` | 200 | 200 | 200 | `group.updated` | `control-pause` |
| `POST groups/{id}/queue` | 404 | 200 | 200 | `queue.updated` | `queue-append` |
| `GET groups/{id}/artwork` | 404 | 200 | 200 | — | `room-artwork` |
| `POST groups/{id}/speaker-control` | 404 | 200 | 200 | `speaker.updated`（新增） | `batch-control` |
| `PUT groups/{id}/stereo-pair` | 404 | 200 | 200 | `topology.changed` | `stereo` |
| `POST groups/{id}/stereo-pair/swap` | 404 | 200 | 200 | `group.updated` | `swap-pair` |
| `DELETE groups/{id}/stereo-pair` | 404 | 200 | 200 | `group.updated` | `clear-pair` |
| `POST groups/{id}/calibration/start` | 404 | 200 | 200 | — | `cal-start` |
| `POST groups/{id}/calibration/analyze` | 404 | 200 | 200 | — | `cal-analyze` |
| `POST groups/{id}/calibration/apply` | 404 | 200 | 200 | `calibration.apply`（新增） | `cal-apply` |
| `PUT topology` | 404 | 200 | 200 | `topology.changed` | `topology` |
| `POST speakers/{id}/control` | 200 | 200 | 200 | `speaker.updated`（新增） | `vol-ok` |
| `GET speakers/{id}/room-eq` | 404 | 200 | 200 | — | `eq-get` |
| `PUT speakers/{id}/room-eq` | 404 | 200 | 200 | `speaker.updated`（新增） | `eq-set` |
| `DELETE speakers/{id}/room-eq` | 404 | 200 | 200 | `speaker.updated`（新增） | `eq-delete` |
| `PUT speakers/{id}/channel-role` | 404 | 200 | 200 | `speaker.updated` | `role-set` |
| `POST speakers/{id}/identify` | 404 | 200 | 200 | `speaker.identify`（新增） | `identify` |
| `POST speakers/{id}/switch-group` | 404 | 200 | 200 | `topology.changed` | `switch-group` |

表内结论只涵盖已测请求。客户端还应按[控制接口](API.md)核对默认组、返回字段、事件订阅、错误和授权流程。`parity_test.mbtx` 固定了正常响应的预期状态，避免两个实现同时失败却被判成相同。

## 来源与传输

- 本地原始 12 个输入样本由同一 523 Hz 信号编码。修复前 4 个有声，本次 12 个全部输出非零 PCM。包括 48 kHz 16/24/32 位整数 WAV、Float32 WAV、32 kHz 整数 WAV、FLAC、MP3、M4A/AAC、M4A/ALAC、AIFF、Ogg Vorbis、Ogg Opus。每种都用新进程启动并接收 12 包。
- HTTP 回环 WAV、WMA v2、DSF 与 DFF 的 DSD64、有声 APE 也输出非零 PCM。另用一秒 APE 静音帧检查时长及 46,080 字节全零 PCM。有声 APE 由独立编码器从 8 秒 WAV 生成。参照程序的本次默认构建未能启动 WMA 样本。
- [HTTP 分段](server/http_audio_wbtest.mbt)检查位置、总长、ETag 及请求头隔离。[HLS 点播](server/hls_wbtest.mbt)覆盖两层播放列表和授权请求。网络文件有白名单、大小与超时上限。无限直播可由宿主解码后写入 PCM。文件解码器、传输编解码器和音质评估是三项不同的验收。
- [协议互通](interop.mbtx)中，原发送端向新版音箱传输 PCM16、PCM24、FLAC16、FLAC24 和 Opus，每种 96,000 帧，接收端丢弃数为 0。FLAC 两种位深各有 100 包重叠音频逐字节匹配。新版发送端向原音箱传输 PCM、FLAC、Opus，各超过 23 万帧，原音箱欠载计数为 0。PCM 关闭 UDP 验证 WS 校时，其余组合同时检查 UDP 与 WS。
- [并发播放](playback_test.mbtx)在两个房间切换 44.1 和 48 kHz 曲目，四个进程分别接收 44.1 kHz PCM16、44.1 kHz FLAC24、48 kHz Opus 和 48 kHz FLAC16。每个进程必须收到目标包数、帧数，丢弃、保留迟到包和重连均为 0，且两种校时计数都大于 0。

## 复现与平台覆盖

在模块根目录运行。测试环境为 macOS arm64、MoonBit Native、`moon 0.1.20261126`。模块依赖见 [moon.mod](moon.mod)。需要本机 C 工具链、FFmpeg 和 libopus。测试使用临时文件和本地回环端口。

```sh
moon fmt --check
moon fmt --check *.mbtx
moon check --target native --deny-warn
moon info --target native
moon build --target native --release --deny-warn
moon test --target native --deny-warn --include-skipped
moon test --target native --release --deny-warn --include-skipped
moon run --target native host_test.mbtx
moon run --target native playback_test.mbtx -- 3000
MOONPLAY_TEST_FFPLAY=1 moon run --target native playback_test.mbtx -- 500
```

调试版和发布版各 162 项。一次调试版并发测试暴露出普通音箱迟到约 118 ms 并丢弃 9 包的情况。将大窗口的相关计算拆成短批次并在结束后复核设备会话，新增 96 kHz 调度与失效回归。未放宽[双音箱时序测试](speaker/delay_test.mbt)的零丢弃和平均偏差小于 10 ms 的条件。修复后调试版连续通过四轮。该项测试以同机单调时钟比较回调，固定延迟 700 ms 与声学校准 60 ms 的预期提前量合计 760 ms。

四个接收进程共交付 12,000 包，完成六轮切歌、移组、暂停恢复和定位，丢弃和重连均为 0，单包最大迟到 10,151 µs。另用 ffplay 和 SDL 虚拟驱动交付 2,000 包。该结果仅说明测试进程在该段时间内的调度情况，无法推断真实无线网络的长期稳定性。

与原工程对照时，先构建两个参照程序。将 `MOONPLAY_REFERENCE_RUST` 和 `MOONPLAY_REFERENCE_CPP` 分别设为原发送端程序和音箱守护程序的绝对路径，将 `MOONPLAY_REFERENCE_PATH` 设为参照发送端实际的 WebSocket 路径。可选环境变量 `MOONPLAY_MAC_ENCODER` 指向 Monkey's Audio 命令行编码器 `mac`，本次从 13.51 的 SDK 编译。仅用于生成额外的非静音 APE 样本。执行完整对照时还会检查状态码、事件、重试、媒体键、波形与校准等断言。

```sh
moon run --target native interop.mbtx
moon run --target native parity_test.mbtx -- all > _build/functional-checks.jsonl
```

启用可选编码器时本轮产生 331 条观察记录，未启用时少两条。按 `sender`、`case` 查找，不依赖行号。记录数包含两端的观察值，不能当成功能数。修复前对照使用 318 条历史观察，接口表只比较同一组请求。脚本默认不会安装系统解码器、修改既有配置或连接真实音箱。

| 环境 | 已通过的检查 | 限制 |
| --- | --- | --- |
| 原生 C 宿主 | 发送端 20 次生命周期、旧结构大小、忙碌和参数错误、进程内实时输入。音箱端输出 20 包，检查拒绝焦点后重新授权、压低与恢复、状态、电平和网络变化。主机音频经 FLAC16 传输的 38,400 帧逐字节匹配 | 每进程各只允许一个活动 C 入口，原工程 SDK 源码和二进制需适配 |
| Apple | macOS arm64 宿主、iOS 26.5 arm64 模拟器和 XCFramework。文件与宿主 PCM 各收到 88,200 帧无损音频，Opus 各 11,520 帧非零 | iOS arm64 真机目标完成编译与链接，未上机 |
| Android | Android 16 arm64 模拟器，Java/JNI 与 AAR。两种来源分别通过 88,200 帧无损与 11,520 帧非零 Opus | `adb forward` 只转发 TCP，验证 WS 校时 |
| Windows | x64 静态库、DLL、导入库、宿主与工作线程示例。Wine 8 运行，内存 PCM 38,400 帧、含非 ASCII 文件名的 FLAC16 17,640 帧逐字节匹配，Opus 19,200 帧非零，UDP 和 WS 均有样本 | 非原生 Windows 执行。部分平台的 MoonBit 运行时与依赖 C 文件产生编译警告 |
| Linux / RK3308 | arm64 与 amd64 发送端分别与 QEMU armhf 接收端互通。PCM16、FLAC24 转 S32、Opus 各 250 包，零丢弃和重连。额外验证主动、反向连接、不同回环 IP、发现与记忆、重连、暂停恢复、状态保存、两个 C 归档 | ALSA 使用 `null`。硬件时钟不可用时明确报告。另用[错误注入](speaker/alsa/tests/recovery.c)覆盖部分写入、欠载和挂起恢复 |
| 桌面输出 | PortAudio 环形队列通过边界检查、地址与未定义行为检测。命令行另支持文件、ffplay 和 ALSA | 未采集声卡模拟输出，也未验证具体声卡的设备切换和漂移 |

跨平台构建请按[应用接入指南](server/embed/README.md#打包与验收)及 [Linux 构建指南](README.md#可选的-linux-双端和-rk3308-音箱构建)准备工具链和镜像。Apple、Android、Windows 的上述结果使用显式启用 libopus 的构建及 `MOONPLAY_VERIFY_OPUS=1`。RK3308 另构建带有 Opus 的版本，默认小型静态归档保持独立。

## ESP32

[示例固件](speaker/espidf/example)在 ESP-IDF 6.0.2、Xtensa ESP32 目标构建。PCM 与 FLAC 版 582,656 字节，加入定点 Opus 后 670,576 字节。主机测试覆盖 20 轮生命周期、错误发送端、无效校时序号、短末包、焦点、控制权限和侧带数据。

[OpenETH 测试](board_test.mbtx)使用 Espressif QEMU 9.2.2，校验应用层收到的音频。指定 `MOONPLAY_OPUS_SOURCE` 为 libopus 源码目录，`MOONPLAY_QEMU` 为支持 ESP32 与 OpenETH 的 `qemu-system-xtensa` 可执行文件。先完成本机发布构建，再运行以下命令。

```sh
moon build --target native --release --deny-warn speaker/espidf/engine
. "$IDF_PATH/export.sh"
idf.py -C speaker/espidf/tests/qemu -B "$PWD/_build/esp32-test" -DIDF_TARGET=esp32 \
  -DMOONPLAY_OPUS_SOURCE="$MOONPLAY_OPUS_SOURCE" build
MOONPLAY_VERIFY_OPUS=1 moon run --target native board_test.mbtx
```

| 传输编码 | 主动连接的非静音包 | 反向连接的非静音包 | 440 Hz 信号均衡前后峰值 |
| --- | ---: | ---: | --- |
| PCM16 | 50 / 50 | 50 / 50 | 8192 → 2058 |
| FLAC16 | 50 / 50 | 50 / 50 | 8192 → 2058 |
| Opus | 50 / 50 | 50 / 50 | 8221 → 2066 |

每组验证实际协商的编码、UDP 校时、焦点压低与恢复、元数据、电平及单箱 Room EQ。第 25 包时开启 −6 dB 前置增益和中心频率 440 Hz 的 −6 dB 滤波。记录的是解码后 PCM 的峰值。模拟网卡不支持硬件多播过滤，板端实测范围为固定地址和反向拨入。发现报文由单元测试覆盖，ESP32 的真实网络发现和 I²S 输出仍需设备验收。

## 接入时保留的差异

- 新版本使用 `/moonplay` 和独立的服务名、C 头、启动选项及状态文件。原控制端应读取 `default_group_id`，并显式处理新增事件。没有自动导入原状态文件、身份私钥或既有配对密钥。
- 设备 ID 首尾空白、控制字符和超过 128 个 UTF-8 字节一律拒绝，避免将不同设备归为同一台。建组时传入的成员立即生效。仅有离线成员时，设置房间音量返回 200 并保存，参照样本为 500。最后一个接收端离开时保存当前进度，等待重新上线。
- 控制与设备令牌分开使用。发现名称和公开 ID 不证明对端身份。带令牌的自动发现须经宿主确认可信地址。HTTP 和 WS 应部署在受信网络内。
- SDK 构建和虚拟输出无法覆盖真机双箱声学偏差、Wi-Fi 漫游、锁屏和通话恢复、持续运行下的丢包、温升、内存和功耗。应在目标硬件上同时记录时钟样本、播放队列、丢弃和硬件欠载计数。
