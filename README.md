# UI-Hub

UI-Hub 是一个 macOS 桌面调试工具。它在同一个窗口里显示 Android、iOS 和 HarmonyOS 模拟器，支持单独操作、联动打开页面、并排或叠加对比截图。当前实现采用[方案一](docs/architecture.md)，界面由 SwiftUI 绘制。

## 第一次运行

桌面端支持 macOS 14 及以上版本。源码构建需要 Swift 6 和 macOS SDK，可以使用完整 Xcode，或包含对应编译器和 SDK 的命令行工具。编译本身无需安装 Appium、Android Studio 或 DevEco Studio。

在仓库根目录运行以下命令。脚本生成的应用仅在本机签名，没有经过分发公证。

```zsh
swift --version
./scripts/build-app.sh
open .build/UI-Hub.app
```

开发时可直接运行 `swift run UIHub`。用 `swift test` 运行自动化测试。用 `UIHUB_CYCLES=32 swift test --filter repeatedCaptures` 单独观察演示模式的连续截图内存占用。

**没有运行中的设备也能试用。** 首次扫描没有找到任何可选设备时，应用自动进入本地演示。如果列表里只有已关机的 iPhone，可以在「连接设备」里选择「进入演示」。点中间一台手机的「开始导航」，再点「截取三端」，在「叠加」模式切换图层，检查按钮差异。回到「实时调试」，从「示例页面」选择一条路线，点击「联动打开」即可切换三栏。演示数据在本地生成，输入其他网址也不会访问网络。

## 接入真实模拟器

1. 可以只接一端。按第 1 至 3 节准备对应的模拟器。Android 和鸿蒙要先启动，iOS 只需在 Xcode 中创建好实例。第 4 节介绍如何装包和检查截图。
2. 使用 iOS 或 Android 时，按第 5 节的**方案一**安装 Appium 和驱动。UI-Hub 会优先复用本机服务。如果端口没有监听，应用会从 `~/.ui-hub/automation` 启动 Appium，退出时只关闭自己启动的服务。正常使用时无需手动创建测试会话。
3. 只有一台运行中的设备时，对应栏会自动连接。多台设备同时运行时，点击「连接设备」选好实例，再点「应用连接」。iOS 列表还会显示可用的关机设备，选中后应用才会启动它。断开连接和退出应用都会保留模拟器的开机状态。
4. Android 和 iOS 默认通过本机 `4723` 上的 Appium 创建会话，预览端口分别为 `9101` 和 `9102`。鸿蒙优先读取 `-streamOutput` 的共享内存。实时通道不可用时栏底显示「截图刷新」，每轮截图结束后等待 1 秒。Android 可继续通过 ADB 操作，iOS 触控和文字输入需要 Appium，鸿蒙输入依赖 HDC。恢复服务后在对应栏的「…」中选择「重新连接」。
5. Finder 不一定读取终端的 PATH。默认检查 `~/Library/Android/sdk` 和 `/Applications/DevEco-Studio.app/Contents`。自定义路径可设置 `UIHUB_ADB` 和 `UIHUB_HDC` 为对应可执行文件的绝对路径，再从同一终端运行 `.build/UI-Hub.app/Contents/MacOS/UIHub`。

## 操作速查

| 操作 | 使用方法 |
| --- | --- |
| 调试单端 | 在画面中点击或滑动。按住约 0.65 秒再松开为长按，按住后移动为拖拽。先点选输入框，再用该栏底部的键盘按钮发送文字。ADB 输入仅支持基础 ASCII 字符。 |
| 安装 App | 在目标设备栏底部点「安装 App」，核对设备名和 ID，再选择本地文件或粘贴下载链接。每次只安装到这一台设备。 |
| 打开页面 | 地址栏接受 HTTPS 链接和 App 已注册的深链。每栏的链接按钮只操作该端，点击「联动打开」或按 ⌘↩ 同时分发。系统接受请求后还需确认实际跳转结果。 |
| 截取原图 | 每栏相机按钮把该设备原图复制到剪贴板。点击「截取三端」或按 ⇧⌘S 并发截图，失败的栏位单独标注。 |
| 截图对比 | 并排查看，或选两端等宽顶对齐，调整上层透明度、交换图层。缩放后拖动图片可同步平移，双击复位平移。点「导出原图」在选定目录下创建一组 PNG。 |
| 查看内存 | 每栏右上角显示该模拟器在 Mac 上的物理内存占用估算。点窗口右下角可同时查看三台设备、Hub 最近一分钟的趋势、缓存和系统压力。读不到对应进程时显示横线。 |

实时预览最长边限制为 1280 像素，MJPEG 队列只保留最新一帧。窗口最小化或查看对比图时，真实设备暂停取帧并释放实时位图。应用只保留最近一组原始截图，重新截图或切换设备前请导出需要保留的内容。

## 安装 App

先连接真实模拟器。安装完成后，UI-Hub 不会自动启动应用。Android 和鸿蒙允许覆盖更新，签名冲突时会显示安装器返回的错误，不会自动卸载旧版。

| 目标设备 | 本地文件 | 下载链接 |
| --- | --- | --- |
| Android | 单个 `.apk` | `.apk` 直链 |
| iOS | 为 iOS Simulator 编译的 `.app` 或压缩包 | `.zip` 直链，根目录包含一个模拟器主应用 `.app`，会跳过 App Clip |
| HarmonyOS | 单个 `.hap` | `.hap` 直链 |

**从 Taro 列表选择版本**　在「安装 App」里选「Taro 列表」，粘贴测试包列表的 HTTPS 地址，点击「读取列表」。UI-Hub 读取页面内的 `install-list-history` 数据，按当前平台筛选产物，按构建时间从新到旧排列。iOS 自动排除 IPA。先核对构建版本和下载地址，再点「下载并安装」。鸿蒙列表中的企业发布包仍受 HDC 签名限制。

请使用无需网页登录就能下载的 HTTPS 链接，可以带查询参数。内网 HTTP 链接没有加密，使用前请核对来源。下载时可以取消，交给设备安装后请等待安装结果。UI-Hub 不会把链接写入偏好设置，安装结束后会清理临时文件。

**准备鸿蒙包**　请向构建方索取 Debug 签名的 HAP。文件名带有 `debug` 或 `module.json` 中 `debug` 为 `true` 都不足以确认签名，需核对签名 Profile 的 `type` 是否为 `debug`。HDC 无法安装 Release 签名的企业应用，报错 `9568266` 时请参阅[华为安装错误说明](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/bm-tool/)。

**准备 iOS 包**　[Ad Hoc 和 TestFlight](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases/) 都用于真机。请在 Xcode 中[选择模拟器作为运行目标](https://developer.apple.com/documentation/xcode/running-your-app-on-simulated-or-physical-devices)，构建后从 `Debug-iphonesimulator` 或 `Release-iphonesimulator` 取出 `.app`。真机 IPA 的目标平台是 `iPhoneOS`，即使处理器同为 arm64，改后缀或解压也无法在模拟器上运行。可用下面的命令核对平台并生成下载用的 ZIP。

```zsh
APP="/实际路径/Demo.app"
plutil -extract CFBundleSupportedPlatforms.0 raw "$APP/Info.plist"  # 应显示 iPhoneSimulator
ditto -c -k --keepParent "$APP" Demo.zip
```

## 用 MCP 连接外部 Agent

UI-Hub 提供本机 [MCP stdio 服务](https://modelcontextprotocol.io/specification/2025-11-25/basic/transports)。用自己的客户端安排操作、读取截图和判断页面表现。Hub 每次执行一个动作，不启动模型、保存对话或自动决定下一步。

1. 按上文构建并打开 UI-Hub，选好要调试的模拟器。第一次试用也可以在「连接设备」里选择「进入演示」。
2. 点顶栏的 **MCP**，打开「允许连接」，再点「复制 MCP 配置」。复制的配置包含当前程序的绝对路径，可直接合并到支持 `mcpServers` 的客户端配置中。保留客户端已有的其他服务。
3. 如果客户端按字段配置，传输方式选 `stdio`，命令填下方 `command` 对应的绝对路径，参数单独填 `--mcp`。在仓库根目录执行 `echo "$PWD/.build/UI-Hub.app/Contents/MacOS/UIHub"` 可查看路径。
4. 在客户端重载服务，调用 `list_devices`。核对返回的设备名、`deviceID`、`canInput` 和 `simulated`。演示设备的 `simulated` 为 `true`。检查业务页面前，请确认选中的是实际运行的设备。

```json
{
  "mcpServers": {
    "ui-hub": {
      "command": "/仓库绝对路径/.build/UI-Hub.app/Contents/MacOS/UIHub",
      "args": ["--mcp"]
    }
  }
}
```

使用 TOML 的客户端也可以按下面的格式配置。

```toml
[mcp_servers.ui-hub]
command = "/仓库绝对路径/.build/UI-Hub.app/Contents/MacOS/UIHub"
args = ["--mcp"]
```

**连接范围**　开关默认关闭，每次打开 UI-Hub 需要重新启用。开启期间，当前 Mac 账户下的本地进程可以通过 `~/.ui-hub/mcp/hub.sock` 访问窗口中已选的设备。关闭开关即可停止接收新请求。仅在信任的环境中开启，外部客户端可能把网页、截图或输入的内容发送给模型服务。

### 可调用的操作

除 `list_devices` 外，每次调用都需要一个 `deviceID`，无需传平台。坐标相对整张设备截图，左上角为 `(0, 0)`，右下角为 `(1, 1)`。如果按钮中心在截图像素 `(px, py)`，传入 `x = px / 图片宽度` 和 `y = py / 图片高度`。

| 工具 | 除设备 ID 外的参数 | 执行内容 |
| --- | --- | --- |
| `list_devices` | 无 | 列出已选设备和当前状态 |
| `screenshot` | 无 | 返回设备状态和一张 PNG 原图，图片使用 MCP 的 `image` 类型 |
| `tap` | `x`、`y` | 点击一次 |
| `long_press` | `x`、`y` | 原地按住再松开 |
| `swipe` | `direction` | 手指从屏幕中间区域向 `up`、`down`、`left` 或 `right` 滑动半屏 |
| `drag` | `from`、`to`，各含 `x` 和 `y` | 按住起点，移动到终点后松开 |
| `input_text` | `text` | 向已获得焦点的输入框发送文字 |
| `open_url` | `url` | 打开网页或已注册的应用深链 |

例如，调用 `drag` 时可使用下面的参数。这里选的是演示设备，实际调试时替换为 `list_devices` 返回的 ID。

```json
{"deviceID":"demo-android","from":{"x":0.5,"y":0.75},"to":{"x":0.5,"y":0.35}}
```

跨端验证时，对每个设备分别执行同一组操作。布局不同的页面要根据各自的截图定位。操作成功只表示驱动接受了请求，页面是否符合预期由客户端结合后续截图判断。同一设备忙碌、ID 已变化或坐标越界时，工具返回错误。若提示操作结果未知，先重新截图再决定是否重试。

安装包仍在设备栏里选择。代理和扫码的准备方式见第 6 节。

## 开始前

| 准备项 | 要求与建议 |
| --- | --- |
| 电脑 | 按 Apple 芯片 Mac、macOS 和 zsh 编写。三端都在本机运行需要完整 Xcode。先查 [Xcode 兼容表](https://developer.apple.com/support/xcode/)，例如 [Xcode 27](https://developer.apple.com/documentation/Xcode-Release-Notes/xcode-27-release-notes) 要求 Apple 芯片和 macOS 26.6 或更高版本。 |
| 资源 | Google 列出的 Android Studio 加模拟器最低内存为 16 GB，建议 32 GB。三端同时运行没有统一的最低配置。建议从一端一台手机、每端一个系统镜像开始，下载前给 SDK、镜像和构建缓存预留空间。首轮可按 100 GB 可用空间规划，实际用量取决于版本。参见 [Android 环境要求](https://developer.android.com/studio/install)和[鸿蒙环境要求](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-requirements/)。 |
| 网络和账号 | 需要访问 Apple、Google、华为的下载服务。通过 App Store 下载 Xcode 需要 Apple 账户。首次打开各 IDE 时按提示安装组件、阅读并接受许可。华为对镜像在线下载有地区限制，部分版本还要求登录开发者账号，见下文。 |
| 三份安装包 | 准备同一业务版本的 APK、为 `iphonesimulator` 编译的 `.app` 目录、与鸿蒙镜像兼容的 HAP。含原生库时核对架构。普通 iPhone 真机 IPA 不能直接安装到 iOS Simulator，参见 [Apple TN3117](https://developer.apple.com/documentation/technotes/tn3117-resolving-build-errors-for-apple-silicon)。 |
| 测试数据 | 记录三端应用标识、页面入口、测试账号与数据版本。没有深链时先列出从首页进入目标页的操作。扫码测试还需一张测试码图片。若要设置代理，准备可从目标模拟器访问的代理地址和测试请求。 |

先在终端检查系统和磁盘。下文的 `export` 只影响当前终端。如果需要长期使用，把确认过的路径写入 `~/.zprofile`，再打开新的登录终端。模拟器实例名、设备 ID 和安装包路径请按实际值替换。

```zsh
sw_vers -productVersion
uname -m
sysctl -n hw.memsize
df -h "$HOME"
```

## 1. 准备 iOS Simulator

1. 从 [Mac App Store](https://apps.apple.com/app/xcode/id497799835) 或 [Apple Developer](https://developer.apple.com/download/all/) 安装完整 Xcode。首次打开时完成系统组件安装。只运行 `xcode-select --install` 得不到 `simctl`。
2. 在 Xcode 的 Settings → Components 中安装目标 iOS Simulator Runtime。也可以先设置下面的 `DEVELOPER_DIR`，再运行 `xcodebuild -downloadPlatform iOS` 下载默认版本，两种方式选一种。详见 [Apple 组件安装指南](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)。
3. 在 Xcode 27 的 [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub/) 或旧版 Window → Devices and Simulators → Simulators 中创建一台 iPhone。已有实例可以直接使用。

```zsh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
xcodebuild -version
xcrun --find simctl
xcrun simctl list runtimes
xcrun simctl list devices available
```

如果 `list runtimes` 只显示标题，说明还没装好运行时。已有 Apple 官方的模拟器磁盘镜像时，可以用 `xcrun simctl runtime add "/实际路径/iOS.dmg"` 导入，等系统校验和挂载结束后再查一次。

创建前，先在 `xcrun simctl list runtimes -j` 的 `supportedDeviceTypes` 中确认目标机型。仅在 `list devicetypes` 中看到型号还不够。例如本机的 iOS 27.1（24A94425）镜像仅列出 iPhone Duo。要创建 iPhone 18 Pro Max，可先用 `xcodebuild -downloadPlatform iOS -buildVersion 27.0` 安装 iOS 27.0，再执行下面的命令。

```zsh
xcrun simctl create "UI-Hub iPhone 18 Pro Max" \
  com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro-Max \
  com.apple.CoreSimulator.SimRuntime.iOS-27-0
```

在 UI-Hub 中选中设备，点「应用连接」。初次连接需要构建 WebDriverAgent。先看到截图、随后状态变成「MJPEG」属于正常现象。可用地址栏打开网页，也可以安装第 4 节的模拟器包后再输入业务深链。

**单独检查 iOS 接入**　先完成第 5 节的安装，退出正在连接该设备的 UI-Hub，确保 8100 和 9102 端口空闲。在仓库根目录运行以下命令，把 UDID 换成设备名旁的完整标识。测试会启动所选设备、读取触控区域、接收实时帧并检查原图，结束时释放会话。日常运行 `swift test` 不设置该变量即可跳过这项测试。

```zsh
export IOS_UDID="替换成目标 iPhone 的 UDID"
UIHUB_IOS_UDID="$IOS_UDID" swift test --filter liveIOSSimulator
# 用完后，如需释放模拟器占用的内存，可单独将这台设备关机。
xcrun simctl shutdown "$IOS_UDID"
```

## 2. 准备 Android Emulator

有可用的 Android 虚拟设备（AVD）时，直接启动它，跳到下方的「检查连接」。日常调试无需打开 Android Studio。

**首次安装**　从 [Google 下载页](https://developer.android.com/studio) 选择一种方式。

- 使用 Android Studio 时，下载 Mac Apple 芯片版，拖入「应用程序」。在 Tools → SDK Manager 记下 SDK 路径，安装 Android 16（API 36）、Platform-Tools、Emulator、Build-Tools 36.0.0 和 Command-line Tools (latest)。在 [Device Manager](https://developer.android.com/studio/run/managing-avds) 新建 Pixel 9，选 Google APIs 的 ARM64 镜像，命名为 `UIHubPixel9`。
- 只装命令行工具时，先准备 JDK，安装方式见第 5 节。下载 macOS 的 Command line tools only，把解压后的 `bin`、`lib`、`NOTICE.txt` 和 `source.properties` 放在 `~/Library/Android/sdk/cmdline-tools/latest/` 下。确认 `latest/bin/avdmanager` 可以执行。

按实际安装路径设置[环境变量](https://developer.android.com/tools/variables)。下例使用 Android Studio 自带的 JDK。已有 JDK 时，第一行改为它的主目录。Android 和鸿蒙的模拟器命令只差大小写，分别用完整路径启动，避免调错程序。

```zsh
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export ANDROID_HOME="$HOME/Library/Android/sdk"
export ANDROID_EMULATOR="$ANDROID_HOME/emulator/emulator"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
java -version
```

**用命令行安装组件和创建手机**　已在 Android Studio 中建好设备可跳过。首次下载时，按提示阅读并确认 SDK 和镜像许可。Command-line Tools 24 的 `sdkmanager` 会转交 Android CLI 处理，首次运行还需要下载 CLI。

```zsh
sdkmanager --install "platform-tools" "emulator" "build-tools;36.0.0" \
  "platforms;android-36" "system-images;android-36;google_apis;arm64-v8a"
avdmanager list device
avdmanager create avd -n UIHubPixel9 -d pixel_9 \
  -k "system-images;android-36;google_apis;arm64-v8a"
```

**启动模拟器**　本机的 Pixel 9 在请求 2048 MB 时会自动上调到 2560 MB。下面沿用实际生效的内存和双核配置。Mac 上的模拟器进程还要为图形渲染等工作分配内存，实际占用可能更高。下方命令只在 UI-Hub 中显示画面，请保持这个终端运行。需要独立窗口时去掉 `-no-window`。更多参数见 [Android Emulator 命令行说明](https://developer.android.com/studio/run/emulator-commandline)。

```zsh
"$ANDROID_EMULATOR" -list-avds
"$ANDROID_EMULATOR" -accel-check
"$ANDROID_EMULATOR" -avd UIHubPixel9 -memory 2560 -cores 2 \
  -no-window -no-snapshot -no-boot-anim -no-audio -gpu host
```

**检查连接**　另开一个已配置上述环境变量的终端。找到状态为 `device` 的行，用对应序列号替换示例中的 `emulator-5554`。

```zsh
adb devices -l
export ANDROID_ID="emulator-5554"
adb -s "$ANDROID_ID" emu avd name
adb -s "$ANDROID_ID" shell getprop sys.boot_completed
```

最后一条命令返回 `1` 后，在 UI-Hub 的「连接设备」中按序列号选择 Android，点「应用连接」。首次连接会安装 UiAutomator2，栏底显示「MJPEG」表示已收到实时画面。用完后，运行 `adb -s "$ANDROID_ID" emu kill` 可关闭这台模拟器并释放内存，已安装的应用会保留。

**单独检查 Android 接入**　完成第 5 节的 Appium 安装后，先断开 UI-Hub 对这台 Android 的连接，再在仓库根目录运行下面的测试。它会检查 UiAutomator2 会话、触控区域、实时预览和 PNG 原图，再关闭测试创建的会话，验证自动恢复。未设置设备 ID 时，日常测试会跳过这一项。

```zsh
UIHUB_ANDROID_ID="$ANDROID_ID" swift test --filter liveAndroidEmulator
```

## 3. 准备 HarmonyOS 模拟器

1. 从[华为开发者联盟](https://developer.huawei.com/consumer/cn/deveco-studio/)下载适合 Apple 芯片的 DevEco Studio，完成安装向导，确认已安装 HarmonyOS SDK 和模拟器工具。需要直接读取实时画面时，选支持 `-streamOutput` 的 **26.0.1 或更高版本模拟器工具**，镜像 API 版本另看应用要求。
2. DevEco Studio 26.0.1 自带 HDC、Emulator、Node.js、JBR、ohpm 和 Hvigor。调试已安装的 HAP 只用 HDC 和 Emulator，不必另装 Appium。下面的路径适用于默认安装位置。把四行 `export` 放进 `~/.zprofile`，新建登录终端后即可使用。保留已有 Node.js 的优先级，避免影响其他项目。

```zsh
export DEVECO_HOME="/Applications/DevEco-Studio.app/Contents"
export DEVECO_SDK_HOME="$DEVECO_HOME/sdk"
export HARMONY_EMULATOR="$DEVECO_HOME/tools/emulator/Emulator"
export PATH="$PATH:$DEVECO_SDK_HOME/default/openharmony/toolchains:$DEVECO_HOME/tools/ohpm/bin:$DEVECO_HOME/tools/hvigor/bin:$DEVECO_HOME/tools/node/bin"

hdc -v
"$HARMONY_EMULATOR" -version
"$HARMONY_EMULATOR" -list -details
```

Android 的 `emulator` 和鸿蒙的 `Emulator` 只差大小写，所以启动鸿蒙时始终用完整路径。单独安装 SDK 的机器可以通过 `UIHUB_HDC` 指定 HDC 的可执行文件。

**安装手机镜像**　可以在 DevEco Studio 的 Tools → Device Manager → Local Emulator → New Emulator 中选择 Phone 和目标镜像，也可以按下方命令安装。已有镜像和实例时直接跳到启动步骤。首次使用时先阅读 SDK 许可和软件服务协议，确认同意后继续。在线镜像有地区和账号限制，参见[创建模拟器](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-emulator-create)和[命令行说明](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-emulator-command-line/)。

```zsh
"$HARMONY_EMULATOR" -license
"$HARMONY_EMULATOR" -imageList -deviceType phone
"$HARMONY_EMULATOR" -screenProfileList -deviceType phone -details

# 版本取自上面输出中的 osVersion 字段，保留括号和空格。
HARMONY_OS="HarmonyOS 7.0.0(26.0.1)"
"$HARMONY_EMULATOR" -install -deviceType phone -osVersion "$HARMONY_OS"
"$HARMONY_EMULATOR" -create UIHubPhone -deviceType phone -osVersion "$HARMONY_OS" \
  -screenProfile "Mate 80" -memory 3
"$HARMONY_EMULATOR" -list -details
```

**启动并连接**　确认该实例处于关机状态，选择空闲的 HDC 端口。示例使用 `10001`，启用共享内存供 UI-Hub 读取画面。需要登录时，请在 DevEco Studio 内登录并启动。如果没有开启 `-streamOutput`，UI-Hub 会用 HDC 定时截图。

```zsh
"$HARMONY_EMULATOR" -start UIHubPhone -hdcPort 10001 -streamOutput
```

启动后在另一个终端运行 `hdc list targets`。首次冷启动需要等待系统进入锁屏。此时如果仍显示 `[Empty]`，运行 `hdc tconn 127.0.0.1:10001`，再检查列表。把示例端口换成实际值。

打开 UI-Hub，点「连接设备」，选中鸿蒙实例。栏底显示「共享内存」后即可上滑进入桌面。第一次点输入框时，按提示选择输入法模式和键盘布局，再点一次输入框。可以用基本模式输入中文。要检查预览和原图的坐标是否一致，在仓库根目录运行以下测试。

```zsh
UIHUB_HARMONY_ID=127.0.0.1:10001 swift test --filter liveHarmonyEmulator
# 不再使用时，按名称关闭这一台模拟器。
"$HARMONY_EMULATOR" -stop UIHubPhone
```

参见[实时画面接口](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-emulator-video/)和 [HDC 指南](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/hdc/)。

## 4. 验证三端能否同时工作

在同一个已配置环境变量的终端中，用上面记录的 ID 替换示例值。先运行截图命令，即使还没有业务安装包，也能检查三台设备是否可用。图片存入新建的临时目录。

```zsh
export ANDROID_ID="emulator-5554"
export IOS_UDID="替换成已启动的 iPhone UDID"
export HARMONY_ID="127.0.0.1:10001"
OUT="$(mktemp -d -t uihub)"
adb -s "$ANDROID_ID" emu screenrecord screenshot "$OUT"
xcrun simctl io "$IOS_UDID" screenshot --display=primary --type=png "$OUT/ios.png"
REMOTE="/data/local/tmp/uihub-$$.png"
hdc -t "$HARMONY_ID" shell uitest screenCap -p "$REMOTE"
hdc -t "$HARMONY_ID" file recv "$REMOTE" "$OUT/harmony.png"
file "$OUT"/*.png
open "$OUT"
```

确认三个文件都能打开，内容分别对应当前三台设备。Android 模拟器自动给截图加时间戳。如果旧版模拟器没有生成文件，可以用 `adb -s "$ANDROID_ID" exec-out screencap -p > "$OUT/android.png"`。需要验证安装时，只针对测试实例执行下面的命令。建议使用空白测试实例，避免覆盖常用应用。

```zsh
adb -s "$ANDROID_ID" install "/实际路径/demo.apk"
xcrun simctl install "$IOS_UDID" "/实际路径/Demo.app"
hdc -t "$HARMONY_ID" install "/实际路径/entry.hap"
```

分别打开 App，进入同一页面后再截一次图。若 iOS 只有真机包，请让构建流程选择 iOS Simulator 目标，取出编译产物中的 `.app`。若鸿蒙应用含多个必需模块，按项目构建说明准备完整的 HAP 集合。

## 5. 按方案准备自动化工具

只检查三端安装包和截图，做到第 4 步即可。当前 UI-Hub 使用方案一。不要在同一台 iPhone 模拟器上同时启动两套自动化服务。

### 方案一 · Appium 和两端驱动

1. 从 [Node.js 官网](https://nodejs.org/en/download)安装 Node.js 24 或 26 的 LTS 版本，确保 npm 至少为 10。用 `node -v` 和 `npm -v` 检查。
2. Android 驱动需要 JDK。可以先用 Android Studio 自带的 JBR，检查 `java` 和 `javac` 都能运行。如果安装位置不同，改成实际路径。也可安装 [Temurin JDK 21](https://adoptium.net/temurin/releases/?version=21) 的 macOS aarch64 包，改用 `export JAVA_HOME="$(/usr/libexec/java_home -v 21)"`。
3. 在独立目录中安装服务和驱动。使用下面的固定版本。不要混用 Appium 3 和只支持 Appium 4 的新版驱动。鸿蒙直接用 HDC，不需要额外 npm 驱动。

```zsh
# 仅调试 Android 时需要下列四行。
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export PATH="$JAVA_HOME/bin:$PATH"
java -version
javac -version
```

安装 Appium 和驱动。在同一台 Mac 上只需装一次。

```zsh
mkdir -p "$HOME/.ui-hub/automation"
cd "$HOME/.ui-hub/automation"
unset APPIUM_HOME
npm init -y
npm install --save-exact --ignore-scripts --no-audit --no-fund \
  appium@3.9.0 appium-uiautomator2-driver@8.7.3 appium-xcuitest-driver@12.22.8
./node_modules/.bin/appium driver list --installed
```

首次安装后保留 `package-lock.json`，重装时在同一目录运行 `npm ci --ignore-scripts`。这组命令用于原生页面调试。若要查看 Android WebView 内部的 DOM，还要单独准备与 WebView 匹配的 ChromeDriver。详见 [Appium 本地依赖管理](https://appium.io/docs/en/latest/guides/managing-exts/)和 [XCUITest 兼容表](https://appium.github.io/appium-xcuitest-driver/latest/installation/requirements/)。

只接 iOS 时，无需安装 JDK 或 Android SDK。下方只需运行 `doctor xcuitest` 检查必需项。UI-Hub 会在连接设备时自动启动服务。如果需要查看完整日志，或 Node.js 安装在自定义路径下，可以在终端手动启动服务并保持终端打开。

```zsh
cd "$HOME/.ui-hub/automation"
unset APPIUM_HOME
./node_modules/.bin/appium driver doctor xcuitest
# 连接 Android 时再设置 ANDROID_HOME 和 JAVA_HOME，并检查 Android 驱动。
./node_modules/.bin/appium driver doctor uiautomator2
# 可选，手动运行时只监听本机。
./node_modules/.bin/appium --address 127.0.0.1 --port 4723
```

手动启动后，在另一个终端执行 `curl -fsS http://127.0.0.1:4723/status`，预期 `value.ready` 为 `true`。这一步只检查服务器。首次创建 iOS 会话时，驱动还要用 Xcode 构建并启动 WebDriverAgent。等两个驱动都能创建会话、读到页面控件并取回画面，才算自动化接入成功。使用完按 Ctrl+C 停止服务。

<details>
<summary>可选验证：创建两端会话，再读取三端控件树</summary>

在另一个终端中设置第 4 步的三个设备 ID 和 HDC 路径，保持 Appium 运行。下面的 [WebDriver 请求](https://appium.io/docs/en/3.2/reference/api/webdriver/) 会在测试模拟器上启动自动化组件，无需业务安装包。先确认预览端口 9101、9102 空闲。

```zsh
SERVER="http://127.0.0.1:4723"
# 设备 ID 来自第 4 步，用不同的端口避免两路预览串到同一栏。
ANDROID_SESSION=$(curl -fsS "$SERVER/session" -H 'Content-Type: application/json' -d @- <<JSON | plutil -extract value.sessionId raw -o - -
{"capabilities":{"alwaysMatch":{"platformName":"Android","appium:automationName":"UiAutomator2","appium:udid":"$ANDROID_ID","appium:mjpegServerPort":9101,"appium:noReset":true,"appium:newCommandTimeout":300}}}
JSON
)
IOS_SESSION=$(curl -fsS "$SERVER/session" -H 'Content-Type: application/json' -d @- <<JSON | plutil -extract value.sessionId raw -o - -
{"capabilities":{"alwaysMatch":{"platformName":"iOS","appium:automationName":"XCUITest","appium:udid":"$IOS_UDID","appium:mjpegServerPort":9102,"appium:noReset":true,"appium:newCommandTimeout":300}}}
JSON
)
echo "$ANDROID_SESSION" "$IOS_SESSION"
```

确认输出为两个不同的会话 ID。任一会话创建失败时，先查看 Appium 终端中的原因。成功后可分别在浏览器打开 `http://127.0.0.1:9101` 和 `http://127.0.0.1:9102`，在模拟器中切换页面，确认两路画面各自更新。在 5 分钟内回到刚才的终端执行下列检查。

```zsh
# 只显示控件树的字节数，避免把页面文字写进终端日志。
for SESSION_ID in "$ANDROID_SESSION" "$IOS_SESSION"; do
  curl -fsS "$SERVER/session/$SESSION_ID/source" | plutil -extract value raw -o - - | wc -c
done
hdc -t "$HARMONY_ID" shell uitest dumpLayout

# 释放会话。若上一步只建成一个会话，仅关闭成功的那个。
curl -fsS -X DELETE "$SERVER/session/$ANDROID_SESSION"
curl -fsS -X DELETE "$SERVER/session/$IOS_SESSION"
```

预期两端的控件树都有内容，HDC 返回已保存的布局文件路径。如果请求报错，不能只靠字节数判断成功。鸿蒙的实时画面仍需接入共享内存读取器或窗口采集后验证。

</details>

### 方案二 · 直接运行 WebDriverAgent（仅供独立验证）

完成第 1 至 4 步。另需 Node.js 和 npm 来获取 [WebDriverAgent](https://github.com/appium/WebDriverAgent) 的工程文件，不必启动 Appium 服务。先确认 `IOS_UDID` 指向已开机的模拟器。

```zsh
mkdir -p "$HOME/.ui-hub/wda"
cd "$HOME/.ui-hub/wda"
npm init -y
npm install --save-exact --ignore-scripts --no-audit --no-fund appium-webdriveragent@16.17.7
xcodebuild -project node_modules/appium-webdriveragent/WebDriverAgent.xcodeproj \
  -scheme WebDriverAgentRunner -destination "platform=iOS Simulator,id=$IOS_UDID" test
```

保持测试进程运行，在另一个终端检查 `curl -fsS http://127.0.0.1:8100/status`。若修改过 WDA 端口，按实际值访问。Android 和鸿蒙的基础控制分别使用 ADB 和 HDC。

窗口采集由 macOS 自带的 [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) 提供。首次采集时根据系统提示，只给实际执行采集的应用授予屏幕录制权限。该权限用于预览，不需要靠辅助功能权限来模拟鼠标点击。

## 6. 扫码和代理的可选准备

- **二维码**　准备一张内容固定、可重复使用的测试码，以及三端都能处理的路由。桌面解码使用 macOS Vision。要验证 App 内识码，确认有相册选图入口或调试包支持传入图片。iOS 相机端到端测试另备真机。
- **网络代理**　有现成的测试代理可以直接复用。需要本地查看请求时，可安装 [Proxyman](https://proxyman.com/docs/debug-devices/ios-simulator) 或 [Charles](https://www.charlesproxy.com/download/)，记录监听地址和端口。先发一条可识别的测试请求，确认命中代理。HTTPS 内容检查还需要测试环境的证书信任配置。默认不修改 Mac 全局代理、不安装根证书。
- 接入外部客户端见[用 MCP 连接外部 Agent](#用-mcp-连接外部-agent)。不要把测试账号、代理口令或带登录令牌的二维码提交到仓库。

## 常见问题

| 现象 | 先检查哪里 |
| --- | --- |
| Xcode 报下载取消，运行时列表为空 | 用 `xcrun simctl list runtimes` 核实。如果本机日志显示局域网内容缓存返回 HTTP 400，可以切换网络重试，或用 [Apple 官方离线导入流程](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)。演示模式无需下载运行时。 |
| `xcrun` 找不到 `simctl` | 运行 `xcode-select -p`。如果只有 `/Library/Developer/CommandLineTools`，安装完整 Xcode 并设置第 1 步的 `DEVELOPER_DIR`。 |
| `adb` 或 `hdc` 指向错误设备 | 重查 `adb devices -l` 和 `hdc list targets`。使用实际序列号，确认没有把 Android 的 ADB 端口分给 HDC。 |
| Android 提示 UiAutomator2 会话中断 | 用 `adb devices -l` 检查设备状态，再用 `adb forward --list` 检查控制和预览转发。会话中断后 Hub 会尝试恢复，短时间内重复失败则保留 ADB 输入和截图。可在该栏的「…」中点「重新连接」。 |
| 鸿蒙能截图，读不到实时帧 | 核对工具版本、启动参数和 macOS 用户。已经运行的实例不能靠重新连接 HDC 补上 `-streamOutput`。 |
| npm 返回 404 或依赖冲突 | 用 `npm config get registry` 和 `npm view appium@3.9.0 version` 检查当前源是否收录指定版本。使用团队批准的软件源，保持三个包的版本匹配。 |
| 服务可用，设备会话失败 | 先确认模拟器已开机，检查两个 `doctor` 的必需项和 WDA 构建日志。确保会话指定正确 ID，且端口未被其他任务占用。 |
