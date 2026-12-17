# 在应用中运行 moonplay 发送端

应用可以在用户点击播放时启动发送端，在退出播放、切换网络或结束会话时停止它。发送端与应用运行在同一进程，支持按帧读取 PCM、文件、实时推流和指定网络来源。默认只监听本机，端口由系统分配。分组状态默认放在内存里。

| 应用 | 接口和示例 | 已经验证 |
| --- | --- | --- |
| MoonBit Native | [run 和 Listening](../host.mbt) · [接入测试](../../speaker/host_test.mbt) | 应用控制启停、切换 IPv4 和 IPv6、取消读取、重新绑定端口 |
| iPhone / iPad | [Swift 封装](platform/apple/MoonplaySender.swift) · [调用示例](examples/apple/main.swift) | iOS 16 起的 arm64 库和真机目标链接，在 arm64 模拟器运行 Swift 宿主 |
| macOS | 同一份 Swift 封装和 XCFramework | macOS 13 起的 arm64 库，在 Apple Silicon 上运行 Swift |
| Android | [Java 接口](platform/android/MoonplaySender.java) · [示例](examples/android/HostTest.java) | arm64-v8a，最低 API 28。在 Android 模拟器使用 AAR 内的 Java 类和 JNI 库 |
| Windows | [C 头文件](include/moonplay_server.h) · [Win32 工作线程](examples/windows/host.c) | x64 DLL、导入库、静态库和两个示例完成交叉构建与链接。使用 Wine 8.0 验证静态库和 DLL，原生 Windows 待验收 |
| C / C++ 和 Linux | [C 示例](examples/host.c) · [打包配置](moon.pkg) | macOS 上链接 C 宿主。Linux arm64、amd64 在容器中验证了独立发送端和接收端 |

以下命令均在 `music/moonplay` 运行。构建产物放在被 Git 忽略的 `_build` 下。仓库提供接入代码、命令行示例和回归脚本，应用自行实现 UI、音频焦点、网络授权、后台策略与文件访问。

## 本地 SDK 压缩包

解压 `moonplay-sdk.zip` 后进入 `moonplay`，接入代码和示例在 `server/embed`。预编译库用于接入验证，以下文件可直接复制到宿主工程。

| 平台 | 压缩包内的文件 |
| --- | --- |
| iOS 与 macOS | `_build/mobile/MoonplayServer.xcframework` 和 `server/embed/platform/apple/MoonplaySender.swift` |
| Android | `_build/mobile/moonplay-server.aar` |
| Windows x64 | `_build/windows/moonplay_server.dll`、`moonplay_server.lib` 和 `moonplay_server.h`。同目录的 `host.exe` 与 `worker.exe` 用于验证。静态归档需自行构建 |
| 可选音箱包 | 设置 `MOONPLAY_PACK_ARM=1` 时还会加入已构建的 `_build/linux/libmoonplay_speaker.a`。见[音箱指南](../../speaker/embed/README.md) |

要重建压缩包，请在 macOS 上先完成下文的 Apple、Android 和 Windows 构建，再运行[打包脚本](../../sdk_pack.mbtx)。已完成 RK3308 构建时可加 `MOONPLAY_PACK_ARM=1`，一并包含 `_build/linux/libmoonplay_speaker.a`。脚本要求有 `zip`、`unzip`、`cmp` 和 `shasum`，会比对 Apple、Windows 和源码的 C 头文件，并测试压缩包完整性。校验已收到的压缩包时，把 `.sha256` 文件和压缩包放在同一目录，在该目录执行最后一行括号内的 `shasum` 命令。

```sh
moon run --target native sdk_pack.mbtx
(cd _build && shasum -a 256 -c moonplay-sdk.zip.sha256)
```

压缩包、校验文件和预编译库都在 `_build` 下。`moon clean` 会清理构建目录，请先复制要保留的文件。压缩包内的 `NOTICE` 和 `THIRD_PARTY` 列出了依赖声明。

## 选择启动方式

### MoonBit 应用

在项目目录创建 `quick/moon.pkg`，声明 Native 目标和应用入口。

```moonbit
import {
  "moonplay/server",
  "moonbitlang/async",
}

supported_targets = "native"

pkgtype(kind: "executable")
```

将下面的代码保存为 `quick/main.mbt`，运行 `moon run --target native quick`。它使用系统分配的端口，运行 5 秒后收回连接和监听套接字。实际应用可以让 `await_stop` 等待用户操作。

```moonbit
async fn main {
  @server.run(
    server_id="player-1",
    name="我的手机",
    on_ready=addr => println("moonplay \{addr.http} UDP \{addr.udp}"),
    await_stop=() => @async.sleep(5000),
  )
}
```

- `run` 创建并管理 TCP 和 UDP 监听器。`on_ready` 表示音源、状态和监听器已就绪，启用发现时还要等发现套接字就绪。`await_stop` 返回或父任务取消时结束会话。等待 `run` 返回后再释放音源和复用端口。
- 已持有套接字时使用 [serve](../session.mbt)。HTTP 请求循环结束时关闭 HTTP 监听器。UDP 由调用方持有。调用方应在创建两个对象后分别注册 `defer close`，覆盖初始化期间的错误。
- 用 `source_path` 指定 WAV、FLAC 或已授权的 HTTP(S) 文件，或用 `pcm` 传入 [PcmSource](../source.mbt)。同时指定两者会报错。两者都省略时 `run` 初始静默，`serve` 为已有命令行调用保留测试音默认值。可通过 `test_tone` 显式选择。启用状态恢复后，保存的各组选择也会生效。
- `server_id` 是应用提供的公开稳定标识，`name` 是显示名，各限 128 个 UTF-8 字节。不要用令牌作为标识。`state_path` 可选，指定时使用应用自己的可写目录和独立状态文件。
- 指定 `identity_path` 时，发送端用 32 字节随机数生成公开 ID，采用不带填充的 URL 安全 Base64 编码，写入独立文件并优先于传入的 `server_id`。文件损坏会导致启动失败，应用应保留文件供排查。它仅保存公开标识，不含私钥，也不读取其他程序的密钥文件。
- `library_root`、`library_index` 和 `network_origins` 分别授权曲库、缓存和网络来源。`clips` 可注册多份可定位的应用音频。`outbound` 配置要主动连接的音箱。`control` 提供进程内命令和事件。切换 Wi-Fi 可提交 `POST /api/v1/network/changed`，让会话重新协商。绑定地址变化时需停止后重新运行。应用自行处理后台播放和系统授权。

### C / C++ 应用

```sh
moon build --target native --release --deny-warn server/embed
moon run --target native host_test.mbtx
```

macOS 和 Linux 的归档路径是 `_build/native/release/build/server/embed/embed.a`。把 [moonplay_server.h](include/moonplay_server.h) 和归档加入宿主工程。主机测试使用 C11、`-lm -pthread -ldl`。主机默认的 async WebSocket 握手还需要能加载 OpenSSL。Apple 和 Android 专用构建使用下文的可移植握手实现。静态库构建依赖 [MoonBit Native 外部函数接口](https://docs.moonbitlang.com/en/stable/language/ffi.html#native-static-libraries)。

1. 将 `moonplay_server_options` 清零，写入 `struct_size = sizeof(options)`、`context` 和必需的 `should_stop`。在专用工作线程调用 `moonplay_server_run(&options)`。不要在 UI 或音频渲染线程调用。
2. `on_ready` 提供实际 TCP 和 UDP 端口。回调在调用线程串行执行，必须尽快返回。把 UI 更新转交主线程。选项、上下文、音源和字符串在返回前保持有效且不可修改。跨线程停止标志使用原子操作或锁。
3. 持续运行时约每 20 毫秒检查一次 `should_stop`。返回非零请求停止。阻塞的 C 回调会同时阻塞停止处理。等待工作线程返回后再销毁宿主资源。
4. `MOONPLAY_OK` 表示正常结束，`MOONPLAY_BUSY` 表示当前进程已有嵌入发送实例。`MOONPLAY_INVALID_OPTIONS` 是进入运行时前的结构检查失败，例如选项结构大小不匹配、缺少 `should_stop`、同时传文件和 PCM、PCM 回调不完整或启用 `poll` 却缺少 `on_event`。检查结构初始化和回调配对。
5. `MOONPLAY_FAILED` 包含运行时参数错误、启动或运行失败。例如负端口、非法令牌、无效 UTF-8 和文件读取失败。结合 `on_error` 和启动阶段定位，文本只在回调期间有效。输入字符串使用 NUL 结尾的 UTF-8，单个最多 4096 字节，具体字段有更短限制。

嵌入层使用 MoonBit 的内部事件循环和进程级运行时，勿在已有 MoonBit 事件循环中递归调用 C 入口。MoonBit 宿主直接使用 `@server.run`。Unix 运行期间工作池使用 `SIGUSR2` 并忽略 `SIGPIPE`。返回时桥接层恢复原处理器和调用线程的信号掩码，依赖这些信号的应用需额外验证运行期间的行为。

## 从应用提供音乐

对本地文件可直接传路径。媒体库对象、应用缓存或由系统解码器提供的音频可以走 PCM 接口。Swift 使用 `MoonplaySender.PCMSource`，Java 使用 `MoonplaySender.PCMSource` 和 `Reader`，C 使用 `moonplay_pcm_source`。

| 输入 | 约定 |
| --- | --- |
| 采样率 | 8,000 至 384,000 Hz。每 20 ms 不能整分帧数的输入按连续相位转换为 48 kHz，读取帧数可变 |
| 格式 | 1 至 8 声道，16、24 或 32 位有符号小端整数，声道交错。每帧包含所有声道 |
| 长度和标识 | 已知长度且可定位，1 至 68,719,476,735 帧。`id` 非空，最多 256 个 UTF-8 字节。持久化时相同 ID 必须对应相同内容 |
| 读取 | `first_frame` 从 0 开始，`count` 以帧计。必须正好返回 `count × channels × (bit_depth / 8)` 字节。每个房间每个 20 毫秒音频块最多读取两段 |
| 失败 | C 返回负值或字节数不匹配、Swift 返回 `nil`、Java 返回 `null`、MoonBit 抛出错误都会停止相应房间的播放。控制接口仍然可用，快照显示 `source_error=read_failed` |

不同房间可以从同一音源的不同位置播放。按请求的位置读取，避免依赖一个共享的顺序游标。MoonBit 读取可以异步等待，原生回调应直接从准备好的缓冲区复制。C 的 `dst` 只在本次回调期间有效。快照用 `{"kind":"pcm","uri":"app"}` 表示宿主音源。启用持久化后会在本地保存内容标识和格式。

## 运行中控制与实时 PCM

C 宿主在 `poll` 回调中复制一条请求到 `dst`，空闲返回 0。Swift 使用 `submit(_:pcm:)`，Java 使用 `submit(String, byte[])`，返回值只表示是否成功入队。收到 `on_event` 或 `onEvent` 的 `type=reply` 后，按原请求的 `id`、状态码和 `body` 处理结果。重试写操作可提供 `idempotency_key`，并用 `revision` 限制并发写入。示例使用独立的回环实例。

```json
{"id":1,"method":"PATCH","path":"/api/v1/groups/default","body":{"source":{"kind":"pcm","uri":"live","sample_rate":48000,"bit_depth":16,"channels":2},"playback_state":"playing"}}
```

从成功回复的 `body.snapshot.groups.default.live.stream_id` 取流编号。下一条请求把该编号写入 `stream_id`。Swift 和 Java 把二进制数据作为第二个参数传入，C 在单行 JSON 后追加一个 LF 字节和 PCM。一次最多 1 MiB PCM，包头加数据合计最多 1,114,112 字节。普通 JSON 请求无需 LF。分块写入并检查回复，避免在音频线程等待。

```json
{"id":2,"method":"POST","path":"/api/v1/groups/default/pcm/push","stream_id":"<stream_id>"}
```

完成后向 `/api/v1/groups/default/control` 发送 `{"command":"end","stream_id":"<stream_id>"}`。控制回复之外还会收到独立的变更事件。设备接入与网络变化仅接受宿主进程内命令，详见[控制协议](../../API.md)。使用 C 接口的现有应用可以继续提交旧版选项大小。新字段必须清零或初始化。

Swift 和 Java 都能指定端口、状态文件、发现名称、曲库、索引和网络来源。预编译 SDK 不启动外部解码工具。对系统媒体库、受保护资源或平台解码格式，应用应先取得访问权限，再交付 PCM。HTTPS 还依赖目标平台可用的 TLS 实现和证书。

## 局域网接入

C 和 MoonBit 的 `require_trusted_device` 可启用[设备授权列表](../../API.md#音箱和房间)。Swift 传 `identity` 文件 URL 和 `requireTrustedDevice`，Android 设置 `Options.identityPath` 和 `Options.requireTrustedDevice`。启用后应先由应用授权设备。更换音源、索引或房间状态文件不会改变独立保存的公开 ID。

默认监听 `127.0.0.1`。要连接另一台设备，传入当前接口的实际 IP 和 `control_token`。推荐另设独立的 `device_token` 并且只向音箱提供这个值。未提供时，两类请求共用控制令牌。令牌限非空、无空格的可打印 ASCII 字符。`/healthz` 公开，`/moonplay` 使用音箱令牌，`/api/v1/*` 使用控制令牌。当前为 HTTP 和 WebSocket 明文传输，限可信隔离网络。

[发现与控制示例](../../README.md#查找发送端)列出了 mDNS 的名称、地址和端口要求。MoonBit 和 C 可以直接设置 `discovery_name`。平台封装也可以在收到端口回调后，由应用使用系统服务发现 API 发布 `_moonplay-server._tcp`。不要把令牌写入发现记录。启用系统服务发现和内置发现时择一使用。

- Apple 应用按实际访问方式设置本地网络说明和 Bonjour 服务类型。直接收发组播与使用系统 Bonjour 的要求不同。详见 [Apple 本地网络隐私说明](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。
- Android 归档声明 `INTERNET`。目标 SDK 37 及以上的应用还需按使用方式处理局域网访问授权。详见 [Android 局域网权限](https://developer.android.com/privacy-and-security/local-network-permission)。
- Windows 应用应由用户或部署管理方配置适用的防火墙规则。库不会自行修改防火墙。默认使用系统分配的端口，可通过 C 选项指定固定端口。

## 打包与验收

默认可直接构建 PCM 和 FLAC。若要静态编入 Opus，在构建前设置 `MOONPLAY_OPUS_SOURCE` 指向含 `include/opus.h`、`COPYING` 和源码清单的 libopus 源码根目录，保持环境变量到打包结束。可选启用 `MOONPLAY_VERIFY_OPUS=1` 让应用测试再检查 48 kHz Opus 收流。源文件选择和编译见 [opus_build.mbtx](../../opus_build.mbtx)。

### Apple

使用包含相应 SDK 的 Xcode 和 Swift 6。可只构建所需平台。组合包命令需要前三个目标已构建。

```sh
moon run --target native mobile_build.mbtx -- macos
moon run --target native mobile_build.mbtx -- ios
moon run --target native mobile_build.mbtx -- ios-sim
moon run --target native mobile_build.mbtx -- xcframework
```

把 `_build/mobile/MoonplayServer.xcframework` 添加到目标的链接依赖，并把 [MoonplaySender.swift](platform/apple/MoonplaySender.swift) 加入应用目标。它封装了模块 `MoonplayServer`，提供 `run` 和可跨线程调用的 `stop()`。每次重新开始时新建发送对象。当前打包了 macOS arm64、iOS arm64 和 iOS 模拟器 arm64，静态库无需嵌入为动态框架。参见 [Apple 多平台二进制框架](https://developer.apple.com/documentation/xcode/creating-a-multiplatform-binary-framework-bundle)。

### Android

设置 `ANDROID_NDK_HOME` 和 `JAVA_HOME`。验证使用 NDK 29，AAR 里的 Java 代码以 Java 11 为目标。

```sh
moon run --target native mobile_build.mbtx -- android
moon run --target native mobile_build.mbtx -- aar
```

把 `_build/mobile/moonplay-server.aar` 复制到应用模块的 `libs`，在 `dependencies` 中加入 `implementation(files("libs/moonplay-server.aar"))`。导入 `org.moonplay.server.MoonplaySender`，首次调用前执行 `System.loadLibrary("moonplay")`。归档包含 Java 类、`jni/arm64-v8a/libmoonplay.so` 和 [R8 保留规则](platform/android/consumer-rules.pro)。如修改包名，需同步修改 JNI 符号和规则。参见 [AAR 内容](https://developer.android.com/studio/projects/android-library#aar-contents) 和 [Android 16 KB 页兼容验证](https://developer.android.com/guide/practices/page-sizes)。

### Windows

在 Windows 原生环境可使用 MoonBit Native 与 MSVC 构建 `server/embed`，以实际输出路径为准。仓库另提供从 Unix 交叉生成 x64 产物的实验脚本。设置 `ZIG_HOME` 指向含 `zig` 和 `lib` 的 Zig 0.14.1 目录，工具链与项目路径避免空格和单引号。

```sh
moon run --target native windows_build.mbtx
```

`_build/windows` 含 `moonplay_server.dll`、导入库 `moonplay_server.lib`、C 头文件、静态归档及示例。把 DLL 和应用放在一起，链接导入库。`host.exe` 通过静态库做启停测试。`worker.exe` 通过 DLL 创建独立工作线程，接受可选的 WAV 或 FLAC 宽字符路径，提供文件时运行约 6 秒。控制台示例会等待线程退出，图形应用应异步等待，避免阻塞界面。

```powershell
.\_build\windows\host.exe
.\_build\windows\worker.exe "C:\Music\音乐 例子.flac"
```

交叉构建按 Windows 配置重新编译标准库和应用，采用 IOCP。脚本只修改临时副本，在受编译器检查保护的文件中启用 Clang 的 MS 扩展，给临时目录查询选择 `GetTempPathW` 分支。两处 `io_windows.c` 在 [CancelIoEx](https://learn.microsoft.com/en-us/windows/win32/api/ioapiset/nf-ioapiset-cancelioex) 成功后保留操作及缓冲区，等完成通知被取走再释放。脚本会核对源文件片段，升级工具链或 async 后需要复查。DLL 只导出 `moonplay_server_run`。时钟使用 [QueryPerformanceCounter](https://learn.microsoft.com/en-us/windows/win32/sysinfo/acquiring-high-resolution-time-stamps)，可选的 Opus 依赖使用 [LoadLibraryExW](https://learn.microsoft.com/en-us/windows/win32/api/libloaderapi/nf-libloaderapi-loadlibraryexw) 指定搜索目录。

可用隔离的 Wine 容器测试 x64 产物。先按[跨平台构建说明](../../README.md#可选的-linux-双端和-rk3308-音箱构建)准备 Linux amd64 音箱。主机需要 Docker 和 ffmpeg。将 `MOONPLAY_WINE_IMAGE` 设为本机已有的 Debian amd64 镜像，需含 coreutils、`/usr/lib/wine/wine64` 和 `/usr/lib/wine/wineserver64`。脚本不会拉取镜像。带 Opus 的 DLL 可以加 `MOONPLAY_VERIFY_OPUS=1`。

```sh
moon run --target native cross_build.mbtx -- amd64
moon run --target native cross_test.mbtx -- windows
```

验收覆盖静态库启停和实时 PCM、DLL 工作线程、中文文件路径、FLAC 和可选 Opus。本轮使用 Wine 8.0，尚未验证原生 Windows、MSVC 产物或实体声卡。

### 自动回归

先生成对应的 XCFramework 或 AAR。本机需有 FFmpeg。指定已启动的模拟器，脚本不创建或启动设备。Android 还需 `ANDROID_HOME`、`JAVA_HOME`、平台工具和 d8，可通过 `MOONPLAY_BUILD_TOOLS`、`MOONPLAY_ANDROID_PLATFORM` 覆盖默认的 `36.1.0` 和 `android-36`。

```sh
moon run --target native app_test.mbtx -- macos
moon run --target native app_test.mbtx -- ios-sim "$SIMULATOR_UDID"
moon run --target native app_test.mbtx -- android "$EMULATOR_SERIAL"
```

[app_test.mbtx](../../app_test.mbtx) 从成品包加载库，各运行一次文件和内存 PCM。测试检查控制令牌与设备令牌的权限，逐字节比较 100 包、88,200 帧的 44.1 kHz FLAC16 解码结果。启用 Opus 时再检查 12 包、11,520 帧以及非静音输出。Android 用 `adb forward` 只转发 TCP，走 WebSocket 校时，用后移除该端口映射。示例中的固定令牌只用于回环测试。

[mobile_build.mbtx](../../mobile_build.mbtx) 在临时工作区选用同版本 async 的可移植 SHA-1 计算 WebSocket 握手摘要，随机数据由运行时提供。iOS 选用运行时已有的子进程不可用分支，并加入 [SDK 兼容头](platform/ios/sys)。这些调整不会写入已安装的工具链和依赖。它们与 [windows_build.mbtx](../../windows_build.mbtx) 均依赖已验证的工具链版本和源码布局，升级后应重新验收。默认 Apple 与 Android 包未捆绑 Opus。
