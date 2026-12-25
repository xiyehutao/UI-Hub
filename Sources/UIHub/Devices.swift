import Foundation

enum Platform: String, CaseIterable, Codable, Identifiable {
    case android, ios, harmony
    var id: Self { self }
    var name: String {
        switch self {
        case .android: "Android"
        case .ios: "iOS"
        case .harmony: "HarmonyOS"
        }
    }
    var streamPort: Int { self == .ios ? 9102 : 9101 }
}

struct HubError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// id 是协议使用的目标地址，不能拿展示名或列表中的顺序来选设备。
struct Device: Identifiable, Equatable, Codable {
    let platform: Platform
    let id: String
    let name: String
    var needsBoot = false

    /// 关机的模拟器只供手动选择，启动桌面应用时不额外占用模拟器内存。
    static func onlyRunning(in devices: [Device]) -> Device? {
        let running = devices.filter { !$0.needsBoot }
        return running.count == 1 ? running.first : nil
    }

    static func parse(_ output: String, for platform: Platform) throws -> [Device] {
        if platform == .ios {
            struct List: Decodable {
                struct Sim: Decodable {
                    let name, udid, state: String
                    let isAvailable: Bool?
                }
                let devices: [String: [Sim]]
            }
            let list = try JSONDecoder().decode(List.self, from: Data(output.utf8))
            return list.devices.flatMap { key, items -> [Device] in
                guard let version = key.components(separatedBy: ".iOS-").dropFirst().first else { return [] }
                let os = version.replacingOccurrences(of: "-", with: ".")
                return items.compactMap { sim in
                    guard sim.isAvailable != false, ["Booted", "Shutdown"].contains(sim.state) else { return nil }
                    return Device(
                        platform: .ios, id: sim.udid, name: "\(sim.name) · iOS \(os)", needsBoot: sim.state == "Shutdown")
                }
            }.sorted {
                if $0.needsBoot != $1.needsBoot { return !$0.needsBoot }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let id = fields.first.map(String.init) else { return nil }
            switch platform {
            case .android where id.hasPrefix("emulator-") && fields.dropFirst().first == "device":
                let model = fields.first { $0.hasPrefix("model:") }?.dropFirst(6)
                return Device(
                    platform: platform, id: id, name: model.map { $0.replacingOccurrences(of: "_", with: " ") } ?? id)
            case .harmony where id.hasPrefix("127.0.0.1:") && UInt16(id.dropFirst(10)) != nil:
                return Device(platform: platform, id: id, name: "HarmonyOS · " + String(id.dropFirst(10)))
            default: return nil
            }
        }
    }
}

/// Finder 启动的应用不读取用户的 zsh 配置。允许显式指定工具，其余按 SDK 和 PATH 查找。
struct DeviceTools {
    var env = ProcessInfo.processInfo.environment
    var xcrun = "/usr/bin/xcrun"
    var home = FileManager.default.homeDirectoryForCurrentUser.path

    func executable(_ platform: Platform) throws -> String {
        if platform == .ios { return xcrun }
        let android = platform == .android
        let tool = android ? "adb" : "hdc"
        let sdk = env["ANDROID_HOME"] ?? home + "/Library/Android/sdk"
        let deveco = env["DEVECO_HOME"] ?? "/Applications/DevEco-Studio.app/Contents"
        let defaults =
            android
            ? [sdk + "/platform-tools/adb", "/opt/homebrew/bin/adb"]
            : [deveco + "/sdk/default/openharmony/toolchains/hdc"]
        let path = (env["PATH"] ?? "").split(separator: ":").map { "\($0)/\(tool)" }
        let override = env["UIHUB_" + tool.uppercased()]
        let candidates = override.map { [$0] } ?? (path + defaults)
        guard let file = candidates.first(where: FileManager.default.isExecutableFile) else {
            throw HubError("未找到 \(tool)，请检查 \(platform.name) SDK 路径")
        }
        return file
    }

    func discover(_ platform: Platform) async throws -> [Device] {
        let args: [String]
        switch platform {
        case .android: args = ["devices", "-l"]
        case .ios: args = ["simctl", "list", "devices", "available", "-j"]
        case .harmony: args = ["list", "targets"]
        }
        let result = try await run(platform, args)
        return try Device.parse(String(decoding: result, as: UTF8.self), for: platform)
    }

    /// bootstatus 会等到系统迁移完成。首次开机时，simctl 已显示 Booted，主屏幕却可能还没准备好。
    func bootSimulator(_ id: String) async throws {
        _ = try await run(.ios, ["simctl", "bootstatus", id, "-b"], timeout: 180)
    }

    /// 截图的标准输出可能超过管道容量。使用私有临时文件，错误信息不会混入 PNG。
    func run(_ platform: Platform, _ arguments: [String], timeout: TimeInterval = 12) async throws -> Data {
        try await runTool(executable(platform), platform, arguments, timeout: timeout)
    }

    /// SDK 和本机解包工具都直接传递参数，安装包文件名不会被当作 shell 命令。
    private func runTool(_ path: String, _ platform: Platform, _ arguments: [String], timeout: TimeInterval) async throws
        -> Data
    {
        return try await withCheckedThrowingContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async {
                reply.resume(with: Result { try execute(path, platform, arguments, timeout) })
            }
        }
    }

    /// App Clip 也以 .app 结尾，需读取元数据才能和主应用区分。
    private func appInfo(_ app: URL) -> [String: Any]? {
        let plist = app.appendingPathComponent("Info.plist")
        return try? PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
    }

    /// 安装始终绑定到明确的设备。允许同签名更新，失败时保留原应用和数据。
    func install(_ file: URL, on device: Device) async throws {
        guard file.isFileURL, FileManager.default.fileExists(atPath: file.path) else {
            throw HubError("安装包不存在，请重新选择。")
        }
        let args: [String]
        switch (device.platform, file.pathExtension.lowercased()) {
        case (.android, "apk"): args = ["-s", device.id, "install", "-r", file.path]
        case (.harmony, "hap"): args = ["-t", device.id, "install", "-r", file.path]
        case (.ios, "app"):
            guard let platforms = appInfo(file)?["CFBundleSupportedPlatforms"] as? [String],
                platforms.contains("iPhoneSimulator")
            else { throw HubError("请使用为 iOS Simulator 编译的 .app。真机包和 Mac 应用无法安装到模拟器。") }
            args = ["simctl", "install", device.id, file.path]
        default: throw HubError("安装包和 \(device.platform.name) 设备不匹配。")
        }
        let result = try await run(device.platform, args, timeout: 240)
        // 个别 ADB 和 HDC 版本会把安装错误写到标准输出，同时返回退出码 0。
        let message = String(decoding: result, as: UTF8.self)
        if message.contains("Failure [") || message.localizedCaseInsensitiveContains("install failed") {
            throw HubError(String(message.suffix(450)))
        }
    }

    /// ZIP 根目录只接收一个主应用，忽略与它一起打包的 App Clip。解包和安装都在本次请求的私有临时目录中进行。
    func unpackSimulatorApp(_ zip: URL, into dir: URL) async throws -> URL {
        _ = try await runTool(
            "/usr/bin/tar", .ios, ["-xkf", zip.path, "-C", dir.path, "--no-same-owner", "--no-same-permissions"],
            timeout: 120)
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey])
        let apps = try files.filter { file in
            guard file.pathExtension.lowercased() == "app",
                try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true
            else { return false }
            return appInfo(file)?["NSAppClip"] == nil
        }
        guard apps.count == 1, let app = apps.first else {
            throw HubError("ZIP 根目录需要有一个模拟器主应用。多个主应用请解压后单独选择 .app。")
        }
        return app
    }

    private func execute(_ path: String, _ platform: Platform, _ arguments: [String], _ timeout: TimeInterval) throws -> Data
    {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let out = dir.appendingPathComponent("stdout")
        let err = dir.appendingPathComponent("stderr")
        try Data().write(to: out)
        try Data().write(to: err)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.environment = env
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdout = try FileHandle(forWritingTo: out)
        let stderr = try FileHandle(forWritingTo: err)
        defer {
            try? stdout.close()
            try? stderr.close()
        }
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            if process.isRunning { process.terminate() }
            throw HubError("\(platform.name) 命令超时，请检查模拟器")
        }
        let data = try Data(contentsOf: out)
        let message = String(decoding: data.prefix(1024), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let error = (try? String(contentsOf: err, encoding: .utf8)) ?? ""
        // HDC 即使拒绝企业发布包也可能返回 0，直接提示用户需要哪种签名。
        if platform == .harmony, arguments.contains("install"), message.contains("9568266") {
            throw HubError("鸿蒙拒绝安装（9568266）。HDC 需要 Debug 签名的企业应用，请向构建方索取调试包。")
        }
        // hdc 和 am 有时用退出码 0 报告设备端错误。
        if process.terminationStatus != 0 || message.lowercased().contains("[fail]")
            || message.lowercased().hasPrefix("error") || message.contains("\nError:") || message.contains("error: failed")
            || error.contains("Error:")
        {
            if platform == .ios && error.contains("unable to find utility") {
                throw HubError("未找到 simctl，请安装完整 Xcode")
            }
            let details = error.isEmpty ? message : error
            throw HubError(details.isEmpty ? "\(platform.name) 命令执行失败" : String(details.prefix(240)))
        }
        return data
    }

    /// adb/hdc 会在目标系统再解析一层 shell，含 & 和单引号的深链必须整体传递。
    static func shellArgument(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func open(_ link: String, on device: Device) async throws {
        let args: [String]
        switch device.platform {
        case .ios: args = ["simctl", "openurl", device.id, link]
        case .android:
            args = ["-s", device.id, "shell", "am start -W -a android.intent.action.VIEW -d " + Self.shellArgument(link)]
        case .harmony:
            args = ["-t", device.id, "shell", "aa start -A ohos.want.action.viewData -U " + Self.shellArgument(link)]
        }
        _ = try await run(device.platform, args, timeout: 25)
    }

    /// 取证始终读设备 PNG，避免混入桌面缩放、边框或有损预览。
    func screenshot(_ device: Device, preview: Bool = false) async throws -> Data {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("uihub-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let file = folder.appendingPathComponent("screen.png")
        switch device.platform {
        case .android:
            // 模拟器控制台直接在 Mac 上生成 PNG，避免多兆原图和 UiAutomator2 共用 ADB 数据通道。
            // 控制台按秒命名，预览和手动截图各用独立目录，保证同一秒内也不会读到另一张图。
            let target = ["-s", device.id]
            let command = target + ["emu", "screenrecord", "screenshot", folder.path]
            if (try? await run(.android, command)) != nil,
                let image = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "png" }) {
                return try Data(contentsOf: image)
            }
            // 旧版控制台可能返回帮助信息且退出码为零，没生成文件时再走设备截图。
            return try await run(.android, target + ["exec-out", "screencap", "-p"])
        case .ios:
            // iPhone Duo 的默认显示器可能处于黑屏状态，primary 对应 WDA 正在操作的屏幕。
            _ = try await run(
                .ios, ["simctl", "io", device.id, "screenshot", "--display=primary", "--type=png", file.path],
                timeout: preview ? 25 : 35)
        case .harmony:
            // 预览和取证可能并发。各自复用一个文件，避免读错帧或填满模拟器磁盘。
            let remote =
                "/data/local/tmp/uihub-\(ProcessInfo.processInfo.processIdentifier)-\(preview ? "preview" : "capture").png"
            let target = ["-t", device.id]
            _ = try await run(.harmony, target + ["shell", "uitest", "screenCap", "-p", remote])
            _ = try await run(.harmony, target + ["file", "recv", remote, file.path])
        }
        return try Data(contentsOf: file)
    }

    /// Android 在 Appium 未启动时仍能接受基础手势。iOS 只经 WDA 输入。
    static func inputCommand(_ action: Input, on platform: Platform, size: CGSize) throws -> String {
        let android = platform == .android
        guard platform != .ios else { throw HubError("iOS 输入需要 Appium，请启动后重新连接") }
        let prefix = android ? "input " : "uitest uiInput "
        func coords(_ p: UnitPosition) -> String {
            let point = p.pixels(in: size)
            return "\(point.x) \(point.y)"
        }
        let command: String
        switch action {
        case .tap(let p): command = (android ? "tap " : "click ") + coords(p)
        case .longPress(let point):
            let xy = coords(point)
            command = android ? "swipe \(xy) \(xy) \(Input.holdMS)" : "longClick \(xy)"
        case .swipe(let from, let to), .drag(let from, let to):
            let operation: String
            let ms: Int
            if case .drag = action {
                operation = android ? "draganddrop" : "drag"
                ms = Input.dragMS
            } else {
                operation = "swipe"
                ms = Input.swipeMS
            }
            // UITest 接收每秒像素数，ADB 接收毫秒数。同样的相对距离在不同分辨率上尽量用时一致。
            let distance = hypot((to.x - from.x) * size.width, (to.y - from.y) * size.height)
            let speed = max(200, min(40_000, Int(distance * 1000 / Double(ms))))
            command = "\(operation) \(coords(from)) \(coords(to)) \(android ? ms : speed)"
        case .text(let value):
            if android && !value.utf8.allSatisfy({ $0 < 128 }) { throw HubError("请连接 Appium 后再输入非 ASCII 字符") }
            command = "text " + Self.shellArgument(android ? value.replacingOccurrences(of: " ", with: "%s") : value)
        }
        return prefix + command
    }

    /// 原生输入只发给当前会话绑定的序列号。
    func input(_ action: Input, on device: Device, size: CGSize) async throws {
        let command = try Self.inputCommand(action, on: device.platform, size: size)
        _ = try await run(device.platform, [device.platform == .android ? "-s" : "-t", device.id, "shell", command])
    }
}
