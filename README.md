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

**没有运行中的设备也能试用。** 首次扫描为空时，应用自动进入本地演示。点中间一台手机的「开始导航」，再点「截取三端」，在「叠加」模式切换图层，检查按钮差异。回到「实时调试」，从「示例页面」选择一条路线，点击「联动打开」即可切换三栏。演示数据在本地生成，输入其他网址也不会访问网络。

## 接入真实模拟器

1. 按下面第 1 至 3 节安装需要的平台，先启动模拟器。可以只接一端。第 4 节提供独立截图和装包检查。
2. 按第 5 节的**方案一**启动 Appium，终端保持运行。正常使用 UI-Hub 时，跳过手动创建测试会话的可选步骤，避免端口冲突。方案二只供技术调研参考。
3. 打开应用后点击「连接设备」刷新列表，为每一栏选好实例，再点「应用连接」。启动时每个平台只有一台可用设备会自动连接，多台时需手动选择。界面只列出本机 Android AVD、已启动的 iOS 模拟器和通过 `127.0.0.1:端口` 连接的鸿蒙实例。
4. Android 和 iOS 默认通过本机 `4723` 上的 Appium 创建会话，预览端口分别为 `9101` 和 `9102`。鸿蒙优先读取 `-streamOutput` 的共享内存。实时通道不可用时栏底显示「截图刷新」，每轮截图结束后等待 1 秒。Android 可继续通过 ADB 操作，iOS 触控和文字输入需要 Appium，鸿蒙输入依赖 HDC。恢复服务后在对应栏的「…」中选择「重新连接」。
5. Finder 不一定读取终端的 PATH。默认检查 `~/Library/Android/sdk` 和 `/Applications/DevEco-Studio.app/Contents`。自定义路径可设置 `UIHUB_ADB` 和 `UIHUB_HDC` 为对应可执行文件的绝对路径，再从同一终端运行 `.build/UI-Hub.app/Contents/MacOS/UIHub`。

## 操作速查

| 操作 | 使用方法 |
| --- | --- |
| 调试单端 | 在画面中点击或拖动。先点选输入框，再用该栏底部的键盘按钮发送文字。ADB 输入仅支持基础 ASCII 字符。 |
| 打开页面 | 地址栏接受 HTTPS 链接和 App 已注册的深链。每栏的链接按钮只操作该端，点击「联动打开」或按 ⌘↩ 同时分发。系统接受请求后还需确认实际跳转结果。 |
| 截取原图 | 每栏相机按钮把该设备原图复制到剪贴板。点击「截取三端」或按 ⇧⌘S 并发截图，失败的栏位单独标注。 |
| 截图对比 | 并排查看，或选两端等宽顶对齐，调整上层透明度、交换图层。缩放后拖动图片可同步平移，双击复位平移。点「导出原图」在选定目录下创建一组 PNG。 |
| 查看内存 | 点击窗口右下角查看 UI-Hub 进程物理占用、系统内存压力、活跃内存估算和最近一分钟趋势。模拟器、Appium 均为独立进程。缓存估算按图像尺寸及 PNG 数据长度计算，不能直接与进程占用相加。 |

实时预览最长边限制为 1280 像素，MJPEG 队列只保留最新一帧。窗口最小化或查看对比图时，真实设备暂停取帧并释放实时位图。应用只保留最近一组原始截图，重新截图或切换设备前请导出需要保留的内容。

## Agent 接口

[Hub.swift](Sources/UIHub/Hub.swift) 中的 `AgentGateway.execute` 是桌面与后续 Agent 共用的进程内接口。请求 `HubCommand` 和逐端响应 `HubReply` 均实现了 `Codable`。这个版本没有对外开放 MCP 服务、HTTP 端口或通用 shell。

| 动作 | 参数 |
| --- | --- |
| `devices` | 查询三个栏位的设备 ID、预览来源、是否为演示以及当前能否操作。 |
| `openPage` | `value` 为链接，省略 `target` 时并发分发到三栏。 |
| `tap`、`swipe` | 必须指定 `target`。起点 `from` 和滑动终点 `to` 是画面内的归一化坐标，左上角为原点。 |
| `inputText` | 指定 `target` 和 `value`，输入到当前焦点控件。 |
| `screenshot` | 可指定单端，省略时返回三栏结果。PNG 在编码为 JSON 时使用 Base64 表示。 |

`target` 可选 `android`、`ios`、`harmony`。自动化输入建议一并携带上次查询的 `deviceID`，设备变化时请求会被拒绝。同一设备忙时返回错误，不会把输入排到未知页面上。一次请求可按下面的 JSON 反序列化，返回数组中的 `error` 描述各端失败原因。

```json
{"action":"tap","target":"ios","deviceID":"demo-ios","from":{"x":0.5,"y":0.93}}
```

以下是各平台工具的详细安装方式。装包、配置代理、扫码和自动判定兼容性目前仍需外部工具或人工操作。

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
3. 在 Xcode 27 的 [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub/) 或旧版 Window → Devices and Simulators → Simulators 中创建并启动一台 iPhone。已有可用实例可以直接启动。

```zsh
export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
xcodebuild -version
xcrun --find simctl
xcrun simctl list runtimes
xcrun simctl list devices available
```

验收时确认目标设备为 `Booted`，记下设备名旁边的 UDID。多个实例并存时，后续命令始终使用指定的 UDID。

## 2. 准备 Android Emulator

1. 安装 [Android Studio 的 Mac Apple 芯片版](https://developer.android.com/studio)，完成 Setup Wizard。在 Tools → SDK Manager 中记下 Android SDK Location。
2. 在 SDK Platforms 安装目标 Android 平台，在 SDK Tools 勾选 Android SDK Platform-Tools、Android Emulator、Android SDK Build-Tools 和 Android SDK Command-line Tools (latest)，点击 Apply 完成安装。
3. 在 [Device Manager](https://developer.android.com/studio/run/managing-avds) 新建设备，选择手机和符合应用要求的 ARM64 系统镜像，下载后启动。App 依赖 Google 服务时选带相应服务的镜像。需要独立窗口时，按 [Google 的说明](https://developer.android.com/studio/run/emulator-launch-separate-window)关闭 IDE 内嵌运行。

```zsh
export ANDROID_HOME="$HOME/Library/Android/sdk"
export PATH="$ANDROID_HOME/platform-tools:$ANDROID_HOME/cmdline-tools/latest/bin:$PATH"
export ANDROID_EMULATOR="$ANDROID_HOME/emulator/emulator"
"$ANDROID_EMULATOR" -list-avds
adb version
adb devices -l
```

验收时确认目标行的状态为 `device`，记下序列号，例如 `emulator-5554`。若安装目录不同，以 SDK Manager 显示的路径为准。参见 [Android SDK 环境变量](https://developer.android.com/tools/variables)。

## 3. 准备 HarmonyOS 模拟器

1. 从[华为开发者联盟](https://developer.huawei.com/consumer/cn/deveco-studio/)下载适合 Apple 芯片的 DevEco Studio，完成安装向导，确认已安装 HarmonyOS SDK 和模拟器工具。需要直接读取实时画面时，选支持 `-streamOutput` 的 **26.0.1 或更高版本模拟器工具**，镜像 API 版本另看应用要求。
2. 进入 Tools → Device Manager → Local Emulator → New Emulator，选择 Phone 和目标镜像，创建实例并记下名称。按提示接受 HarmonyOS SDK 许可及模拟器使用协议。华为将在线镜像下载限定在中国大陆，其他地区先确认能否取得官方提供的离线镜像。参见[创建模拟器](https://developer.huawei.com/consumer/cn/doc/doccenter-deveco-studio/ide-emulator-create)和[命令行限制](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/ide-emulator-command-line/)。
3. 在终端检查路径。两个平台的 `emulator` 和 `Emulator` 名字仅大小写不同，macOS 常用文件系统不区分大小写。分别使用绝对路径，避免启动错程序。

```zsh
export DEVECO_HOME="/Applications/DevEco-Studio.app/Contents"
export PATH="$DEVECO_HOME/sdk/default/openharmony/toolchains:$PATH"
export HARMONY_EMULATOR="$DEVECO_HOME/tools/emulator/Emulator"
hdc -v
"$HARMONY_EMULATOR" -version
"$HARMONY_EMULATOR" -list -details
```

如果找不到工具，用 `find "$DEVECO_HOME" -type f \( -name hdc -o -name Emulator \)` 核对实际路径，单独安装 SDK 的机器还需检查 SDK 安装目录。

**启动方式二选一。** 支持命令行的版本，先确认实例已关机，选用空闲的 HDC 端口。示例用 `10001` 避开 Android 常用的 `5555`。如果要求登录开发者账号，请在 DevEco Studio 内登录并启动，跳过下面的启动命令。这类实例可以先验证 HDC，UI-Hub 会用截图刷新预览。

```zsh
export HARMONY_NAME="UIHubPhone"
"$HARMONY_EMULATOR" -start "$HARMONY_NAME" -hdcPort 10001 -streamOutput
```

如果启动命令占用当前终端，在另一个已配置 HDC 的终端运行 `hdc list targets`。等设备启动后记下实际输出的连接标识，例如 `127.0.0.1:10001`。低版本不支持上述参数时直接用设备管理器启动。参见[实时画面接口](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/ide-emulator-video/)和 [HDC 指南](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/hdc/)。

## 4. 验证三端能否同时工作

在同一个已配置环境变量的终端中，用上面记录的 ID 替换示例值。先运行截图命令，即使还没有业务安装包，也能检查三台设备是否可用。图片存入新建的临时目录。

```zsh
export ANDROID_ID="emulator-5554"
export IOS_UDID="替换成已启动的 iPhone UDID"
export HARMONY_ID="127.0.0.1:10001"
OUT="$(mktemp -d -t uihub)"
adb -s "$ANDROID_ID" exec-out screencap -p > "$OUT/android.png"
xcrun simctl io "$IOS_UDID" screenshot "$OUT/ios.png"
REMOTE="/data/local/tmp/uihub-$$.png"
hdc -t "$HARMONY_ID" shell uitest screenCap -p "$REMOTE"
hdc -t "$HARMONY_ID" file recv "$REMOTE" "$OUT/harmony.png"
file "$OUT"/*.png
open "$OUT"
```

确认三个文件都能打开，内容分别对应当前三台设备。需要验证安装时，只针对测试实例执行下面的命令。建议使用空白测试实例，避免覆盖常用应用。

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
3. 在独立目录中安装服务和驱动。以下版本已在本机临时目录里完成加载测试。不要混用 Appium 3 和只支持 Appium 4 的新版驱动。鸿蒙直接用 HDC，不需要额外 npm 驱动。

```zsh
export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
export PATH="$JAVA_HOME/bin:$PATH"
java -version
javac -version

mkdir -p "$HOME/.ui-hub/automation"
cd "$HOME/.ui-hub/automation"
unset APPIUM_HOME
npm init -y
npm install --save-exact --ignore-scripts --no-audit --no-fund \
  appium@3.9.0 appium-uiautomator2-driver@8.7.3 appium-xcuitest-driver@12.22.8
./node_modules/.bin/appium driver list --installed
```

首次安装后保留 `package-lock.json`，重装时在同一目录运行 `npm ci --ignore-scripts`。这组命令用于原生页面调试。若要查看 Android WebView 内部的 DOM，还要单独准备与 WebView 匹配的 ChromeDriver。详见 [Appium 本地依赖管理](https://appium.io/docs/en/latest/guides/managing-exts/)和 [XCUITest 兼容表](https://appium.github.io/appium-xcuitest-driver/latest/installation/requirements/)。

在已设置 `ANDROID_HOME`、`JAVA_HOME` 和 `DEVELOPER_DIR` 的终端检查依赖，处理必需项报错后启动服务。只在本机监听。

```zsh
cd "$HOME/.ui-hub/automation"
unset APPIUM_HOME
./node_modules/.bin/appium driver doctor uiautomator2
./node_modules/.bin/appium driver doctor xcuitest
./node_modules/.bin/appium --address 127.0.0.1 --port 4723
```

在另一个终端执行 `curl -fsS http://127.0.0.1:4723/status`，预期 `value.ready` 为 `true`。这一步只检查服务器。首次创建 iOS 会话时，驱动还要用 Xcode 构建并启动 WebDriverAgent。等两个驱动都能创建会话、读到页面控件并取回画面，才算自动化接入成功。使用完按 Ctrl+C 停止服务。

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
- **Agent**　现阶段无需安装额外的 MCP 服务。后续由 UI-Hub 提供本地工具入口，接入方式见[技术方案](docs/architecture.md)。不要把测试账号、代理口令或带登录令牌的二维码提交到仓库。

## 常见问题

| 现象 | 先检查哪里 |
| --- | --- |
| Xcode 报下载取消，运行时列表为空 | 用 `xcrun simctl list runtimes` 核实。如果本机日志显示局域网内容缓存返回 HTTP 400，可以切换网络重试，或用 [Apple 官方离线导入流程](https://developer.apple.com/documentation/xcode/downloading-and-installing-additional-xcode-components)。演示模式无需下载运行时。 |
| `xcrun` 找不到 `simctl` | 运行 `xcode-select -p`。如果只有 `/Library/Developer/CommandLineTools`，安装完整 Xcode 并设置第 1 步的 `DEVELOPER_DIR`。 |
| `adb` 或 `hdc` 指向错误设备 | 重查 `adb devices -l` 和 `hdc list targets`。使用实际序列号，确认没有把 Android 的 ADB 端口分给 HDC。 |
| 鸿蒙能截图，读不到实时帧 | 核对工具版本、启动参数和 macOS 用户。已经运行的实例不能靠重新连接 HDC 补上 `-streamOutput`。 |
| npm 返回 404 或依赖冲突 | 用 `npm config get registry` 和 `npm view appium@3.9.0 version` 检查当前源是否收录指定版本。使用团队批准的软件源，保持三个包的版本匹配。 |
| 服务可用，设备会话失败 | 先确认模拟器已开机，检查两个 `doctor` 的必需项和 WDA 构建日志。确保会话指定正确 ID，且端口未被其他任务占用。 |
