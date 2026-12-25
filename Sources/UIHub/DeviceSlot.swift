import SwiftUI

enum PreviewSource: String {
    case idle = "未连接"
    case connecting = "连接中"
    case demo = "演示"
    case mjpeg = "MJPEG"
    case shared = "共享内存"
    case still = "截图刷新"
    case lost = "已断开"
}

/// 一个栏位只拥有一个当前设备。换设备时先取消取帧、释放旧会话，不把迟到的帧显示给新设备。
@MainActor @Observable
final class DeviceSlot: Identifiable {
    nonisolated let id: Platform
    var device: Device?
    var frame: Frame?
    var source = PreviewSource.idle
    var busy = false
    var session: String?
    var detail: String?
    var notice: String?
    var isFailure = false
    private(set) var demo: DemoPage?
    private(set) var revision = 0
    @ObservationIgnored private var preview: Task<Void, Never>?
    @ObservationIgnored private var connect: Task<Void, Never>?
    @ObservationIgnored private var toast: Task<Void, Never>?
    @ObservationIgnored private var keepAlive: Task<Void, Never>?
    @ObservationIgnored private var paused = false
    let tools: DeviceTools
    let appium: Appium

    init(_ platform: Platform, tools: DeviceTools, appium: Appium) {
        id = platform
        self.tools = tools
        self.appium = appium
    }

    var ready: Bool { frame != nil && source != .lost && !busy }
    var allowsInput: Bool { ready && (demo != nil || id != .ios || session != nil) }

    func report(_ text: String, error: Bool = false) {
        toast?.cancel()
        isFailure = error
        notice = text
        toast = Task {
            try? await Task.sleep(for: .seconds(error ? 6 : 2))
            if !Task.isCancelled { notice = nil }
        }
    }

    /// 关闭后仍可能有 Appium 的建连请求在路上，等它返回后立即销毁临时会话。
    func bind(_ target: Device?, sample: Bool = false) {
        revision += 1
        let token = revision
        preview?.cancel()
        keepAlive?.cancel()
        toast?.cancel()
        let previous = connect
        previous?.cancel()
        let oldID = session
        session = nil
        device = target
        frame = nil
        busy = false
        notice = nil
        detail = nil
        source = target == nil ? .idle : .connecting
        demo = sample ? DemoPage(platform: id) : nil
        if let demo {
            frame = demo.render()
            source = .demo
        }
        connect = Task {
            await previous?.value
            if let oldID { await appium.close(oldID) }
            guard !Task.isCancelled, !sample, let target else { return }
            // 无需等待 WDA 首次构建完成即可用原始截图检查界面。
            resumePreview()
            guard id != .harmony else { return }
            do {
                let created = try await appium.connect(target)
                guard revision == token, !Task.isCancelled else {
                    await appium.close(created)
                    return
                }
                session = created
                detail = nil
                resumePreview()
                keepAlive = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(100))
                        if Task.isCancelled { return }
                        do { _ = try await appium.viewport(created) } catch {
                            if revision != token || Task.isCancelled { return }
                            session = nil
                            detail = "Appium 会话已失效，请重新连接"
                            resumePreview()
                            await appium.close(created)
                            return
                        }
                    }
                }
            } catch {
                guard token == revision else { return }
                detail = "Appium 未连接。\(id == .ios ? "iOS 暂不支持触控。" : "正在使用 ADB。")\(error.localizedDescription)"
            }
        }
    }

    func pause(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        if paused {
            preview?.cancel()
            // 冻结对比时已持有原图，释放实时位图。恢复后先收到新帧才允许触控。
            if demo == nil, device != nil {
                frame = nil
                source = .connecting
            }
        } else {
            resumePreview()
        }
    }

    func shutdown() async {
        bind(nil)
        await connect?.value
    }

    private func resumePreview() {
        preview?.cancel()
        guard !paused, let target = device, demo == nil else { return }
        let live = session != nil
        preview = Task {
            do {
                if target.platform == .harmony {
                    try await PreviewReader.harmony(target, tools: tools) { [weak self] frame in
                        self?.accept(frame, .shared)
                    }
                } else if live {
                    try await PreviewReader.mjpeg(target.platform.streamPort) { [weak self] frame in
                        self?.accept(frame, .mjpeg)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                detail = "实时画面不可用，已切换到截图。\(error.localizedDescription)"
            }
            while !Task.isCancelled {
                do {
                    let data = try await tools.screenshot(target, preview: true)
                    let next = try await PreviewReader.decode(data)
                    accept(next, .still)
                } catch {
                    if Task.isCancelled { return }
                    source = .lost
                    frame = nil
                    detail = error.localizedDescription
                }
                try? await Task.sleep(for: .milliseconds(source == .lost ? 3000 : 1000))
            }
        }
    }

    private func accept(_ next: Frame, _ mode: PreviewSource) {
        guard !Task.isCancelled else { return }
        frame = next
        source = mode
    }

    func perform(_ command: HubCommand) async throws -> Data? {
        guard let target = device else { throw HubError("设备未连接") }
        guard !busy else { throw HubError("该设备正在执行另一项操作") }
        let token = revision
        busy = true
        defer { if token == revision { busy = false } }
        switch command.action {
        case .devices: return nil
        case .screenshot:
            if demo != nil, let frame { return try await DemoEncoder.shared.encode(frame) }
            return try await tools.screenshot(target)
        case .openPage:
            let link = try command.validLink()
            if demo != nil { demo?.open(link) } else { try await tools.open(link, on: target) }
        case .tap, .swipe, .inputText:
            let input = try command.validInput()
            guard let frame, source != .lost else { throw HubError("没有可操作的设备画面") }
            if demo != nil {
                demo?.apply(input)
            } else if let session {
                try await appium.input(input, session: session, preview: frame.size)
            } else {
                try await tools.input(input, on: target, size: frame.size)
            }
        }
        if token == revision, let demo { frame = demo.render() }
        return nil
    }
}

/// 解码和共享内存轮询在主线程外执行，交给界面一帧后再处理下一帧。
enum PreviewReader {
    static func decode(_ data: Data, original: Bool = false) async throws -> Frame {
        try autoreleasepool { try Frame.decode(data, original: original) }
    }

    static func mjpeg(_ port: Int, show: @MainActor (Frame) -> Void) async throws {
        let reader = MJPEG(port: port)
        defer { reader.stop() }
        for try await data in reader.frames {
            try Task.checkCancellation()
            let frame = try autoreleasepool { try Frame.decode(data) }
            await show(frame)
        }
    }

    static func harmony(_ target: Device, tools: DeviceTools, show: @MainActor (Frame) -> Void) async throws {
        let reader = try HarmonyFrames(id: target.id)
        var lastUpdate = Date()
        var received = false
        while !Task.isCancelled {
            if let frame = reader.next() {
                received = true
                lastUpdate = Date()
                await show(frame)
            } else if Date().timeIntervalSince(lastUpdate) > (received ? 5 : 3) {
                // 静止画面不一定产生新帧。只有目标确实消失时才撤掉画面。
                guard received, try await tools.discover(.harmony).contains(target) else {
                    throw HubError("未收到鸿蒙画面")
                }
                lastUpdate = Date()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
