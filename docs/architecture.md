# UI-Hub 三端调试方案

调研日期为 2026 年 12 月 25 日。本文讨论在一台 Mac 上运行 Android Emulator、Xcode 的 iOS Simulator 和 DevEco Studio 的 HarmonyOS 本地手机模拟器。工具安装、环境变量、设备标识和截图自检见 [README](../README.md)。

**首版已采用方案一。** 当前应用支持并排预览、独立输入、联动打开链接、手动截图比对和内存监控。本文还保留未来的自动化设计，已实现的接口以 [README](../README.md) 为准。

页面兼容性检查最需要的是三端能重复进入同一业务状态，并留下可复查的证据。Appium 已经能在 Android 和 iOS 上定位控件、执行手势、输出预览，鸿蒙有官方的画面和输入接口。先把这条路径跑通，可以把开发时间用在页面定位、状态校验和差异分析上。

如果团队每天都开着三个模拟器，主要靠人连续拖动、滚动和查看动效，优先验证方案二。它用 macOS 统一采集窗口，人和 Agent 仍通过设备接口操作。需要先测窗口缩放、遮挡、最小化和切换桌面对预览的影响。

## 两种方案如何取舍

| 比较项 | 方案一 · 从设备和测试驱动取画面 | 方案二 · 从 macOS 采集三个独立窗口 |
| --- | --- | --- |
| 桌面界面 | SwiftUI 三列视图，Android 和 iOS 读 MJPEG，鸿蒙读共享内存 | SwiftUI 三列视图，ScreenCaptureKit 各采一条窗口流 |
| 操作方式 | Appium 的 UiAutomator2 和 XCUITest 驱动，鸿蒙走 HDC 与 UITest | ADB 与 UI Automator、独立 WebDriverAgent、HDC 与 UITest |
| 已经开着的模拟器 | 按设备 ID 连接，鸿蒙若未开启实时输出需换预览方式 | 有可独立采集的窗口即可，先确认窗口和设备的对应关系 |
| 无桌面窗口运行 | 主路径不依赖采集窗口。能否在具体镜像上隐藏原窗口要实测 | 需要有可采集的窗口和相应权限 |
| 主要开发工作 | 管理自动化会话、读两种图像格式、处理掉线 | 管理窗口绑定、裁剪与坐标换算，自行维护控件定位和 WDA 生命周期 |
| 容易出问题的地方 | JPEG 编解码占用、驱动版本不配套、鸿蒙版本限制 | 外框随版本变化、窗口最小化后可能停帧、误选窗口 |
| 适合的首个里程碑 | Agent 一次打开三个详情页，定位并复测一个兼容性缺陷 | 开发者在一个窗口里连续调试三台已经运行的模拟器 |

两种方案都让模拟器独立运行，UI-Hub 在自己的窗口内绘制各自的画面。选中某一栏时只操作对应设备，打开联动时才把同一条业务动作分发给三端。每栏显示设备 ID、系统版本、构建号、页面状态和最后更新时间。冻结对照后可查看原图、控件边界与该步日志。

## 方案一 · 设备画面加自动化驱动

在 macOS 进程里管理三个设备会话。Appium 只监听本机回环地址，负责 Android 和 iOS。鸿蒙适配器调用官方工具。SwiftUI 和 Agent 共用会话，预览数据直接交给桌面视图，Agent 只在需要时拿截图和控件树。

| 平台 | 安装与页面入口 | 输入与控件 | 连续预览与取证 |
| --- | --- | --- | --- |
| Android | [ADB](https://developer.android.com/tools/adb) 选择序列号，安装 APK，通过 [am start](https://developer.android.com/training/app-links/create-deeplinks) 打开已注册的链接 | UiAutomator2 按资源 ID、无障碍标识或文本查找，执行点击和滑动 | [UiAutomator2](https://appium.github.io/appium-uiautomator2-driver/v8/reference/capabilities/) 设置 `appium:mjpegServerPort` 转发预览。取证用 `adb exec-out screencap -p` |
| iOS | [simctl](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line) 指定 UDID 启动、安装模拟器应用和执行 `openurl`。首次打开自定义链接可能出现确认弹窗 | [WebDriverAgent](https://github.com/appium/WebDriverAgent) 通过 XCTest 操作界面，优先使用 accessibilityIdentifier | [WDA 的 MJPEG 流](https://appium.github.io/appium-xcuitest-driver/v13/guides/mjpeg/)用于预览。取证用 [simctl io screenshot](https://developer.apple.com/library/archive/documentation/IDEs/Conceptual/iOS_Simulator_Guide/InteractingwiththeiOSSimulator/InteractingwiththeiOSSimulator.html) |
| HarmonyOS | [HDC](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/hdc/) 选择连接标识并安装 HAP，调用 [aa start](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/aa-tool/) 启动 Ability，按应用配置传入 URI | [UITest](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/uitest-guidelines/) 的 `dumpLayout` 读控件树，`uiInput` 点击、滑动或输入 | [Emulator 26.0.1 起](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-emulator-video/)，在 macOS 上用 `-streamOutput` 从同用户共享内存读取 RGBA 帧。取证用 `uitest screenCap` |

**会话与端口**　每端绑定明确的设备 ID。例如，Appium 用 `4723`，Android 的 `systemPort` 和预览转发用 `8200`、`9101`，iOS 的 WDA 和预览用 `8100`、`9102`，鸿蒙单独指定 HDC 端口 `10001`。启动前检查占用，以实际分配为准。Android 和鸿蒙都可能用到 `5555`，端口冲突可能导致单端测试正常、三端一起开时连不上。参考 [ADB 端口说明](https://developer.android.com/tools/adb)和[华为模拟器参数](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-command-line/)。

**预览受限时**　如果鸿蒙实例需要登录才能在 IDE 里启动，或用户不想重启现有实例，先尝试方案二的单窗口采集。若采集也不可用，操作后刷新原图，明确标注“仅截图”和采集时间。任何一端掉线都停止转发该端输入，其他两端继续运行。三屏实时预览的验收不能用截图模式代替。

**帧率如何取舍。** 先试每路 10 帧/秒，控制预览尺寸，来不及绘制时只保留最新帧。以 1080 × 2400 的 RGBA 图为例，单帧约 10.4 MB，处理 15 帧/秒意味着每秒约 156 MB 的原始数据。鸿蒙画面留在本地渲染，避免经 Agent 逐帧传输。所有差异分析重新截原图，以免把 JPEG 压缩和窗口缩放误判成页面问题。

**为什么鸿蒙直连 HDC。** [知乎的鸿蒙 Appium 驱动](https://github.com/zhihu/appium-harmonyos-driver)已经覆盖查找控件、手势和截图，依赖 Hypium，文档采用本地源码安装。首版需要的操作可直接由 UITest 完成。后续若需要复杂选择器或 WebView 上下文，再拿实际 HAP 比较两条路径。[Mobile MCP](https://github.com/mobile-next/mobile-mcp) 的设备工具可以参考，其公开支持范围主要是 Android 和 iOS。

## 方案二 · 原生窗口采集加平台控制

1. 将三台设备各自开在独立窗口。在 [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) 里按窗口建立 `SCContentFilter` 和 `SCStream`，只采集目标窗口。用系统视频缓冲区直接绘制三栏。首次使用由用户授权采集。
2. 首次连接时将窗口与设备 ID 配对。用同一时刻的设备截图校对屏幕区域，剔除标题栏、工具栏、边框及留白。窗口重建或旋转后重新校准，未确认前暂停该栏点击。
3. 把点击位置换算为设备内容区域的比例，再映射到该驱动报告的可交互坐标。iOS 的点与截图像素常常不同。Android 用 ADB 输入及 [UI Automator](https://developer.android.com/training/testing/other-components/ui-automator)，iOS 单独运行 WDA，鸿蒙继续用 UITest。输入不依赖 Mac 当前的鼠标位置或焦点。
4. 仍从每台设备取原始截图。录屏授权被拒时保留设备控制和按操作截图。窗口采集遇到停帧时标出过期时间，恢复前不让 Agent 根据旧图点击。

这条路线省去 Appium 服务和两套 MJPEG 接入，代价是自己管理 WDA 的构建、重连与控件等待。在设备窗口都能稳定采集之前，不承诺它的延迟优于方案一。

**按瓶颈优化。** 如果只有 Android 的预览或拖动延迟过高，可以单独试 [Android Emulator 的 gRPC 协议](https://android.googlesource.com/platform/external/qemu/+/refs/heads/emu-35-4-release/android/android-grpc/services/emulator-controller/proto/emulator_controller.proto)。该版本提供 `streamScreenshot` 和 `sendTouch`，源码标明接口处于实验阶段。按本机模拟器版本核对协议和[认证配置](https://android.googlesource.com/platform/external/qemu/+/0ad64c577d2304561b8dab72ab38d535a4c061a9/android/android-grpc/docs/)，只替换 Android 的传输部分。若以后扩展到真机，再评估 [scrcpy](https://github.com/Genymobile/scrcpy/blob/master/doc/develop.md) 的视频和控制通道，客户端和服务端必须匹配版本。

## Agent 如何操作三端

用 [MCP 工具](https://modelcontextprotocol.io/specification/2025-11-25/server/tools) 接收结构化请求。建议提供一个随桌面应用分发的本地 stdio 入口，通过当前用户的本地套接字连接已运行的 UI-Hub。每台设备只维护一条操作队列。人接管某一栏时，暂停这台设备的自动操作，防止 Agent 同时点击。

| 拟提供的工具 | 关键约束 |
| --- | --- |
| `list_devices`、`get_capabilities` | 返回设备 ID、系统版本、预览来源、输入能力、可用代理范围和扫码模式。 |
| `install_app`、`open_page` | 选择项目登记的安装包和页面。分别校验平台、应用标识和页面标志，报告落到浏览器、登录页或弹窗的情况。 |
| `inspect_ui`、`tap`、`swipe`、`input_text` | 优先按控件标识操作。只能用坐标时绑定设备、方向和当前截图，避免把旧坐标发给另一端。 |
| `set_proxy`、`restore_proxy` | 明确代理作用范围，保存旧值，验证测试请求，退出时恢复。无法隔离或读取旧值时先报告限制。 |
| `scan_qr` | 指定图片和验证模式，返回实际覆盖的环节。不会把码值当命令执行。 |
| `compare_page` | 并发执行同一场景，逐端返回状态、截图、控件树和差异位置。一端失败时保留另外两端证据。 |

MCP 负责传递意图，真正的操作交给具体驱动。只暴露约定动作，不提供通用 shell。截图和日志默认留在本地，测试口令和带令牌的路由不写进对比报告。

### 代理能自动到哪一步

| 平台 | 建议的默认做法 | 必须验证的边界 |
| --- | --- | --- |
| Android | 通过 UI Automator 配置模拟器内的 Android System Proxy，或让调试包读取专用代理配置 | [Android 官方](https://developer.android.com/studio/run/emulator-networking-proxy)区分系统代理和 Emulator Proxy。启动参数 `-http-proxy` 主要处理网络出口限制，不能据此判定能查看应用 HTTPS 内容。部分网络库会忽略系统代理。 |
| iOS | 可改调试包时，用 [URLSessionConfiguration.proxyConfigurations](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/proxyconfigurations) 给相应网络会话设置代理 | 只覆盖使用该配置的会话。没有调试入口时可复用[已配置的代理工具](https://proxyman.com/docs/debug-devices/ios-simulator)。未确认有通用的按 UDID 隔离代理命令，不默认改 Mac 网络设置。 |
| HarmonyOS | 先在[模拟器网络面板](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-more-features/)验证代理。再按工具版本试 `Emulator -config -http_proxy` | [命令行文档](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-command-line/)也提供下载镜像时使用的代理参数。要验证运行中实例是否生效、是否影响其他实例，以及怎样还原。验证前标为需手动配置，或使用调试包入口。 |

验收时为每端生成不同的请求标识，在代理记录里匹配对应的测试请求，再恢复旧值重测。HTTPS 解密还依赖测试证书和应用的信任策略。只在授权的调试环境配置，参见 [Android 调试证书配置](https://developer.android.com/privacy-and-security/security-config)。使用固定测试数据可以独立验证布局，避免把代理故障误报成页面缺陷。

### 三种扫码测试分别能证明什么

| 模式 | 操作 | 能证明的范围 |
| --- | --- | --- |
| 码值跳转 | Mac 用 [Vision](https://developer.apple.com/documentation/vision/detectbarcodesrequest/) 解码。对登记过的路由，分发到三端入口。业务专用码需交给 App 的调试入口解析 | 目标页是否正确打开、渲染和响应操作。未覆盖 App 识码和相机。 |
| 相册识码 | 把同一张图片导入设备，进入 App 的扫一扫 → 相册。Android 需确认图片已被媒体库索引，iOS 可用 [simctl addmedia](https://developer.apple.com/documentation/xcode-release-notes/xcode-14-release-notes)，鸿蒙按版本用[媒体库工具](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/mediatool/) | App 是否识别图片并进入目标页。没有相册入口时，需要测试包支持传图，否则报告不支持。 |
| 相机扫码 | Android 可试[虚拟场景二维码](https://developer.android.com/studio/run/emulator-use-camera)或[相机图片源](https://developer.android.com/studio/run/emulator-commandline)。[鸿蒙](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-more-features/)在 API 20 及以上支持 Scan Kit，26.0.0 起有虚拟相机预置图功能 | 鸿蒙的预置图能否触发目标 App 的扫码回调仍需测试。[Apple 的相机样例](https://developer.apple.com/documentation/avfoundation/avcam-building-a-camera-app)说明 Simulator 无法访问设备相机，iOS 的真实取景、对焦及识别需真机验收。 |

一次性登录码可能被第一台设备消耗。测试时给每端分配等价的独立凭证，或者使用可重复读取的测试码。

## 怎样判断页面兼容

以“商品 42 的详情页，长标题、大字号、底部购买按钮”为例。以下是首版建议的验收场景，仓库尚无对应的业务 App。

1. **对齐输入。** 记录每端构建号、屏幕逻辑尺寸、语言、字号、主题和数据版本。三端使用同一份商品数据。测试登录态、权限弹窗和灰度开关单独登记。
2. **到达同一状态。** 三端各自按路由或操作序列进入详情页。分别等商品标识出现、加载占位消失、关键控件边界稳定。若一端停在登录页，标为“未到达”，其余两端继续采集。
3. **按意图联动。** 比如“滚动到购买按钮”，每端自行找到目标控件并停下。页面没有稳定标识时建立一份按平台映射的选择器表。自绘组件或 WebView 缺少可访问节点时，用截图标注为待复核。
4. **分开判断。** 跨端检查标题是否完整、价格是否一致、购买按钮是否可见且可点，结合截图和控件边界查遮挡、截断和安全区。像素差分只比较同平台、同机型、同显示设置下的历史基线，遮掉时间和动态广告。保留未裁剪原图。
5. **输出证据。** 每次运行按平台保存原始 PNG、控件树、操作日志、时间戳和环境信息。每个异常附复现步骤和标注区域。区分“页面异常”“场景未就绪”“设备不支持”和“待人工复核”。

若能修改业务 App，最值得添加的是仅供调试包使用的页面入口、固定数据、稳定控件标识，以及按需传入二维码图片或代理的配置。只有安装包时，沿现有 UI 操作，明确记录未覆盖的测试环节。

## 选型阶段的验证记录与后续验收

| 检查 | 调研结果 |
| --- | --- |
| 本机环境 | M4 Pro，24 GB 内存，macOS 26.6.1。初次调研时仅有 Command Line Tools。后续已安装 Xcode 27.1 并验证 `simctl` 可执行，尚未完成真实模拟器联调。 |
| Appium | 临时目录内使用 Node.js 26.13.1 和 npm 11.20.0，Appium 3.9.0 加载 UiAutomator2 8.7.3、XCUITest 12.22.8，回环地址的 `GET /status` 返回 HTTP 200 和 `ready=true`。两端 `doctor` 因缺少完整 Xcode、Android SDK 和 JDK 等前置条件未通过。独立安装的 WDA 16.17.7 包含测试工程和 `WebDriverAgentRunner`，尚未构建。 |
| README 命令 | 12 组 zsh 示例通过语法检查。用本机模拟响应验证了 Appium 会话请求、控件树读取和释放顺序，尚未创建真实设备会话。 |
| 原生接口 | Swift 对 ScreenCaptureKit 单窗口采集代码的类型检查通过，未实际录屏。Vision 从合成二维码读回完整的测试 URI，未调用三端 App。 |
| 鸿蒙帧格式 | 按华为示例构造 1080 × 2400 的合成帧，两个本机进程成功传递并核验像素。示例的紧凑帧头为 44 字节，相同字段按本机 C 默认对齐占 48 字节。读取时检查帧号、就绪状态及像素长度。映射区可能按页取整，不能把末尾填充当成像素。实际模拟器仍需核对偏移和连续更新。 |

### 建议按这个顺序验收

| 阶段 | 验收条件 |
| --- | --- |
| 三端接入 | 用三份真实测试包完成安装、启动、点击、滑动、截图和读取控件树。开两台同平台实例时仍能选中指定设备。 |
| 实时同屏 | 三端同时滚动并运行 10 分钟，记录实际帧率、输入到画面更新的 P95 延迟、内存压力和交换空间。首轮目标为每路滚动时至少 8 帧/秒、点击反馈 P95 不高于 500 毫秒。这是试验目标，尚无实测值。 |
| 兼容性回归 | 重复进入长标题详情页 10 次。故意让一端出现按钮遮挡，一端遇到登录弹窗，检查报告能否区分两种情况并保留三端证据。 |
| 特殊能力 | 逐端验证代理生效和恢复、扫码模式、设备掉线重连。若业务验收必须覆盖三端真实相机，给 iOS 增加真机测试。 |

选型时先看方案一能否稳定走完同一页面。若首次实测发现预览延迟影响人工操作，保持 Agent 和比较逻辑不变，只对有问题的平台换用窗口采集，再用相同场景复测。
