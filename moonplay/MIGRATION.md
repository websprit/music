# MoonBit 迁移评估与验证

发送端是能嵌入手机、macOS、Windows 等应用的音频角色，应用负责设备身份、音源、授权和生命周期。具体用法见[应用接入指南](server/embed/README.md)。

基线为 Rust 发送端的 `8f68dc4` 和 C++ 音箱的 `6f5da13`。现阶段以两个原程序作为互通参照。代码全部放在 `music/moonplay`，不替换原发送端程序、SDK 或设备固件。

## 能迁多少

如果要求从应用、编解码一直到声卡、时钟、SDK 和编译运行时全部只用 MoonBit，当前实现无法达到 100%。如果目标是将团队维护的协议、业务和音频处理主要用 MoonBit 实现，保留少量系统接口和已有编解码库，验证结果支持继续迁移。

| 范围 | MoonBit 占比的初始估计 | 主要边界 |
| --- | --- | --- |
| 发送端核心与已验证的宿主 | 85%–95% | 现有 C SDK、媒体库解码依赖、系统时钟和网络参数 |
| Linux / RK3308 音箱 | 75%–90% | ALSA、板级电源和音频焦点、C ABI、平台网络与编解码 |
| 两端共享的协议、时序和纯算法 | 95%–100% | 二进制格式、状态机、滤波、采样转换可以直接实现 |
| 包含 ESP-IDF 和现有 SDK 全部兼容面的总体项目 | 约 75%–90% | ESP32 启动、调度、内存和宿主回调仍需单独验证 |

以上估计以自有生产源码行数为分母，覆盖发送与播放引擎、宿主接口和平台适配，不含独立应用的界面。功能完成度需要按接口和行为验收。原项目各自的源文件物理行数约为 47774 行 Rust（`crates/*/src`，含内联测试）和 35138 行 C/C++（`src`、`include`）。其中原发送端 C 接口实现有 5125 行，音箱的 `src/host` 有 10341 行、`src/esp` 有 1742 行。这些目录同时包含可迁移的业务逻辑和需要平台适配的工作，不能简单按目录抵扣。两端现有公开 C 头分别有 68 和 36 条导出函数声明，兼容成本还包括回调线程、结构体布局和对象生命周期。

### 当前实现的实测占比

含浏览器控制台的自有生产代码共 18886 行，其中 MoonBit 为 **15521 行，约 82.2%**。扣除内嵌的网页资源后，发送、接收、共享代码与平台接入共 17873 行，MoonBit 占 **86.8%**。这些比例描述代码构成，功能差异见[验收记录](VERIFICATION.md)。

| 目录 | MoonBit | C 和头文件 | Swift / Java | HTML / CSS / JS | MoonBit 占比 | 不含网页时 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| core | 2996 | 300 | 0 | 0 | 90.9% | 90.9% |
| server | 9088 | 388 | 311 | 1013 | 84.1% | 92.9% |
| speaker | 3437 | 1353 | 0 | 0 | 71.8% | 71.8% |
| 合计 | 15521 | 2041 | 311 | 1013 | 82.2% | 86.8% |

按物理行统计，含空行和注释。C 包括 JNI、平台兼容头、Opus 绑定、网络、声卡、时钟与嵌入适配。网页的每一行多行字符串按网页语言计数，已从 `.mbt` 行数中扣除。排除测试、示例、`.mbtx` 脚本、配置、接口清单、生成物和第三方源码。FFmpeg、libopus、系统 SDK 与运行时仍是外部依赖。

在 `music/moonplay` 运行以下命令可复核四项原始计数。第一项减去第四项即为 MoonBit 行数。

```sh
production_lines() {
  rg --files core server speaker "$@" -g '!*_test.mbt' -g '!*_wbtest.mbt' \
    -g '!**/examples/**' -g '!**/example/**' -g '!**/tests/**' | xargs cat | wc -l
}
production_lines -g '*.mbt'
production_lines -g '*.c' -g '*.h'
production_lines -g '*.swift' -g '*.java'
rg '^\s*#\|' server/web*.mbt | wc -l
```

## 原项目复核发现

1. **相对音量存在算术边界问题。** `control_api.rs` 第 99 行允许 `volume_relative` 用整个 i32 范围。原 `multiroom/coordinator.rs` 第 1628 行先计算 `cur + rel` 再限制为 0 到 100，正音量加上 i32 最大值会溢出。moonplay 在相加之前先把步长限定在可产生效果的范围，[回归用例](server/levels_wbtest.mbt)覆盖两个整数极值。
2. **极端时戳可能在校时计算中溢出。** 原 `src/udp_time_sync.cpp` 第 181 行和 `src/protocol.cpp` 第 601 行直接用带符号 64 位整数做减法与求和。跨越整数边界的无效时戳可能在往返时间校验前就溢出。moonplay 在[测量入口](core/clock/clock.mbt)先限制可算术处理的范围，再验证时序和 RTT。协议层仍能无损读写 64 位时戳。
3. **跨平台对齐需要单独验收。** 9 字节帧头中的时间戳可能位于非对齐地址。RK3308 的 32 位 ARM 目标在实际 QEMU 验证中出现过 SIGBUS。现用 armhf 专属的 [兼容头](speaker/rk3308/include/moonbit_runtime.h)和编译选项切换到运行时的 memcpy 路径。未修改全局工具链。

前两项是源代码审查发现，原项目未改动。迁移版只对自身实现做了边界回归。

## 按审查顺序修复的功能

| 顺序 | 已实现的行为 | 入口和验证 |
| --- | --- | --- |
| 1 连续播放 | 单段结束时排空音频，常驻音箱等待下一次开流。支持手动切歌、自然衔接、移组、暂停和定位。App 无源时静默 | [接收会话](speaker/session.mbt)、[切歌测试](speaker/goodbye_test.mbt)、[时间线](server/playback.mbt) |
| 1 控制可信度 | 按音箱能力校验，区分设备回报与待确认设置。重试复用已提交的版本。同 ID 的已认证新连接可接管旧会话。设备设置、授权和房间配置可随换曲重启 | [设备](server/device.mbt)、[事务](server/transaction.mbt)、[恢复](server/store.mbt)、[身份](server/identity.mbt) |
| 2 通用播放 | 各组独立选源、队列、进度和音效。可按帧读取或实时推送 PCM，支持等待、丢弃、超时、清空、排空和结束事件。支持网络文件与有界 HLS 点播 | [播放器](server/media.mbt)、[实时输入](server/live.mbt)、[事件](server/events.mbt)、[点播](server/hls.mbt) |
| 3 设备接入 | 六种角色、媒体键、音频焦点、立体声配对和交换、整组转移与寻音。设备可主动连接或监听。支持 mDNS、记住发送端、网络切换、状态回调和独立主音箱转发 | [音箱 C 接口](speaker/embed/README.md)、[重连](speaker/connection.mbt)、[拓扑](server/topology.mbt)、[中继](speaker/relay/main.mbt) |
| 3 格式与弱网 | 支持单声道 PCM、32 kHz 等采样率，自动模式从 Opus 回退 PCM。根据写入压力和设备反馈调整提前量、Opus 码率，短缺口最多补两帧。可查询队列、时延、采样、标记结果及丢弃统计 | [握手](server/handshake.mbt)、[网络反馈](server/network.mbt)、[丢包补偿测试](speaker/conceal_wbtest.mbt) |
| 4 应用与音质 | 命名歌单、随机与重复、六种队列操作、曲库搜索、去重、封面、离线响度和中文网页。支持增益、均衡、限幅、响度归一、交叉淡化、Room EQ、REW、双锚点延时校准 | [控制接口](API.md)、[歌单](server/playlist.mbt)、[曲库](server/library.mbt)、[DSP](core/dsp)、[校准](server/calibration.mbt)、[网页](server/web_app.mbt) |

## 共享底层与适配

| 原实现 | moonplay | 现状 |
| --- | --- | --- |
| `Rust 发送端 src/protocol.rs`、`udp_sync.rs`、C++ `src/protocol.cpp` | [控制消息](core/control.mbt)、[二进制帧](core/frame.mbt)、[UDP](core/udp.mbt) | `player@v1`、9 字节大端头、40 字节 UGSY、UTF-8 设备哈希、精确整数时间戳 |
| Rust `runtime/group_runtime.rs`、`multiroom/coordinator.rs` | [音频调度](server/audio.mbt)、[时间线](server/playback.mbt)、[分组](server/multiroom.mbt)、[音量](server/levels.mbt) | 独立组时钟、分组转移与离线预分配。每个房间按目标采样率和格式复用计算，有界队列和单音箱慢消费隔离 |
| Rust `audio/{source,resample,flac,opus}.rs` | [音源](server/source.mbt)、[重采样](server/resample.mbt)、[FLAC](core/flac)、[Opus](core/opus) | WAV 和原生 FLAC 按需读取，32 抽头 256 相位重采样。FLAC 文件解码和协议编解码为 MoonBit。Opus 使用 libopus |
| C++ `time_filter.cpp`、`udp_time_sync.cpp`、`sync_task.cpp` | [校时](core/clock/clock.mbt)、[传输切换](core/clock/sync.mbt)、[设备发现](core/mdns)、[调度](speaker/player.mbt) | UDP 和 WebSocket 独立过滤，优先 UDP，超时回退。延迟校准和固定设备延迟独立处理 |
| C++ `audio_drift_controller.cpp`、`output_audio_processor.cpp`、`host/alsa_playout_adapter.cpp` | [漂移校正](speaker/drift.mbt)、[ASRC](speaker/asrc.mbt)、[音量与声道](core/render/output.mbt)、[ALSA](speaker/alsa) | 声卡队列反馈、±500 ppm 控制、静音和声道渐变。未验证真实硬件时间戳、功放和 Wi-Fi 漫游 |
| 原发送应用和嵌入接口 | [应用 SDK](server/embed/README.md)、[本地控制](server/local.mbt)、[HTTP 与 WebSocket](server/routes.mbt) | C、Swift、Java/JNI、Win32 宿主通过同一引擎提交控制、写入音频、轮询事件。控制台由宿主按需开放 |
| 硬件平台 | [PortAudio](speaker/portaudio)、[ESP-IDF](speaker/espidf)、[RK3308](speaker/rk3308) | 桌面输出可切换设备。板端保留时钟、内存、音频输出和网络适配层，ESP32 支持主动和被动连接、UDP 和 WS 校时、媒体键、焦点、显示、PCM、FLAC 和可选定点 Opus，固定输出 48 kHz 双声道 16 位 |

FLAC 解析参照 [RFC 9639 第 8 和第 9 节](https://www.rfc-editor.org/rfc/rfc9639.html#section-8)。本地文件可处理固定或可变块、常量、原样、固定预测、LPC、分区 Rice 和立体声去相关。网络接收只接受原发送端实时编码使用的子集。文件播放时校验单帧 CRC，不验证整轨 MD5。

## 接入前需要确认

- 新 C 头、事件、文件格式和应用生命周期有独立契约。使用原库的程序需要适配头文件、调用和回调。未提供旧状态文件和私钥的自动导入。公开身份文件与设备令牌职责分离。
- 35 个 HTTP 操作的样本结果、附加事件和保留差异见[接口逐项验收](VERIFICATION.md#接口逐项验收)。客户端应从快照读取默认组 ID。最后一个播放端离开时暂停推进该组播放时钟，返回后从原位置继续。
- 协议互通使用显式配置的 WS 路径。默认广播服务名和路径按 moonplay 命名。请在可信网络中使用，避免将明文 HTTP 或 WS 直接暴露在公网。
- 真实设备验收需覆盖双箱声学偏差、持续播放与网络漫游、硬件时间戳和欠载恢复、后台切换、内存与功耗。虚拟设备和合成录音无法代替这些测量。

迁移参考原工程 Apache-2.0 代码，保留[许可证](LICENSE)。C++ 派生文件按上游提交 `6f5da134a9163d6dcb5b351fa114fb9371832f38` 的原贡献者标注版权归属，源文件中记录了改写来源。
