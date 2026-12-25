import AppKit

/// 坐标只相对于画面内容。WDA 以点为单位，不能直接使用 Retina 截图尺寸。
struct UnitPosition: Codable, Equatable {
    let x, y: Double
    var valid: Bool { (0...1).contains(x) && (0...1).contains(y) }

    func pixels(in size: CGSize) -> (x: Int, y: Int) {
        (
            min(Int(x * size.width), Int(size.width) - 1),
            min(Int(y * size.height), Int(size.height) - 1)
        )
    }
}

/// 手势在这里保留用户意图，各驱动只负责换算坐标和触控时序。
enum Input {
    static let holdMS = 650
    static let swipeMS = 320
    static let dragMS = 500
    case tap(UnitPosition)
    case longPress(UnitPosition)
    case drag(UnitPosition, UnitPosition)
    case swipe(UnitPosition, UnitPosition)
    case text(String)
}

/// Android 和 iOS 共用同一个服务。并发连接时只启动一次，退出时只结束自己启动的进程。
actor LocalAppium {
    private var process: Process?

    func start(port: Int) throws {
        guard process?.isRunning != true else { return }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directory = home.appendingPathComponent(".ui-hub/automation")
        let script = directory.appendingPathComponent("node_modules/appium/index.js")
        guard FileManager.default.fileExists(atPath: script.path) else {
            throw HubError("请按 README 第 5 节安装 Appium，或在本机启动服务后重新连接。")
        }

        // Finder 不加载 shell 配置。先沿用终端环境，再补上 Homebrew 和 SDK 的默认位置。
        var env = ProcessInfo.processInfo.environment
        let path = (env["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        env["PATH"] = path
        env["APPIUM_HOME"] = nil
        env["ANDROID_HOME"] = env["ANDROID_HOME"] ?? home.appendingPathComponent("Library/Android/sdk").path
        let jbr = "/Applications/Android Studio.app/Contents/jbr/Contents/Home"
        if env["JAVA_HOME"] == nil, FileManager.default.fileExists(atPath: jbr) { env["JAVA_HOME"] = jbr }
        let paths = path.split(separator: ":").map { "\($0)/node" }
        guard let node = paths.first(where: FileManager.default.isExecutableFile) else {
            throw HubError("未找到 Node.js，请检查 PATH 或在终端启动 Appium。")
        }
        let server = Process()
        server.executableURL = URL(fileURLWithPath: node)
        server.currentDirectoryURL = directory
        server.environment = env
        server.arguments = [script.path, "--address", "127.0.0.1", "--port", String(port), "--log-level", "warn"]
        server.standardInput = FileHandle.nullDevice
        server.standardOutput = FileHandle.nullDevice
        server.standardError = FileHandle.nullDevice
        try server.run()
        process = server
    }

    func stop() {
        if let process, process.isRunning { process.terminate() }
        process = nil
    }
}

/// 每个实例独占一个 WebDriver 会话，服务地址仅允许本机回环。
struct Appium {
    var port = 4723
    var client = URLSession.shared
    let service = LocalAppium()
    var root: URL { URL(string: "http://127.0.0.1:\(port)")! }
    typealias JSON = [String: Any]

    private func request(
        _ path: String, method: String = "GET", body: JSON? = nil,
        timeout: Double = 12
    ) async throws -> Any {
        var req = URLRequest(url: root.appendingPathComponent(path), timeoutInterval: timeout)
        req.httpMethod = method
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await client.data(for: req)
        let object = try JSONSerialization.jsonObject(with: data) as? JSON
        let value = object?["value"]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let reason = (value as? JSON)?["message"] as? String ?? "Appium 请求失败"
            throw HubError(String(reason.prefix(250)))
        }
        return value ?? NSNull()
    }

    /// 只有端口拒绝连接时才拉起服务。已有进程返回其他错误时，保留错误供用户排查。
    func ensureRunning() async throws {
        for attempt in 0...40 {
            do {
                let status = try await request("status", timeout: 2) as? JSON
                guard status?["ready"] as? Bool == true else { throw HubError("Appium 尚未就绪，请检查本机服务。") }
                return
            } catch let error as URLError where error.code == .cannotConnectToHost {
                if attempt == 0 { try await service.start(port: port) }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        throw HubError("Appium 启动超时。请在终端按 README 第 5 节启动，查看报错。")
    }

    func connect(_ device: Device) async throws -> String {
        try await ensureRunning()
        var caps: JSON = [
            "platformName": device.platform.name,
            "appium:automationName": device.platform == .ios ? "XCUITest" : "UiAutomator2",
            "appium:udid": device.id, "appium:noReset": true,
            "appium:newCommandTimeout": 300, "appium:mjpegServerPort": device.platform.streamPort,
        ]
        if device.platform == .ios {
            // simctl 可独立启动设备。已有 Device Hub 或 Simulator 窗口时沿用它，避免驱动关闭用户的窗口。
            let clients = ["com.apple.dt.Devices", "com.apple.iphonesimulator"]
            caps["appium:isHeadless"] = clients.allSatisfy {
                NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
            }
            caps["appium:skipLogCapture"] = true
            // iOS 27 弹出键盘时，XCTest 可能在点击已生效后继续等待动画数十秒。交互后由下一帧确认结果。
            caps["appium:waitForIdleTimeout"] = 0
            caps["appium:settings[animationCoolOffTimeout]"] = 0
            caps["appium:settings[mjpegServerFramerate]"] = 10
        } else {
            // UiAutomator2 和控制命令共享 ADB 通道，三端并行时限制预览的帧率和带宽。
            caps["appium:skipLogcatCapture"] = true
            caps["appium:settings[mjpegServerFramerate]"] = 6
            caps["appium:settings[mjpegServerScreenshotQuality]"] = 45
        }
        caps["appium:settings[mjpegScalingFactor]"] = 50
        let value =
            try await request(
                "session", method: "POST",
                body: ["capabilities": ["alwaysMatch": caps]], timeout: 150) as? JSON
        guard let id = value?["sessionId"] as? String else { throw HubError("未取得 Appium 会话 ID") }
        return id
    }

    func close(_ id: String) async {
        _ = try? await request("session/\(id)", method: "DELETE", timeout: 5)
    }

    func viewport(_ id: String) async throws -> CGSize {
        let rect = try await request("session/\(id)/window/rect") as? JSON
        guard let w = rect?["width"] as? Double, let h = rect?["height"] as? Double,
            w >= 1, h >= 1
        else { throw HubError("Appium 未返回窗口尺寸") }
        return CGSize(width: w, height: h)
    }

    /// 查询窗口时尚未发出手势。这个阶段失败可以安全地改走 ADB，提交动作后的失败不能重放。
    struct ViewportUnavailable: LocalizedError {
        let underlying: Error
        var errorDescription: String? { underlying.localizedDescription }
    }

    /// 在设备当前方向上查一次可操作区域，再把整段手势作为一次 W3C 动作提交。
    func input(_ input: Input, session id: String, preview: CGSize) async throws {
        let path = "session/\(id)"
        if case .text(let text) = input {
            let active = try await request(path + "/element/active") as? JSON
            guard let element = (active?["element-6066-11e4-a52e-4f735466cecf"] ?? active?["ELEMENT"]) as? String
            else { throw HubError("请先在模拟器中点选输入框") }
            _ = try await request(
                path + "/element/\(element)/value", method: "POST",
                body: ["text": text, "value": [text]])
            return
        }
        let size: CGSize
        do { size = try await viewport(id) } catch { throw ViewportUnavailable(underlying: error) }
        guard (size.width > size.height) == (preview.width > preview.height) else {
            throw HubError("屏幕方向已变化，请等待画面更新")
        }
        func move(_ point: UnitPosition, duration: Int) -> JSON {
            let (x, y) = point.pixels(in: size)
            return ["type": "pointerMove", "duration": duration, "origin": "viewport", "x": x, "y": y]
        }
        let start: UnitPosition
        var contact: [JSON] = []
        switch input {
        case .tap(let point), .longPress(let point):
            start = point
            let duration: Int
            if case .tap = input { duration = 65 } else { duration = Input.holdMS }
            contact = [["type": "pause", "duration": duration]]
        case .swipe(let from, let to):
            start = from
            contact = [move(to, duration: Input.swipeMS)]
        case .drag(let from, let to):
            // 长按与移动必须在同一次按下和抬起之间，否则设备会把拖拽识别成滚动。
            start = from
            contact = [["type": "pause", "duration": Input.holdMS], move(to, duration: Input.dragMS)]
        case .text: return
        }
        let steps: [JSON] = [move(start, duration: 0), ["type": "pointerDown", "button": 0]]
            + contact + [["type": "pointerUp", "button": 0]]
        let finger: JSON = ["type": "pointer", "id": "touch", "parameters": ["pointerType": "touch"], "actions": steps]
        _ = try await request(path + "/actions", method: "POST", body: ["actions": [finger]], timeout: 30)
    }
}
