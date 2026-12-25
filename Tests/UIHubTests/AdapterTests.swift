import Foundation
import Testing

@testable import UIHub

/// 在 URLSession 边界检查 W3C 请求，测试不会连接开发者的 Appium 服务。
private final class WebDriverFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        typealias Object = [String: Any]
        var bytes = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 2048)
            while stream.hasBytesAvailable {
                let count = stream.read(&buf, maxLength: buf.count)
                if count <= 0 { break }
                bytes.append(contentsOf: buf.prefix(count))
            }
        }
        let body = (try? JSONSerialization.jsonObject(with: bytes)) as? Object
        var value: Any = NSNull()
        var status = 200
        switch (request.httpMethod ?? "", url.path) {
        case ("GET", "/status"):
            value = ["ready": true]
        case ("POST", "/session"):
            let caps = (body?["capabilities"] as? Object)?["alwaysMatch"] as? Object
            let ios = caps?["platformName"] as? String == "iOS"
            if caps?["appium:udid"] as? String != "fixture" || caps?["appium:mjpegServerPort"] as? Int != (ios ? 9102 : 9101)
                || caps?["appium:automationName"] as? String != (ios ? "XCUITest" : "UiAutomator2")
                || ios != (caps?["appium:isHeadless"] is Bool)
                || caps?["appium:settings[mjpegServerFramerate]"] as? Int != (ios ? 10 : 6)
                || caps?["appium:settings[mjpegScalingFactor]"] as? Int != 50
            {
                status = 400
            }
            value = ["sessionId": "s1"]
        case ("GET", "/session/s1/window/rect"):
            value = ["width": 390, "height": 844]
        case ("POST", "/session/s1/actions"):
            // 中点在截图上为 (390, 844)，在 WDA 坐标系中应为 (195, 422)。
            let source = (body?["actions"] as? [Object])?.first
            let steps = source?["actions"] as? [Object] ?? []
            let types = steps.compactMap { $0["type"] as? String }
            let contact = Array(types.dropFirst(2).dropLast())
            if ![["pause"], ["pointerMove"], ["pause", "pointerMove"]].contains(contact)
                || types.prefix(2) != ["pointerMove", "pointerDown"]
                || (steps.count == 5 && steps[2]["duration"] as? Int != Input.holdMS)
                || steps.first?["x"] as? Int != 195 || steps.first?["y"] as? Int != 422
                || steps.last?["type"] as? String != "pointerUp"
            {
                status = 400
            }
        case ("GET", "/session/s1/element/active"):
            value = ["element-6066-11e4-a52e-4f735466cecf": "focused"]
        case ("POST", "/session/s1/element/focused/value"):
            if body?["text"] as? String != "中文测试" { status = 400 }
        case ("DELETE", "/session/s1"): break
        default:
            status = 404
            value = ["message": "session expired"]
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: ["value": value]))
        client?.urlProtocolDidFinishLoading(self)
    }
}

struct AdapterTests {
    /// 直链可能带签名参数，格式判断只看文件后缀。网页和跨端包不能送入安装器。
    @Test func installationLinks() throws {
        let hap = "http://builds.local/nightly/test.HAP?build=42&part=a%2Fb"
        #expect(try Platform.harmony.packageLink(" \(hap)\n").absoluteString == hap)
        #expect(try Platform.ios.packageLink("https://builds.local/app.zip").pathExtension == "zip")
        #expect(try Platform.android.packageLink("https://builds.local/app.apk").pathExtension == "apk")
        for link in ["file:///tmp/a.hap", "javascript:foo", "https://builds.local/a.apk", "https://builds.local/?a=.hap"] {
            #expect(throws: HubError.self) { try Platform.harmony.packageLink(link) }
        }
        #expect(throws: HubError.self) { try Platform.ios.packageLink("https://builds.local/phone.ipa") }
    }

    /// 同页有三个平台和多种产物，iOS 仅展示模拟器 ZIP，按构建时间倒序排列。
    @Test func catalogFiltersByPlatform() throws {
        let html = #"""
            <script type="application/json" id="install-list-history">{"platforms":{
            "iOS":[{"zipUrl":"https://builds.local/old.zip","builtAt":"2026-10-01"},
                   {"ipaUrl":"https://builds.local/phone.ipa","builtAt":"2026-12-02"},
                   {"zipUrl":"https://builds.local/sim.zip","builtAt":"2026-12-01"}],
            "Android":[{"apkUrl":"https://builds.local/demo.apk"}],
            "Harmony":[{"hapUrl":"https://builds.local/demo.hap"},{"hapUrl":"file:///tmp/demo.hap"}]
            }}</script>
            """#
        let data = Data(html.utf8)
        #expect(try TestBuild.parse(data, for: .ios).map { $0.url.lastPathComponent } == ["sim.zip", "old.zip"])
        #expect(try TestBuild.parse(data, for: .android).first?.url.lastPathComponent == "demo.apk")
        #expect(try TestBuild.parse(data, for: .harmony).map { $0.url.lastPathComponent } == ["demo.hap"])
        #expect(throws: HubError.self) { try TestBuild.parse(Data("login".utf8), for: .ios) }
    }

    /// 实际构建可能把主应用和 App Clip 并排放在根目录，不能按文件顺序猜测安装目标。
    @Test func simulatorArchiveWithClip() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let out = root.appendingPathComponent("extracted")
        try files.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        for name in ["A.app", "B.app"] {
            let app = root.appendingPathComponent(name)
            try files.createDirectory(at: app, withIntermediateDirectories: false)
            var info: [String: Any] = ["CFBundleSupportedPlatforms": ["iPhoneSimulator"]]
            if name == "A.app" { info["NSAppClip"] = [String: String]() }
            let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0)
            try plist.write(to: app.appendingPathComponent("Info.plist"))
        }
        let zip = Process()
        zip.currentDirectoryURL = root
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.arguments = ["-qr", "test.zip", "A.app", "B.app"]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        let app = try await DeviceTools().unpackSimulatorApp(root.appendingPathComponent("test.zip"), into: out)
        #expect(app.lastPathComponent == "B.app")
    }

    /// 三端使用同一份命令记录，确保本地路径作为完整参数传递，安装后不执行启动命令。
    @Test @MainActor func localInstallTargets() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("calls")
        let cli = dir.appendingPathComponent("cli")
        let script = #"""
            #!/bin/zsh
            print -r -- "${(j:|:)@}" >> "$CALLS"
            if [[ "$*" == *rejected.apk ]]; then echo "Failure [INSTALL_FAILED_INVALID_APK]"; fi
            if [[ "$*" == *enterprise.hap ]]; then echo "error: failed to install bundle. code:9568266"; fi
            """#
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let tools = DeviceTools(env: ["UIHUB_ADB": cli.path, "UIHUB_HDC": cli.path, "CALLS": log.path], xcrun: cli.path)
        for (platform, ext) in [(Platform.android, "apk"), (.harmony, "hap"), (.ios, "app")] {
            let target = Device(platform: platform, id: platform.rawValue, name: "test")
            let slot = DeviceSlot(platform, tools: tools, appium: Appium())
            slot.device = target
            slot.source = .still
            let file = dir.appendingPathComponent("测试 1.\(ext)")
            if platform == .ios {
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
                let plist = try PropertyListSerialization.data(
                    fromPropertyList: ["CFBundleSupportedPlatforms": ["iPhoneSimulator"]], format: .binary, options: 0)
                try plist.write(to: file.appendingPathComponent("Info.plist"))
            } else {
                try Data().write(to: file)
            }
            let job = AppInstallation()
            try await job.install(file, on: slot, target: target)
            #expect(job.phase == .done && !slot.busy)
            #expect(FileManager.default.fileExists(atPath: file.path))
        }
        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(calls.count == 3)
        #expect(calls.first == "-s|android|install|-r|\(dir.path)/测试 1.apk")
        #expect(calls.contains("-t|harmony|install|-r|\(dir.path)/测试 1.hap"))
        #expect(calls.last == "simctl|install|ios|\(dir.path)/测试 1.app")
        let release = dir.appendingPathComponent("enterprise.hap")
        try Data().write(to: release)
        do {
            try await tools.install(release, on: Device(platform: .harmony, id: "h", name: "H"))
            Issue.record("未识别 HDC 返回的签名错误")
        } catch {
            #expect(error.localizedDescription.contains("9568266") && error.localizedDescription.contains("Debug"))
        }
        let apk = dir.appendingPathComponent("rejected.apk")
        try Data().write(to: apk)
        await #expect(throws: HubError.self) {
            try await tools.install(apk, on: Device(platform: .android, id: "a", name: "A"))
        }
        await #expect(throws: HubError.self) {
            try await tools.install(apk, on: Device(platform: .harmony, id: "h", name: "H"))
        }
    }

    /// 只有指定实例后才运行。测试读取当前屏幕，不在开发者的业务页面上模拟点击。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UIHUB_IOS_UDID"] != nil))
    func liveIOSSimulator() async throws {
        try await checkPreview(.ios, variable: "UIHUB_IOS_UDID", source: .mjpeg)
    }

    /// 即使 UiAutomator2 连接失败，ADB 仍能截图。这里要求收到实时帧，避免漏掉驱动问题。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["UIHUB_ANDROID_ID"] != nil))
    func liveAndroidEmulator() async throws {
        try await checkPreview(.android, variable: "UIHUB_ANDROID_ID", source: .mjpeg)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["UIHUB_HARMONY_ID"] != nil))
    func liveHarmonyEmulator() async throws {
        try await checkPreview(.harmony, variable: "UIHUB_HARMONY_ID", source: .shared)
    }

    /// 实时通道和取证通道独立检查，避免把截图轮询当成实时预览。
    @MainActor private func checkPreview(_ platform: Platform, variable: String, source: PreviewSource) async throws {
        let id = try #require(ProcessInfo.processInfo.environment[variable])
        let hub = Hub()
        let devices = try await hub.tools.discover(platform)
        let target = try #require(devices.first { $0.id == id })
        let slot = try #require(hub.slots.first { $0.id == platform })
        hub.configure(samples: false, selection: [platform: target])
        do {
            // 首次连接时，iOS 会编译 WDA，Android 会把 UiAutomator2 安装到新设备。
            let deadline = ContinuousClock.now + .seconds(source == .mjpeg ? 350 : 10)
            while slot.source != source && slot.detail == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
            }
            try #require(slot.source == source, "\(slot.detail ?? "未收到实时画面")")
            #expect(slot.allowsInput)
            let preview = try #require(slot.frame)
            let reply = await hub.execute(HubCommand(action: .screenshot, target: platform, deviceID: id))
            let png = try #require(reply.first?.png, "\(reply.first?.error ?? "未取得原图")")
            let frame = try Frame.decode(png, original: true)
            if source == .mjpeg {
                let session = try #require(slot.session)
                let viewport = try await slot.appium.viewport(session)
                #expect(frame.size.width >= viewport.width)
                #expect(frame.size.height >= viewport.height)
                #expect((preview.size.width > preview.size.height) == (frame.size.width > frame.size.height))
                if platform == .android {
                    // 连续取全尺寸原图时，预览和触控会话都应保留。
                    for _ in 0..<4 {
                        let captured = await hub.execute(HubCommand(action: .screenshot, target: platform, deviceID: id))
                        let data = try #require(captured.first?.png)
                        #expect(try Frame.decode(data, original: true).size == frame.size)
                        #expect(slot.source == .mjpeg && slot.session == session)
                    }
                    // 只释放测试自己创建的会话，模拟预览和触控同时掉线。恢复过程中不点击业务页面。
                    await slot.appium.close(session)
                    let reconnectBy = ContinuousClock.now + .seconds(60)
                    while (slot.session == nil || slot.session == session || slot.source != .mjpeg),
                        ContinuousClock.now < reconnectBy {
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    let restored = try #require(slot.session, "\(slot.detail ?? "未恢复 Android 会话")")
                    #expect(restored != session)
                    #expect(slot.source == .mjpeg)
                    #expect(try await slot.appium.viewport(restored) == viewport)
                }
            } else {
                #expect(preview.size == frame.size)
            }
            #expect(reply.first?.simulated == false)
            print("\(platform.name) 已接收\(source.rawValue)画面，原图尺寸 \(frame.size)")
        } catch {
            await hub.shutdown()
            throw error
        }
        await hub.shutdown()
    }

    @Test func driverRequests() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebDriverFixture.self]
        let api = Appium(client: URLSession(configuration: config))
        defer { api.client.invalidateAndCancel() }
        for platform in [Platform.android, .ios] {
            let session = try await api.connect(Device(platform: platform, id: "fixture", name: "test"))
            #expect(session == "s1")
            let preview = CGSize(width: 780, height: 1688)
            let middle = UnitPosition(x: 0.5, y: 0.5)
            try await api.input(.tap(middle), session: session, preview: preview)
            try await api.input(.swipe(middle, .init(x: 0.5, y: 0.3)), session: session, preview: preview)
            try await api.input(.longPress(middle), session: session, preview: preview)
            try await api.input(.drag(middle, .init(x: 0.2, y: 0.2)), session: session, preview: preview)
            try await api.input(.text("中文测试"), session: session, preview: preview)
            await api.close(session)
        }
        await #expect(throws: HubError.self) { try await api.viewport("invalid") }
    }

    /// 同一个拖拽在 ADB 上使用毫秒，UITest 使用像素每秒。长按不能退化成点击。
    @Test func nativeGestures() throws {
        let size = CGSize(width: 400, height: 800)
        let start = UnitPosition(x: 0.5, y: 0.75)
        let end = UnitPosition(x: 0.5, y: 0.25)
        func native(_ action: Input, _ platform: Platform) throws -> String {
            try DeviceTools.inputCommand(action, on: platform, size: size)
        }
        #expect(try native(.longPress(start), .android) == "input swipe 200 600 200 600 650")
        #expect(try native(.longPress(start), .harmony) == "uitest uiInput longClick 200 600")
        #expect(try native(.drag(start, end), .android) == "input draganddrop 200 600 200 200 500")
        #expect(try native(.drag(start, end), .harmony) == "uitest uiInput drag 200 600 200 200 800")
        #expect(try native(.swipe(start, end), .harmony) == "uitest uiInput swipe 200 600 200 200 1250")
        #expect(throws: HubError.self) { try native(.tap(end), .ios) }
    }

    /// 临时命令只记录参数。三个适配器使用真实 Process 管道，不接触本机设备。
    @MainActor
    @Test func cliTargetingAndScreenshots() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let tool = dir.appendingPathComponent("test-cli")
        let log = dir.appendingPathComponent("commands")
        let script = #"""
            #!/bin/zsh
            print -r -- "$@" >> "$CALLS"
            case "$*" in
              "devices -l") print 'emulator-5554 device model:Pixel_9' ;;
              "list targets") print '127.0.0.1:10001' ;;
              "simctl list devices available -j") print -r -- '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-1":[{"name":"Phone","state":"Shutdown","udid":"ios-1"}]}}' ;;
              "-s android-1 emu screenrecord screenshot "*) printf 'android' > "$6/Screenshot_1.png" ;;
              *"exec-out screencap"*) printf 'fallback' ;;
              *"simctl io"*) printf 'ios' > "$7" ;;
              *"file recv"*) printf 'harmony' > "$6" ;;
              *"uitest screenCap"*) print -r -- 'ScreenCap saved' ;;
              *"failure"*) print -r -- '[Fail]device not found' ;;
            esac
            """#
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let tools = DeviceTools(env: ["UIHUB_ADB": tool.path, "UIHUB_HDC": tool.path, "CALLS": log.path], xcrun: tool.path)
        let devices = try await tools.discover(.ios)
        let phone = try #require(devices.first)
        #expect(phone.needsBoot)
        #expect(try String(contentsOf: log, encoding: .utf8) == "simctl list devices available -j\n")
        let hub = Hub(tools: tools)
        await hub.scan()
        #expect(hub.available[.ios] == devices)
        #expect(hub.available[.harmony]?.first?.id == "127.0.0.1:10001")
        #expect(hub.available[.android]?.first?.id == "emulator-5554")
        hub.slots[0].bind(phone)
        #expect(hub.slots[0].device == nil)
        try await tools.bootSimulator(phone.id)
        let route = "example://detail?page=42&mode=edit"
        for platform in Platform.allCases {
            let device = Device(platform: platform, id: platform.rawValue + "-1", name: "test")
            try await tools.open(route, on: device)
            let bytes = try await tools.screenshot(device)
            #expect(String(decoding: bytes, as: UTF8.self) == platform.rawValue)
        }
        // 旧版模拟器不生成文件时仍能取图，且只能从指定序列号读取。
        let legacy = Device(platform: .android, id: "legacy", name: "test")
        let fallback = try await tools.screenshot(legacy)
        #expect(String(decoding: fallback, as: UTF8.self) == "fallback")
        let calls = try String(contentsOf: log, encoding: .utf8)
        #expect(calls.contains("-s android-1 emu screenrecord screenshot "))
        #expect(!calls.contains("-s android-1 exec-out"))
        #expect(calls.contains("-s legacy exec-out screencap -p"))
        #expect(calls.contains("simctl bootstatus ios-1 -b"))
        #expect(calls.contains("-s android-1 shell am start -W -a android.intent.action.VIEW -d '\(route)'"))
        #expect(calls.contains("simctl openurl ios-1 \(route)"))
        #expect(calls.contains("simctl io ios-1 screenshot --display=primary --type=png"))
        #expect(calls.contains("-t harmony-1 shell aa start -A ohos.want.action.viewData -U '\(route)'"))
        #expect(calls.contains("-t harmony-1 shell uitest screenCap"))
        await #expect(throws: HubError.self) { try await tools.run(.harmony, ["failure"]) }
    }
}
