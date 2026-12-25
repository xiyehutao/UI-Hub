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

    static func parse(_ output: String, for platform: Platform) throws -> [Device] {
        if platform == .ios {
            struct List: Decodable {
                struct Sim: Decodable { let name, udid, state: String }
                let devices: [String: [Sim]]
            }
            let list = try JSONDecoder().decode(List.self, from: Data(output.utf8))
            return list.devices.filter { $0.key.contains(".iOS-") }.flatMap { key, items in
                items.filter { $0.state == "Booted" }.map {
                    Device(platform: .ios, id: $0.udid, name: $0.name)
                }
            }.sorted { $0.id < $1.id }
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
        case .ios: args = ["simctl", "list", "devices", "booted", "-j"]
        case .harmony: args = ["list", "targets"]
        }
        let result = try await run(platform, args)
        return try Device.parse(String(decoding: result, as: UTF8.self), for: platform)
    }

    /// 截图的标准输出可能超过管道容量。使用私有临时文件，错误信息不会混入 PNG。
    func run(_ platform: Platform, _ arguments: [String], timeout: TimeInterval = 12) async throws -> Data {
        let path = try executable(platform)
        return try await withCheckedThrowingContinuation { reply in
            DispatchQueue.global(qos: .userInitiated).async {
                reply.resume(with: Result { try execute(path, platform, arguments, timeout) })
            }
        }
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
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("uihub-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        switch device.platform {
        case .android:
            return try await run(.android, ["-s", device.id, "exec-out", "screencap", "-p"])
        case .ios:
            _ = try await run(.ios, ["simctl", "io", device.id, "screenshot", "--type=png", file.path])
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
    func input(_ action: Input, on device: Device, size: CGSize) async throws {
        let android = device.platform == .android
        guard device.platform != .ios else { throw HubError("iOS 输入需要 Appium，请启动后重新连接") }
        let prefix = android ? "input " : "uitest uiInput "
        func coords(_ p: UnitPosition) -> String {
            let point = p.pixels(in: size)
            return "\(point.x) \(point.y)"
        }
        let command: String
        switch action {
        case .tap(let p): command = (android ? "tap " : "click ") + coords(p)
        case .swipe(let from, let to):
            command = "swipe \(coords(from)) \(coords(to)) " + (android ? "320" : "1000")
        case .text(let value):
            if android && !value.utf8.allSatisfy({ $0 < 128 }) { throw HubError("请连接 Appium 后再输入非 ASCII 字符") }
            command = "text " + Self.shellArgument(android ? value.replacingOccurrences(of: " ", with: "%s") : value)
        }
        _ = try await run(device.platform, [android ? "-s" : "-t", device.id, "shell", prefix + command])
    }
}
