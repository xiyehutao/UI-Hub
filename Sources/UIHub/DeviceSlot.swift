import SwiftUI

enum PreviewSource: String {
    case idle = "未连接"
    case booting = "正在开机"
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
    @ObservationIgnored private var lastRecovery: ContinuousClock.Instant?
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
        // 错误的平台绑定会让安装和触控命令发往另一栏的设备。
        if let target, target.platform != id {
            report("该设备不属于 \(id.name)，请重新选择。", error: true)
            return
        }
        lastRecovery = nil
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
        source = target == nil ? .idle : (id == .ios ? .booting : .connecting)
        demo = sample ? DemoPage(platform: id) : nil
        if let demo {
            frame = demo.render()
            source = .demo
        }
        connect = Task {
            await previous?.value
            if let oldID { await appium.close(oldID) }
            guard !Task.isCancelled, !sample, let target else { return }
            if id == .ios {
                do { try await tools.bootSimulator(target.id) } catch {
                    guard revision == token else { return }
                    source = .lost
                    detail = "iOS 启动失败。\(error.localizedDescription)"
                    return
                }
                guard !Task.isCancelled, revision == token else { return }
                device?.needsBoot = false
                source = .connecting
            }
            // iOS 构建 WDA 时先显示 simctl 截图。Android 建连与原图传输共用 ADB，建连期间暂停原图轮询。
            if id != .android { resumePreview() }
            guard id != .harmony else { return }
            await attach(target, token: token)
        }
    }

    /// 同一栏只保留一个会话。Android 建连失败后切换到原生截图和输入。
    private func attach(_ target: Device, token: Int) async {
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
                    try? await Task.sleep(for: .seconds(id == .android ? 30 : 100))
                    guard !Task.isCancelled, !busy else { continue }
                    do { _ = try await appium.viewport(created) }
                    catch {
                        guard revision == token, !Task.isCancelled else { return }
                        retire(created)
                        return
                    }
                }
            }
        } catch {
            guard token == revision else { return }
            detail = "Appium 未连接。\(id == .ios ? "iOS 暂不支持触控。" : "正在使用 ADB。")\(error.localizedDescription)"
            if id == .android { resumePreview() }
        }
    }

    /// ADB 短暂掉线会同时清掉 UiAutomator2 和 MJPEG 的端口转发。先释放旧会话，再恢复同一台设备。
    /// 如果新会话随即再次中断，保留 ADB 操作，避免在网络异常时不断安装驱动。
    private func retire(_ expired: String) {
        guard let target = device, session == expired else { return }
        let token = revision
        let retry = id == .android && (lastRecovery.map { $0.duration(to: .now) > .seconds(30) } ?? true)
        if retry { lastRecovery = .now }
        session = nil
        keepAlive?.cancel()
        if source == .mjpeg {
            frame = nil
            source = .connecting
        }
        detail = retry ? "Android 连接中断，正在恢复触控和预览" : "Appium 会话已失效，请重新连接"
        if retry { preview?.cancel() } else { resumePreview() }
        connect = Task {
            await appium.close(expired)
            guard retry, revision == token, !Task.isCancelled else { return }
            // 给模拟器留出重新注册 ADB 传输的时间。
            try? await Task.sleep(for: .seconds(1))
            guard revision == token, !Task.isCancelled else { return }
            await attach(target, token: token)
        }
    }

    func pause(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        guard source != .booting else { return }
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
        let live = session
        preview = Task {
            do {
                if target.platform == .harmony {
                    try await PreviewReader.harmony(target, tools: tools) { [weak self] frame in
                        self?.accept(frame, .shared)
                    }
                } else if live != nil {
                    try await PreviewReader.mjpeg(target.platform.streamPort) { [weak self] frame in
                        self?.accept(frame, .mjpeg)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                if id == .android, let live, live == session {
                    retire(live)
                    return
                }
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
        guard source != .booting else { throw HubError("正在启动 iOS 模拟器，请稍候") }
        guard !busy else { throw HubError("该设备正在执行另一项操作") }
        let token = revision
        busy = true
        defer { if token == revision { busy = false } }
        switch command.action {
        case .devices: return nil
        case .screenshot:
            if demo != nil, let frame { return try await DemoEncoder.shared.encode(frame) }
            // 原图和 MJPEG 复用模拟器的 ADB 传输。暂停取帧，保留最后一帧和触控会话，避免大图挤断连接。
            if id == .android, let session {
                preview?.cancel()
                await preview?.value
                guard token == revision else { throw HubError("设备已切换") }
                defer { if token == revision, self.session == session { resumePreview() } }
                return try await tools.screenshot(target)
            }
            return try await tools.screenshot(target)
        case .openPage:
            let link = try command.validLink()
            if demo != nil { demo?.open(link) } else { try await tools.open(link, on: target) }
        case .tap, .swipe, .longPress, .drag, .inputText:
            let input = try command.validInput()
            guard let frame, source != .lost else { throw HubError("没有可操作的设备画面") }
            if demo != nil {
                demo?.apply(input)
            } else if let session {
                do {
                    try await appium.input(input, session: session, preview: frame.size)
                } catch is Appium.ViewportUnavailable where id == .android {
                    // 此时动作尚未提交。MJPEG 可能缩过图，原生输入必须使用完整屏幕尺寸。
                    guard revision == token else { throw HubError("设备已切换") }
                    retire(session)
                    let original = try await tools.screenshot(target)
                    let size = try await PreviewReader.decode(original).size
                    guard revision == token, (size.width > size.height) == (frame.size.width > frame.size.height)
                    else { throw HubError("设备或屏幕方向已变化") }
                    try await tools.input(input, on: target, size: size)
                } catch {
                    // 只探测会话，不重试可能已经送达的点击或文字。
                    if id == .android, (try? await appium.viewport(session)) == nil {
                        retire(session)
                        throw HubError("Android 连接中断，操作结果未知。请先检查页面再继续。")
                    }
                    throw error
                }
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
        var screen: CGSize?
        while !Task.isCancelled {
            if let frame = reader.next() {
                // 共享内存按模拟器窗口缩放，UITest 却按设备像素点击。首次取帧和转屏时用原图校准。
                let landscape = frame.size.width > frame.size.height
                if screen.map({ $0.width > $0.height }) != landscape {
                    let png = try await tools.screenshot(target, preview: true)
                    screen = try Frame.decode(png, original: true).size
                }
                lastUpdate = Date()
                if let screen { await show(Frame(image: frame.image, size: screen)) }
            } else if Date().timeIntervalSince(lastUpdate) > (screen != nil ? 5 : 3) {
                // 静止画面不一定产生新帧。只有目标确实消失时才撤掉画面。
                guard screen != nil, try await tools.discover(.harmony).contains(target) else {
                    throw HubError("未收到鸿蒙画面")
                }
                lastUpdate = Date()
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
