import SwiftUI

/// 桌面端和 MCP 都通过这一组可序列化的动作访问已选设备。
/// 手势和文字要求明确指定平台，只有查询、打开页面和截图可以广播。
struct HubCommand: Codable {
    enum Action: String, Codable { case devices, openPage, tap, swipe, longPress, drag, inputText, screenshot }
    let action: Action
    var target: Platform?
    var value: String?
    var from: UnitPosition?
    var to: UnitPosition?
    var deviceID: String?

    func validLink() throws -> String {
        let text = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
            !["file", "javascript", "data"].contains(scheme), parts.url != nil,
            !(parts.host ?? "").isEmpty || !parts.path.isEmpty,
            !["http", "https"].contains(scheme) || !(parts.host ?? "").isEmpty,
            text.rangeOfCharacter(from: .controlCharacters) == nil
        else {
            throw HubError("请输入完整的 https 地址或 App 深链")
        }
        return text
    }

    func validInput() throws -> Input {
        guard target != nil else { throw HubError("输入操作必须指定一个平台") }
        switch action {
        case .tap, .longPress:
            if let from, from.valid { return action == .tap ? .tap(from) : .longPress(from) }
        case .swipe, .drag:
            if let from, let to, from.valid, to.valid, from != to {
                return action == .swipe ? .swipe(from, to) : .drag(from, to)
            }
        case .inputText:
            guard let value, !value.isEmpty, !value.contains("\0") else { throw HubError("请输入文字") }
            return .text(value)
        default: break
        }
        throw HubError("位置应在画面内，坐标范围为 0 到 1")
    }
}

struct HubReply: Codable {
    let platform: Platform
    let device: Device?
    let preview: String
    let canInput: Bool
    let simulated: Bool
    var png: Data?
    var error: String?
}

struct Snapshot: Identifiable {
    let device: Device
    let data: Data
    let frame: Frame
    var id: Platform { device.platform }
}

/// 同一轮对比共用时间戳。失败的栏位不复用上次的截图。
@MainActor @Observable
final class Hub {
    let slots: [DeviceSlot]
    let mcp = MCPBridge()
    let memory = MemoryMonitor()
    let tools: DeviceTools
    private let appium: Appium
    var available: [Platform: [Device]] = [:]
    var issues: [Platform: String] = [:]
    var scanning = false
    var demo = false
    var route = ""
    var capturing = false
    var comparing = false { didSet { updatePreview() } }
    var minimized = false { didSet { updatePreview() } }
    var shots: [Snapshot] = []
    var shotTime = Date()
    var captureErrors: [Platform: String] = [:]
    var banner: String?
    private var started = false

    init(tools: DeviceTools = DeviceTools(), appium: Appium = Appium()) {
        self.tools = tools
        self.appium = appium
        slots = Platform.allCases.map { DeviceSlot($0, tools: tools, appium: appium) }
    }

    func start() async {
        guard !started else { return }
        started = true
        await scan()
        let empty = available.values.allSatisfy(\.isEmpty)
        configure(samples: empty, selection: available.compactMapValues(Device.onlyRunning))
    }

    /// 每个 SDK 独立探测。多实例时不猜测要操作哪台，留给用户选择。
    func scan() async {
        guard !scanning else { return }
        scanning = true
        defer { scanning = false }
        await withTaskGroup(of: Void.self) { group in
            for platform in Platform.allCases {
                group.addTask { await self.refreshDevices(for: platform) }
            }
        }
    }

    /// 每项查询始终写入发起查询的平台。SDK 在主线程外运行，列表和错误在主线程更新。
    private func refreshDevices(for platform: Platform) async {
        do {
            let devices = try await tools.discover(platform)
            available[platform] = devices
            issues[platform] = platform == .ios && devices.isEmpty
                ? "未找到可用的 iPhone 或 iPad。请在 Xcode 安装 iOS 运行时并创建设备。" : nil
        } catch {
            available[platform] = []
            issues[platform] = error.localizedDescription
        }
    }

    func configure(samples: Bool, selection: [Platform: Device]) {
        let switching = samples != demo
        demo = samples
        if switching || samples { route = samples ? DemoPage.routes[0] : "" }
        shots.removeAll()
        comparing = false
        for slot in slots {
            let target = samples ? DemoPage.device(slot.id) : selection[slot.id]
            let needsReconnect = slot.source == .lost || slot.source == .still
            if samples || switching || target != slot.device || needsReconnect { slot.bind(target, sample: samples) }
        }
    }

    private func updatePreview() {
        for slot in slots { slot.pause(comparing || minimized) }
    }

    func shutdown() async {
        mcp.stop()
        await withTaskGroup(of: Void.self) { group in
            for slot in slots { group.addTask { await slot.shutdown() } }
        }
        await appium.service.stop()
    }

    func execute(_ command: HubCommand) async -> [HubReply] {
        let selected = slots.filter { command.target == nil || $0.id == command.target }
        return await withTaskGroup(of: HubReply.self) { group in
            for slot in selected {
                group.addTask { @MainActor in
                    let token = slot.revision
                    var reply = HubReply(
                        platform: slot.id, device: slot.device, preview: slot.source.rawValue,
                        canInput: slot.allowsInput, simulated: slot.demo != nil)
                    guard command.action != .devices else { return reply }
                    do {
                        if let deviceID = command.deviceID, deviceID != slot.device?.id { throw HubError("目标设备已切换") }
                        let bytes = try await slot.perform(command)
                        guard slot.revision == token else { throw HubError("操作期间已切换设备") }
                        reply.png = bytes
                        if command.action == .openPage { slot.report(self.demo ? "演示页面已更新" : "已发送打开请求") }
                    } catch {
                        reply.error = error.localizedDescription
                        if token == slot.revision { slot.report(error.localizedDescription, error: true) }
                    }
                    return reply
                }
            }
            var results: [HubReply] = []
            for await value in group { results.append(value) }
            return selected.compactMap { slot in results.first { $0.platform == slot.id } }
        }
    }

    func send(_ command: HubCommand) {
        Task { _ = await execute(command) }
    }

    func capture() async {
        guard !capturing else { return }
        capturing = true
        defer { capturing = false }
        let timestamp = Date()
        let replies = await execute(HubCommand(action: .screenshot))
        var next: [Snapshot] = []
        var errors: [Platform: String] = [:]
        for reply in replies {
            guard let data = reply.png, let device = reply.device else {
                errors[reply.platform] = reply.error ?? "未取得截图"
                continue
            }
            do {
                let frame = try await PreviewReader.decode(data, original: true)
                next.append(Snapshot(device: device, data: data, frame: frame))
            } catch { errors[reply.platform] = error.localizedDescription }
        }
        if next.isEmpty {
            shots.removeAll()
            comparing = false
            banner = "未取得任何截图，请检查设备连接。"
            return
        }
        shots = next
        shotTime = timestamp
        captureErrors = errors
        comparing = true
    }

    func copy(_ slot: DeviceSlot) async {
        let reply = await execute(HubCommand(action: .screenshot, target: slot.id)).first
        guard let bytes = reply?.png, (try? await PreviewReader.decode(bytes)) != nil else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(bytes, forType: .png)
        slot.report("已复制原图")
    }

    /// 只由桌面用户选择导出位置。每次新建目录，保留设备原图。
    func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "保存截图"
        guard panel.runModal() == .OK, let root = panel.url else { return }
        do { NSWorkspace.shared.open(try saveSnapshots(in: root)) }
        catch { banner = error.localizedDescription }
    }

    /// 直接写原始 PNG 字节，图层透明度和当前缩放均不影响导出。
    func saveSnapshots(in root: URL) throws -> URL {
        let dir = root.appendingPathComponent(
            "UI-Hub-\(Int(shotTime.timeIntervalSince1970))-\(UUID().uuidString.prefix(5))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        for shot in shots {
            try shot.data.write(to: dir.appendingPathComponent(shot.id.name + ".png"), options: .atomic)
        }
        return dir
    }

    var bufferBytes: UInt64 {
        func bytes(_ frame: Frame?) -> Int {
            guard let image = frame?.image else { return 0 }
            return image.bytesPerRow * image.height
        }
        return UInt64(slots.reduce(0) { $0 + bytes($1.frame) } + shots.reduce(0) { $0 + bytes($1.frame) + $1.data.count })
    }
}
