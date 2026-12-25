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

在 macOS 进程里管理三个设备会话。Appium 只监听本机回环地址，负责 Android 和 iOS。鸿蒙适配器调用官方工具。SwiftUI 和 Agent 共用会话，预览数据直接交给桌面视图，Agent 只在验证时读取所选设备的截图。

| 平台 | 安装与页面入口 | 输入与控件 | 连续预览与取证 |
| --- | --- | --- | --- |
| Android | [ADB](https://developer.android.com/tools/adb) 选择序列号，安装 APK，通过 [am start](https://developer.android.com/training/app-links/create-deeplinks) 打开已注册的链接 | UiAutomator2 按资源 ID、无障碍标识或文本查找，执行点击和滑动 | [UiAutomator2](https://appium.github.io/appium-uiautomator2-driver/v8/reference/capabilities/) 设置 `appium:mjpegServerPort` 转发预览。原图由模拟器控制台写到 Mac，旧版可回退到设备截图。 |
| iOS | [simctl](https://developer.apple.com/documentation/xcode/interacting-with-devices-using-the-command-line) 指定 UDID 启动、安装模拟器应用和执行 `openurl`。首次打开自定义链接可能出现确认弹窗 | [WebDriverAgent](https://github.com/appium/WebDriverAgent) 通过 XCTest 操作界面，优先使用 accessibilityIdentifier | [WDA 的 MJPEG 流](https://appium.github.io/appium-xcuitest-driver/v13/guides/mjpeg/)用于预览。取证用 [simctl io screenshot](https://developer.apple.com/library/archive/documentation/IDEs/Conceptual/iOS_Simulator_Guide/InteractingwiththeiOSSimulator/InteractingwiththeiOSSimulator.html) |
| HarmonyOS | [HDC](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/hdc/) 选择连接标识并安装 HAP，调用 [aa start](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/aa-tool/) 启动 Ability，按应用配置传入 URI | [UITest](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/uitest-guidelines/) 的 `dumpLayout` 读控件树，`uiInput` 点击、滑动或输入 | [Emulator 26.0.1 起](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-emulator-video/)，在 macOS 上用 `-streamOutput` 从同用户共享内存读取 RGBA 帧。取证用 `uitest screenCap` |

**会话与端口**　每端绑定明确的设备 ID。例如，Appium 用 `4723`，Android 的 `systemPort` 和预览转发用 `8200`、`9101`，iOS 的 WDA 和预览用 `8100`、`9102`，鸿蒙单独指定 HDC 端口 `10001`。启动前检查占用，以实际分配为准。Android 和鸿蒙都可能用到 `5555`，端口冲突可能导致单端测试正常、三端一起开时连不上。参考 [ADB 端口说明](https://developer.android.com/tools/adb)和[华为模拟器参数](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-command-line/)。

**预览受限时**　如果鸿蒙实例需要登录才能在 IDE 里启动，或用户不想重启现有实例，先尝试方案二的单窗口采集。若采集也不可用，操作后刷新原图，明确标注“仅截图”和采集时间。任何一端掉线都停止转发该端输入，其他两端继续运行。三屏实时预览的验收不能用截图模式代替。

**帧率如何取舍。** Android 请求每秒 6 帧，iOS 请求每秒 10 帧，控制预览尺寸，来不及绘制时只保留最新帧。以 1080 × 2400 的 RGBA 图为例，单帧约 10.4 MB，处理 15 帧/秒意味着每秒约 156 MB 的原始数据。鸿蒙画面留在本地渲染，避免经 Agent 逐帧传输。所有差异分析重新截原图，以免把 JPEG 压缩和窗口缩放误判成页面问题。

**为什么鸿蒙直连 HDC。** [知乎的鸿蒙 Appium 驱动](https://github.com/zhihu/appium-harmonyos-driver)已经覆盖查找控件、手势和截图，依赖 Hypium，文档采用本地源码安装。首版需要的操作可直接由 UITest 完成。后续若需要复杂选择器或 WebView 上下文，再拿实际 HAP 比较两条路径。[Mobile MCP](https://github.com/mobile-next/mobile-mcp) 的设备工具可以参考，其公开支持范围主要是 Android 和 iOS。

## 方案二 · 原生窗口采集加平台控制

1. 将三台设备各自开在独立窗口。在 [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) 里按窗口建立 `SCContentFilter` 和 `SCStream`，只采集目标窗口。用系统视频缓冲区直接绘制三栏。首次使用由用户授权采集。
2. 首次连接时将窗口与设备 ID 配对。用同一时刻的设备截图校对屏幕区域，剔除标题栏、工具栏、边框及留白。窗口重建或旋转后重新校准，未确认前暂停该栏点击。
3. 把点击位置换算为设备内容区域的比例，再映射到该驱动报告的可交互坐标。iOS 的点与截图像素常常不同。Android 用 ADB 输入及 [UI Automator](https://developer.android.com/training/testing/other-components/ui-automator)，iOS 单独运行 WDA，鸿蒙继续用 UITest。输入不依赖 Mac 当前的鼠标位置或焦点。
4. 仍从每台设备取原始截图。录屏授权被拒时保留设备控制和按操作截图。窗口采集遇到停帧时标出过期时间，恢复前不让 Agent 根据旧图点击。

这条路线省去 Appium 服务和两套 MJPEG 接入，代价是自己管理 WDA 的构建、重连与控件等待。在设备窗口都能稳定采集之前，不承诺它的延迟优于方案一。

**按瓶颈优化。** 如果只有 Android 的预览或拖动延迟过高，可以单独试 [Android Emulator 的 gRPC 协议](https://android.googlesource.com/platform/external/qemu/+/refs/heads/emu-35-4-release/android/android-grpc/services/emulator-controller/proto/emulator_controller.proto)。该版本提供 `streamScreenshot` 和 `sendTouch`，源码标明接口处于实验阶段。按本机模拟器版本核对协议和[认证配置](https://android.googlesource.com/platform/external/qemu/+/0ad64c577d2304561b8dab72ab38d535a4c061a9/android/android-grpc/docs/)，只替换 Android 的传输部分。若以后扩展到真机，再评估 [scrcpy](https://github.com/Genymobile/scrcpy/blob/master/doc/develop.md) 的视频和控制通道，客户端和服务端必须匹配版本。

## 外部 Agent 如何操作三端

客户端以 `UIHub --mcp` 启动 [MCP stdio 服务](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)。进程负责握手、列出[工具](https://modelcontextprotocol.io/specification/2025-11-25/server/tools)和转发单次请求。用户在窗口中允许连接后，服务通过当前用户私有目录下的 Unix 套接字访问桌面端，复用已选设备和现有会话。关闭开关会停止接收请求。配置和参数见 [README](../README.md#用-mcp-连接外部-agent)。

客户端先调用 `list_devices`，再用返回的 `deviceID` 发出单设备请求。Hub 按设备 ID 找到对应栏位，执行前再次核对绑定，拒绝已切换的目标和同一设备上的并发操作。截图返回 PNG，手势返回设备状态。任务拆解、页面识别、跨端差异判断和报告都由外部客户端完成。

| 设备动作 | Hub 如何处理 |
| --- | --- |
| 点击、长按、滑动、拖拽 | 各端使用同一套相对坐标。W3C 指针动作把长按和移动放在同一次触摸中。ADB 使用毫秒，鸿蒙 UITest 根据移动距离换算速度，长按沿用系统手势。 |
| 输入文字、打开链接 | 输入到当前焦点，链接交给目标设备的系统分派。驱动成功返回后，客户端可以截取新图确认页面状态。 |
| 截图 | 单独请求原图，避免设备窗口大小、预览压缩和桌面遮挡影响结果。 |

桌面窗口和 MCP 使用同一个 `Hub.execute`。Android 模拟器通过控制台命令 `screenrecord screenshot` 把 PNG 原图写入 Mac 上的私有临时目录，Hub 读完即删除。取图期间 MJPEG 预览保持连接。旧版模拟器不支持该命令时，Hub 改用 `adb exec-out screencap -p`。

Android 预览或触控会话中断后，Hub 先关闭旧会话再尝试重连。查询窗口尺寸失败时，设备还没收到手势，可以按原图尺寸改用 ADB。已经提交的动作不会自动重放。

### 各模拟器的内存统计

Android 用 ADB 序列号里的控制台端口定位 QEMU，鸿蒙按 HDC 端口找到 Emulator，iOS 按 UDID 找到对应的 `launchd_sim`。采样线程遍历各自的子进程，汇总 macOS 报告的物理内存占用。每两秒更新一次，无法确认进程归属时显示横线。共享页可能重复计入，模拟器进程还包含图形渲染等开销，因此这些数值与虚拟机配置的 RAM 不同。

## 代理能自动到哪一步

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
| 本机环境 | M4 Pro，24 GB 内存，macOS 26.6.1。已安装 Xcode 27.1、DevEco Studio、Android Studio 和 Android SDK 36。 |
| Appium | 使用 Appium 3.9.0 和 XCUITest 12.22.8 创建了真实的 iOS 模拟器会话。WebDriverAgent 已完成构建，能接收 MJPEG 画面、点击控件和输入中文。UiAutomator2 8.7.3 已连接 Android 16 的 Pixel 9，验证了实时预览、点击、滑动和 1080 × 2424 原图。 |
| 安装与截图 | Android 已安装 ARM64 APK 并核对设备端的版本。鸿蒙已通过下载链接安装单个 HAP，并核对设备端的版本号。iPhone 18 Pro Max（iOS 27.0）已验证模拟器 ZIP 安装、点击、文字输入、滑动、深链和截图。主屏原图为 1320 × 2868。 |
| MCP 接入 | 本机 stdio 客户端已完成握手，列出 8 个工具，读取三台设备状态并分别收到 PNG 原图。无效设备 ID 会被拒绝。演示模式覆盖全部动作。 |
| 原生接口 | Swift 对 ScreenCaptureKit 单窗口采集代码的类型检查通过，未实际录屏。Vision 从合成二维码读回完整的测试 URI，未调用三端 App。 |
| 鸿蒙模拟器 | DevEco Studio 26.0.1、Emulator 26.0.1.200、HDC 3.2.0f，使用 HarmonyOS 7.0.0.130 手机镜像。Mate 80 配置为 3 GB 内存。通过 UI-Hub 验证了实时画面、滑动、点击、中文输入、打开网页和 PNG 截图。 |
| 鸿蒙帧格式 | 实测共享内存头为 44 字节，读取前后核对帧号和就绪状态。模拟器窗口提供的预览为 572 × 1266，HDC 截图和 UITest 触控区域为 1280 × 2832。首次取帧和转屏时用原图尺寸校准坐标，窗口缩放不改变触控区域。 |

### 建议按这个顺序验收

| 阶段 | 验收条件 |
| --- | --- |
| 三端接入 | 用三份真实测试包完成安装、启动、点击、滑动、截图和读取控件树。开两台同平台实例时仍能选中指定设备。 |
| 实时同屏 | 三端同时滚动并运行 10 分钟，记录实际帧率、输入到画面更新的 P95 延迟、内存压力和交换空间。首轮目标为每路滚动时至少 8 帧/秒、点击反馈 P95 不高于 500 毫秒。这是试验目标，尚无实测值。 |
| 兼容性回归 | 重复进入长标题详情页 10 次。故意让一端出现按钮遮挡，一端遇到登录弹窗，检查报告能否区分两种情况并保留三端证据。 |
| 特殊能力 | 逐端验证代理生效和恢复、扫码模式、设备掉线重连。若业务验收必须覆盖三端真实相机，给 iOS 增加真机测试。 |

选型时先看方案一能否稳定走完同一页面。若首次实测发现预览延迟影响人工操作，保持 Agent 和比较逻辑不变，只对有问题的平台换用窗口采集，再用相同场景复测。
