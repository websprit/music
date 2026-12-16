# MoonBit 迁移评估与验证

发送端是能嵌入手机、macOS、Windows 等应用的音频角色，应用负责设备身份、音源、授权和生命周期。具体用法见[应用接入指南](server/embed/README.md)。

基线为 Rust 发送端的 `8f68dc4` 和 C++ 音箱的 `6f5da13`。现阶段以两个原程序作为互通参照。代码全部放在 `music/moonplay`，不替换原发送端程序、SDK 或设备固件。

## 能迁多少

如果要求从应用、编解码一直到声卡、时钟、SDK 和编译运行时全部只用 MoonBit，当前实现无法达到 100%。如果目标是将团队维护的协议、业务和音频处理主要用 MoonBit 实现，保留少量系统接口和已有编解码库，验证结果支持继续迁移。

| 范围 | MoonBit 占自有生产源文件行数的规划估计 | 主要边界 |
| --- | --- | --- |
| 发送端核心与已验证的宿主 | 85%–95% | 现有 C SDK、媒体库解码依赖、系统时钟和网络参数 |
| Linux / RK3308 音箱 | 75%–90% | ALSA、板级电源和音频焦点、C ABI、平台网络与编解码 |
| 两端共享的协议、时序和纯算法 | 95%–100% | 二进制格式、状态机、滤波、采样转换可以直接实现 |
| 包含 ESP-IDF 和现有 SDK 全部兼容面的总体项目 | 约 75%–90% | ESP32 启动、调度、内存和宿主回调仍需单独验证 |

以上估计以自有生产源码行数为分母，覆盖发送与播放引擎、宿主接口和平台适配，不含独立应用的界面。功能完成度需要按接口和行为验收。原项目各自的源文件物理行数约为 47774 行 Rust（`crates/*/src`，含内联测试）和 35138 行 C/C++（`src`、`include`）。其中原发送端 C 接口实现有 5125 行，音箱的 `src/host` 有 10341 行、`src/esp` 有 1742 行。这些目录同时包含可迁移的业务逻辑和需要平台适配的工作，不能简单按目录抵扣。两端现有公开 C 头分别有 68 和 36 条导出函数声明，兼容成本还包括回调线程、结构体布局和对象生命周期。

### 当前实现的实测占比

| 目录 | MoonBit | C 和头文件 | Swift / Java | MoonBit 占比 |
| --- | ---: | ---: | ---: | ---: |
| core | 1721 | 219 | 0 | 88.7% |
| server | 2980 | 302 | 225 | 85.0% |
| speaker | 1793 | 190 | 0 | 90.4% |
| 合计 | 6494 | 711 | 225 | **87.4%** |

实测为 6494 ÷ 7430，按物理行统计，含注释和空行。计入 Swift、Java、JNI、C 接口和平台兼容头。排除 `*_test.mbt`、`*_wbtest.mbt`、`examples`、`.mbtx` 脚本、配置、接口清单、构建产物、第三方依赖与编译器生成的 C。仅统计共享模块和通用 C 接口，去掉 Swift、Java 和配套 JNI 时是 6494 ÷ 7081，约 91.7%。比例差异来自统计范围。完整功能仍需与原工程逐项对照，嵌入式平台和原有 SDK 兼容层是后续工作较集中的部分。

在项目目录可用以下命令复核包含平台封装的口径。

```sh
rg --files -g '*.mbt' -g '!*_test.mbt' -g '!*_wbtest.mbt' -g '!**/examples/**' core server speaker | xargs cat | wc -l
rg --files -g '*.c' -g '*.h' -g '!**/examples/**' core server speaker | xargs cat | wc -l
rg --files -g '*.swift' -g '*.java' -g '!**/examples/**' core server speaker | xargs cat | wc -l
```

## 原项目复核发现

1. **相对音量存在算术边界问题。** `control_api.rs` 第 99 行允许 `volume_relative` 用整个 i32 范围。原 `multiroom/coordinator.rs` 第 1628 行先计算 `cur + rel` 再限制为 0 到 100，正音量加上 i32 最大值会溢出。moonplay 在相加之前先把步长限定在可产生效果的范围，[回归用例](server/levels_wbtest.mbt)覆盖两个整数极值。
2. **极端时戳可能在校时计算中溢出。** 原 `src/udp_time_sync.cpp` 第 181 行和 `src/protocol.cpp` 第 601 行直接用带符号 64 位整数做减法与求和。跨越整数边界的无效时戳可能在往返时间校验前就溢出。moonplay 在[测量入口](speaker/clock.mbt)先限制可算术处理的范围，再验证时序和 RTT。协议层仍能无损读写 64 位时戳。
3. **跨平台对齐需要单独验收。** 9 字节帧头中的时间戳可能位于非对齐地址。RK3308 的 32 位 ARM 目标在实际 QEMU 验证中出现过 SIGBUS。现用 armhf 专属的 [兼容头](speaker/rk3308/include/moonbit_runtime.h)和编译选项切换到运行时的 memcpy 路径。未修改全局工具链。

前两项是源代码审查发现，原项目未改动。迁移版只对自身实现做了边界回归。

## 迁移对照

| 原实现 | moonplay | 现状 |
| --- | --- | --- |
| `Rust 发送端 src/protocol.rs`、`udp_sync.rs`、C++ `src/protocol.cpp` | [控制消息](core/control.mbt)、[二进制帧](core/frame.mbt)、[UDP](core/udp.mbt) | `player@v1`、9 字节大端头、40 字节 UGSY、UTF-8 设备哈希、精确整数时间戳 |
| Rust `runtime/group_runtime.rs`、`multiroom/coordinator.rs` | [音频调度](server/audio.mbt)、[时间线](server/playback.mbt)、[分组](server/multiroom.mbt)、[音量](server/levels.mbt) | 独立组时钟、分组转移与离线预分配。每个房间按目标采样率和格式复用计算，有界队列和单音箱慢消费隔离 |
| Rust `audio/{source,resample,flac,opus}.rs` | [音源](server/source.mbt)、[重采样](server/resample.mbt)、[FLAC](core/flac)、[Opus](core/opus) | WAV 和原生 FLAC 按需读取，32 抽头 256 相位重采样。FLAC 文件解码和协议编解码为 MoonBit。Opus 使用 libopus |
| C++ `time_filter.cpp`、`udp_time_sync.cpp`、`sync_task.cpp` | [校时](speaker/clock.mbt)、[传输切换](speaker/sync.mbt)、[调度](speaker/player.mbt) | UDP 和 WebSocket 独立过滤，优先 UDP，超时回退。延迟校准和固定设备延迟独立处理 |
| C++ `audio_drift_controller.cpp`、`output_audio_processor.cpp`、`host/alsa_playout_adapter.cpp` | [漂移校正](speaker/drift.mbt)、[ASRC](speaker/asrc.mbt)、[音量与声道](speaker/output.mbt)、[ALSA](speaker/alsa) | 声卡队列反馈、±500 ppm 控制、静音和声道渐变。未验证真实硬件时间戳、功放和 Wi-Fi 漫游 |
| Rust `src/control_api.rs` | [路由](server/routes.mbt)、[访问控制](server/access.mbt) | 已实现 README 列出的 HTTP 子集和 Bearer 令牌。未实现完整管理面和设备信任 |
| 发送端应用接口和音源回调 | [应用入口](server/host.mbt)、[PCM 回调](server/source.mbt)、[原生接口](server/embed) | 宿主管理生命周期、名称和身份，提供文件或已解码的音频。支持 Swift、Java/JNI 和 C 调用。使用新的 C 接口 |
| 发送端发现与音箱查询 | [发现协议](core/discovery)、[命令行入口](speaker/cmd/main.mbt) | 可选的单接口 IPv4 发现。查询返回地址、端口、公开标识和认证方式。设备信任由宿主处理 |
| Rust `multiroom/store.rs` 与协调器 | [变更提交](server/transaction.mbt)、[存储和恢复](server/store.mbt) | 支持可选的分组状态、版本和播放位置保存。先验证候选状态，写入成功再通知音箱。使用独立的 moonplay 文件格式 |

FLAC 解析参照 [RFC 9639 第 8 和第 9 节](https://www.rfc-editor.org/rfc/rfc9639.html#section-8)。本地文件可处理固定或可变块、常量、原样、固定预测、LPC、分区 Rice 和立体声去相关。网络接收只接受原发送端实时编码使用的子集。文件播放时校验单帧 CRC，不验证整轨 MD5。

## 验证结果

- 主机 Debug 和 Release 各通过 105 项测试，含两个需要 FFmpeg 的可选测试。去掉项目构建和依赖目录后的副本重新解析依赖、构建和运行测试也通过。
- [嵌入测试](host_test.mbtx)通过 C 的 20 次启停、回调重入拒绝、无效令牌与 UTF-8 错误恢复、Unix 信号恢复和 38,400 帧双声道回调比对。[MoonBit 宿主测试](speaker/host_test.mbt)覆盖应用名称与标识的握手、播放中停止、取消未完成的音源读取、同端口重启和 IPv4 / IPv6 切换。IPv6 回环测试同时验证音频和两路校时。
- [Apple 与 Android 回归](app_test.mbtx)从 XCFramework 和 AAR 取库。在 macOS、iOS 模拟器和 Android 模拟器分别测试文件、内存 PCM，两种输入各接收 100 包，88,200 帧均与原音频一致。音箱令牌不能读取控制快照。另用独立的 iOS Release 应用与 Android R8 Release 应用验证打包、加载、发送和主线程触发停止，Android 安装包通过 16 KB 对齐检查。
- [Windows x64 交叉构建](windows_build.mbtx)在 Wine 中测试静态库、DLL、重入、占用端口拒绝和释放后重用。Win32 工作线程读取带有中文和空格路径的 FLAC，接收 100 包。接收 PCM 与两个移动端独立应用的输出逐字节相同。交叉编译使用的 Android 和 Windows 运行时 C 源码存在上游编译警告。iOS 真机、Android 真机、Windows 真机、后台播放和真实局域网授权尚未验收。
- [双向互通](interop.mbtx)覆盖 moonplay 发送端到原 C++ 音箱的 PCM、FLAC、Opus，以及原 Rust 发送端到 moonplay 音箱的 PCM16、PCM24、FLAC16、FLAC24 和 Opus。原 C++ 音箱显式指定 `/moonplay`，原 Rust 发送端使用外部传入的参考路径。测试覆盖设备令牌、WS 单独校时、UDP 校时和音量控制。按 PTS 对齐后，16 位与 24 位无损路径分别与同位深 PCM 一致。正常完成时先发 [`client/goodbye`](speaker/goodbye_test.mbt) 再关闭 WebSocket。
- [独立 FLAC 校验](speaker/ffmpeg_test.mbt)让 FFmpeg 解码 moonplay 输出。反向的[文件测试](server/flac_wbtest.mbt)用 FFmpeg 生成 10 组文件。另以 44.1 kHz、双声道、16 位文件端到端录取 100 包，WAV 为 88200 帧、2 秒，原文件和录音的解码 PCM SHA-256 一致。
- [多房间回归](speaker/multiroom_test.mbt)覆盖独立进度、在线移组、离线再加入、版本冲突、非法请求与成员排序。[延迟测试](speaker/delay_test.mbt)验证一台音箱提前 760 ms 发送 PCM，另一台播放时间戳持续每包递增 20 ms。
- [重启和并发测试](speaker/restart_test.mbt)验证保留文件进度并从指定采样位置恢复、离线归组、过期版本及写入失败时重试。12 个并发请求使用同一 `If-Match` 时，1 个成功、11 个冲突。另有[存储测试](server/store_wbtest.mbt)覆盖文件损坏、重复成员、独占锁、非预期改写、失败回滚与断线音箱隔离。
- [跨架构回归](cross_test.mbtx)在 Linux arm64 和 amd64 容器上分别验证了原生架构的发现查询，再分别连接 3 个 QEMU armhf 音箱。PCM16、FLAC24 和 Opus 分别接收 250 包，经历暂停和继续，丢弃、重试、ALSA 恢复均为 0。两个 Linux 构建保存的分组版本均为 4，状态为播放中。输出为 `alsa:null`，无物理音箱。
- **压力测试仍有迟到。** Linux arm64 容器内双房间、四客户端、44.1 kHz FLAC 输入，在循环播放中执行跳转、暂停、切组和继续。普通 Release 四台共播放 8000 包，另有 1 包因迟到 24.8 ms 被跳过。AddressSanitizer 版本共播放 10000 包，另有 8 包迟到被跳过，未报告内存访问错误。同样的分组操作在 macOS Release 直接运行时，四台共播放 12000 包，丢弃与重试均为 0，最大调度迟到 6.585 ms。三轮均为虚拟接收。记录反映当前运行环境，不能据此给出硬件丢包率或同步精度承诺。

## 后续验收顺序

1. 先用真实 RK3308 的 ALSA 时钟、外部回录和至少两台音箱，测量启动偏差、长期漂移、Wi-Fi 切换、欠载恢复及 CPU 峰值。对比同样设备上的原 C++ 实现。
2. 在移动与桌面设备上补测局域网权限、挂起和恢复、接口切换、发现冲突与多网卡。补足可信绑定和单台设备设置的持久化，补测断电恢复和与 Rust 旧状态文件的迁移。再扩展曲库、歌单、多音源、DSP、其他协议角色与控制面。
3. 以原发送端和音箱的公开 C 头文件为兼容目标，验证结构体尺寸、符号、线程回调、停止销毁顺序和反复启停。现有发送端静态库和 DLL 使用新的 C 接口。原静态库还不能直接替换。

迁移参考原工程 Apache-2.0 代码，保留[许可证](LICENSE)。C++ 派生文件按上游提交 `6f5da134a9163d6dcb5b351fa114fb9371832f38` 的原贡献者标注版权归属，源文件中记录了改写来源。
