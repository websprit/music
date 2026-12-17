# moonplay 音箱接入指南

音箱既可以主动连接发送端，也可以监听自己的端口，等待 App 拨入。Linux、macOS 等宿主可直接调用 [MoonBit 接口](../session.mbt) 或 [C 接口](include/moonplay_speaker.h)。ESP32 使用下文的精简接收组件。所有构建命令从 `music/moonplay` 运行。

## 主机和板端

```sh
moon build --target native --release --deny-warn speaker/embed
cc -std=c11 -O2 -Ispeaker/embed/include speaker/embed/examples/host.c \
  _build/native/release/build/speaker/embed/embed.a -pthread -ldl -lm -o _build/receiver
moon run --target native host_test.mbtx
```

[宿主示例](examples/host.c)是自动验收程序，假定特定的音源和控制顺序，直接用 `host_test.mbtx` 可以启动配套发送进程。业务程序只需包含 `moonplay_speaker.h`，零初始化选项，并在自己的工作线程调用 `moonplay_speaker_run`。最小接入示意如下。

```c
#include "moonplay_speaker.h"

int receive_music(const char *address, int port, const char *token, void *device,
                  int32_t (*format)(void *, int32_t, int32_t),
                  int32_t (*write_pcm)(void *, const uint8_t *, int32_t, int64_t),
                  int32_t (*stopped)(void *)) {
    moonplay_speaker_options options = {0};
    options.struct_size = sizeof(options);
    options.host = address;
    options.port = port;
    options.client_id = "living-room-left";
    options.token = token;
    options.max_retries = -1;
    options.context = device;
    options.on_format = format;
    options.on_pcm = write_pcm;
    options.should_stop = stopped;
    return moonplay_speaker_run(&options);
}
```

- 这个阻塞调用在单个进程内同时只允许一个接收实例。所有回调运行在调用线程。选项、上下文、UTF-8 字符串必须保留到返回。回调的 PCM、JSON 和二进制载荷仅在回调期间有效，需要排队时复制。信号与运行时约束同[发送端](../../server/embed/README.md#c--c-应用)。
- `client_id` 用于分组与设备设置恢复，区分大小写，最多 128 个 UTF-8 字节，禁止首尾空白或控制字符。主机和端口指定发送端。`listen=1` 时改为本机监听 IP 和端口，非回环必须提供 `token`。`discovery_name` 可选发布被动音箱，要求 IPv4 网卡。
- `codec` 留空或 `auto` 时优先协商 Opus，可回退 PCM。也可指定 `pcm`、`flac` 或 `opus`。`bit_depth` 可选 0、16、24，Opus 固定 16 位。每次开流先通知 `on_format`。`on_pcm` 收到的是解码、增益和声道处理后的交错双声道小端整数。两类回调返回非零将停止接收。
- `chunk_limit=0` 表示常驻，必须提供 `poll` 或 `should_stop`。切歌、移组和 `stream/end` 保留会话。正数用于有限接收。`max_retries` 为连续传输故障的重试次数，`0` 禁用，`-1` 不限。认证、协议和输出错误直接报错。`should_stop` 可以在等待连接或重试期间终止工作，跨线程标记请使用原子变量。
- 返回值 `0` 表示正常结束，`1` 表示结构大小、回调组合、端口、重试或接收上限无效，`2` 表示进程内已有接收实例，`3` 表示运行时配置或会话失败。`on_error` 和 `on_retry` 分别报告失败和退避毫秒数。旧 SDK 的函数名、结构布局和二进制接口不能直接复用。

## 媒体键、焦点和屏幕

`poll` 空闲返回 `MOONPLAY_IDLE`，有操作时填充整数参数并返回 [moonplay_key](include/moonplay_speaker.h)。不要等待用户输入。MoonBit 宿主对应 [Device](../device.mbt) 和 `DeviceAction`。

| 场景 | 调用约定 |
| --- | --- |
| 打开设备前 | 可选 `on_focus_request` 返回 0 表示允许打开。非零表示由其他音源占用，发送 `external_source`，不调用 `on_format` 或 `on_pcm`。此时仍可接收新曲目的元数据。由 `poll` 显式返回 FULL 或 DUCK 后，先用最新格式重新打开设备，再开始回调 PCM。MoonBit 对应 `receive` 的 `request_focus` 参数，返回 `true` 表示允许，需同时传入 `device` |
| 本地输出 | `MOONPLAY_LOCAL_VOLUME` 取 0 到 100，`MOONPLAY_LOCAL_MUTE` 取 0 或 1，`MOONPLAY_LOCAL_DELAY_US` 最多 5,000,000 微秒 |
| 房间媒体键 | `controller=1` 且发送端显式授权 `native` 后，可发播放、暂停、停止、上一首、下一首、绝对或相对定位（毫秒）、音量及静音。设备端退出使用 `MOONPLAY_STOP_CLIENT` |
| 蓝牙或来电 | 压低用 `MOONPLAY_FOCUS_DUCK`，传负 dB，默认 −15 dB。`MOONPLAY_FOCUS_LOST` 清空旧缓冲并上报不可用。若有控制权且 `pause_on_loss=1`，首次失焦还会暂停组 |
| 重新获得焦点 | `MOONPLAY_FOCUS_FULL` 恢复本地输出。房间已暂停时由用户或宿主显式继续播放，避免覆盖他人的暂停 |
| 屏幕 | `on_event` 接收含元数据、进度、色彩和控制状态的 UTF-8 JSON。`on_data` 类型 8 至 11 为封面槽位，16 为双字节大端均方根电平，20 为单字节峰值。时间戳以发送端时间线的微秒计 |

授信、切换分组、立体声、延时校准和均衡见[应用控制接口](../../API.md)。建议使用独立的控制与设备令牌，并限制在可信网络内。设备 ID 和 mDNS 名称不能作为认证凭据。

## 自动连接与网络切换

- 固定地址模式沿用 `host` 和 `port`。选择自动发现时，在 C 中设 `host="auto"`、`port=0` 并提供 `interface_ip(context)` 回调，返回当前网卡 IPv4。可选 `server_id` 和 `server_name_filter` 分别按公开 ID 和区分大小写的名称子串筛选。自动发现与被动监听互斥。
- 可设置 `state_path`，首次启动在应用私有目录建立状态文件。每秒检查一次变化，断开和返回前也会尝试保存。文件绑定本音箱 ID，保留最后成功握手的发送端 ID、声学延时和房间 EQ，不存地址、令牌和声道分工。重复占用、解析失败或设备 ID 不匹配会报错。更换发送端时显式传入新的 ID 或地址。
- 目标 ID 优先于历史 ID。没有指定或记住 ID 时，过滤后必须有且只有一个候选。使用令牌时，`accept_sender(context, server_id, address, port)` 必须独立核对可信地址和端口并返回正数。公开 ID 和名称仅用来筛选。发现无匹配或有歧义时按 `max_retries` 退避。服务端握手的 ID 必须与发现结果一致。
- 可提供 `network_generation(context)`。离线时返回负值，联网时返回非负值，切换网络时更改这个值。每 40 毫秒检查一次。变化会取消正在进行的发现、连接或重试，清空旧流和旧时钟，恢复后立即重新连接。离线期间如需停止，请实现 `should_stop`。所有回调应快速返回，`interface_ip` 返回的字符串至少在下次宿主回调前有效。
- MoonBit 通过 `@speaker.receive` 的 `auto_discovery`、`state_path` 和 `network_generation` 传入相同设置。命令行用法见[查找发送端](../../README.md#查找发送端)。

## 硬件时钟

设置 `latency_us` 补偿固定硬件延迟，范围为 0 到 5,000,000 微秒。需要漂移校正时同时提供 `queued_frames` 和 `flush`，并以 `lead_us` 指定 0 至 100,000 微秒的预留时间。`queued_frames` 返回仍在声卡队列中的采样帧数，无法估算时返回负值。输出回调必须迅速将 PCM 交给设备队列，`flush` 要立即丢弃旧流。不要把发送端的 PTS 直接当成本机系统时间。

- [ALSA](../alsa/sink.mbt) 支持 S16_LE、S24_3LE 和 S32_LE。`observation()` 区分不可用、估算和单调时间戳，并报告样本年龄。`switch_device` 先尝试打开新设备。设置 `MOONPLAY_ALSA_S32=1` 可测试 32 位输出。
- [PortAudio](../portaudio/sink.mbt) 提供设备枚举和运行中切换。`moon run speaker/cmd -- --devices` 查询编号。`moon run speaker/cmd -- 127.0.0.1 8927 0 portaudio 16 desk` 使用默认设备，也可用 `portaudio:编号`。构建时需要头文件，运行时需要共享库。回调时钟与环形缓冲的观测值用于校正排队延迟。

## RK3308 与主音箱转发

[跨平台构建](../../README.md#可选的-linux-双端和-rk3308-音箱构建)生成 `_build/linux/libmoonplay_speaker.a`。与 `speaker/embed/include/moonplay_speaker.h` 一起使用，编译链接参数见 [cross_build.mbtx](../../cross_build.mbtx)。可选 `-opus.a` 版本要求同架构 libopus。设置 `MOONPLAY_PACK_ARM=1` 后运行 `sdk_pack.mbtx` 可将基础版静态库随 SDK 分发。

[主音箱示例](../relay/main.mbt)把宿主解码出的 48 kHz 双声道 S16_LE 分给多个音箱。也可以把本机播放器作为其中一个接收端。以下命令分别在三个终端运行。先启动中继，两个接收端上线后开始读取音频。

```sh
ffmpeg -nostdin -v error -i song.flac -ac 2 -ar 48000 -f s16le - | \
  moon run speaker/relay/cmd -- 8927 8928 east west
moon run speaker/cmd -- 127.0.0.1 8927 0 - 16 east
moon run speaker/cmd -- 127.0.0.1 8927 0 - flac16 west
```

省略最后两个 ID 可向同组音箱广播。`-` 是虚拟输出，试听请换成已配置的声卡。常驻音箱在中继停止后会等待重连，测试结束可用 Ctrl+C 停止。`@relay.run` 的读取回调每次返回 1 至 96,000 个完整采样帧，结束返回 `None`。接收端过慢时通过两秒实时缓冲传递背压。

## ESP32

[ESP-IDF 组件](../espidf/component/include/moonplay_esp.h)把接收、解码、时钟、音量、声道和焦点处理放在 [MoonBit 引擎](../espidf/engine/receiver.mbt)，由 [IDF 适配器](../espidf/component/adapter.c)负责网络和调度。使用设备令牌、独立的 UDP 与 WebSocket 校时，支持静音、声学延时、清空和重新开流。

| 配置 | 行为 |
| --- | --- |
| `host = NULL` | 监听 `port`，验证 Bearer 令牌，只接受一个发送端。示例用 8929 |
| `host = "192.168.1.2"` | 主动连接固定 IPv4 与指定端口，断线后退避重试。可用 `server_id` 检查对端声明 |
| `host = "auto"` | 经默认接口用 mDNS 搜索。必须配置已配对的 `server_id`，还要让 `accept_sender` 根据宿主保存的受信地址做独立校验，返回正数才会发送令牌。多个不同地址声明同一 ID 时拒绝连接 |
| `network_generation` | 离线返回负数，切网时改变返回值。为避免断开后使用旧连接，适配器会重新建立会话 |
| `flags` | 默认 PCM。开启 `MOONPLAY_ESP_FLAC` 或 `MOONPLAY_ESP_OPUS` 后依次优先选择可用的 Opus、FLAC、PCM。`MOONPLAY_ESP_WS_ONLY` 禁用 UDP |
| `poll` | 可通过 `on_focus_request` 拒绝开流，等待 FULL 或 DUCK。读取媒体键、本地音量、声学延时或焦点变化。组控制要求设置 `MOONPLAY_ESP_CONTROLLER` 并得到授权。失焦时可以用 `MOONPLAY_ESP_PAUSE_ON_LOSS` 请求暂停 |
| `MOONPLAY_ESP_ROOM_EQ` | 允许发送端下发单箱均衡、前置增益和最多 16 段滤波。只在板端有足够计算余量时打开，在目标板上测量最长处理时间和输出欠载 |
| `on_event`、`on_data` | 订阅 `DISPLAY`、`METERS`、`ARTWORK` 可接收元数据、电平和封面。封面协商上限为 256 × 256、8183 字节。回调只在调用期间持有数据 |

输出为 48 kHz 双声道 S16_LE，每个回调最多 20 ms，末包可短于 20 ms。缓存编码帧至多 64 包或 38490 字节，先达到的上限生效。`due_us` 使用 `esp_timer_get_time()` 时钟域。实际固件负责联网、配置唯一 ID、保存配对信息、提供非阻塞 DAC 队列，并在同一个宿主任务串行调用 `moonplay_esp_start` 和 `moonplay_esp_stop`。回调中不能调用停止函数。仅在受信网络中传输明文 WS，保持 `transport_ws` 日志级别不高于 INFO。

在模块根目录构建。已验证 ESP-IDF 6.0.2。参考 [sdkconfig.defaults](../espidf/example/sdkconfig.defaults) 开启 WS 传输、握手回调和 1 kHz 系统节拍。[示例](../espidf/example/main/main.c)从 NVS 的 `moonplay/token` 读取令牌，统计交付帧数。

```sh
moon build --target native --release --deny-warn speaker/espidf/engine
. "$IDF_PATH/export.sh"
idf.py -C speaker/espidf/example -B "$PWD/_build/esp32" -DIDF_TARGET=esp32 build
```

可选的定点 Opus 需要将 `MOONPLAY_OPUS_SOURCE` 指向 libopus 源码目录。缺少解码器时不声明 Opus 能力。

```sh
idf.py -C speaker/espidf/example -B "$PWD/_build/esp32-opus" -DIDF_TARGET=esp32 \
  -DMOONPLAY_OPUS_SOURCE="$MOONPLAY_OPUS_SOURCE" build
```

[模拟器回归](../../board_test.mbtx)使用单独的 [OpenETH 固件](../espidf/tests/qemu)和运行时随机令牌，构建与验证步骤见[验收记录](../../VERIFICATION.md#esp32)。
