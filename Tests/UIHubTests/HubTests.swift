import Foundation
import Testing

@testable import UIHub

/// 以本地样例覆盖和外部 Agent 一样的请求路径，不要求电脑安装系统镜像。
@MainActor
struct HubTests {
    @Test func isolatedInputAndLinkedNavigation() async throws {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        let api: any AgentGateway = hub
        let devices = await api.execute(HubCommand(action: .devices))
        #expect(devices.count == 3 && devices.allSatisfy { $0.simulated && $0.canInput })
        let tap = try JSONDecoder().decode(
            HubCommand.self,
            from: Data(
                #"{"action":"tap","target":"ios","deviceID":"demo-ios","from":{"x":0.5,"y":0.93}}"#.utf8))
        let result = await api.execute(tap)
        #expect(result.count == 1 && result[0].error == nil)
        #expect(hub.slots.map { $0.demo?.navigating } == [false, true, false])
        let swipe = HubCommand(action: .swipe, target: .android, from: .init(x: 0.4, y: 0.8), to: .init(x: 0.4, y: 0.3))
        _ = await api.execute(swipe)
        #expect(hub.slots.map { $0.demo?.page } == [1, 0, 0])
        _ = await api.execute(HubCommand(action: .inputText, target: .harmony, value: "杭州"))
        #expect(hub.slots.last?.demo?.note == "杭州")
        let opened = await api.execute(HubCommand(action: .openPage, value: DemoPage.routes[2]))
        #expect(opened.count == 3 && opened.allSatisfy { $0.error == nil })
        #expect(hub.slots.allSatisfy { $0.demo?.index == 2 && $0.demo?.navigating == false })
        await hub.shutdown()
    }

    @Test func preventsStaleAndBroadcastInput() async {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        let responses = await hub.execute(HubCommand(action: .tap, from: .init(x: 0.5, y: 0.94)))
        #expect(responses.allSatisfy { $0.error != nil })
        let stale = await hub.execute(
            HubCommand(action: .tap, target: .android, from: .init(x: 0.5, y: 0.94), deviceID: "old"))
        #expect(stale.first?.error != nil)
        #expect(hub.slots.allSatisfy { $0.demo?.navigating == false })
        await hub.shutdown()
    }

    @Test func repeatedCapturesKeepOnlyLatestSet() async throws {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        let before = MemorySample.read().footprint
        let cycles = Int(ProcessInfo.processInfo.environment["UIHUB_CYCLES"] ?? "") ?? 8
        for index in 0..<cycles {
            hub.comparing = false
            _ = await hub.execute(HubCommand(action: .openPage, value: DemoPage.routes[index % 3]))
            await hub.capture()
            if index % 4 == 3 {
                print("第 \(index+1) 轮", MemorySample.mb(MemorySample.read().footprint))
            }
            #expect(hub.comparing && hub.shots.count == 3)
            #expect(hub.shots.allSatisfy { $0.data.starts(with: [137, 80, 78, 71]) && $0.frame.size.width == 780 })
        }
        print(
            "演示模式连续 \(cycles) 轮截图，进程物理占用从 \(MemorySample.mb(before)) 到 \(MemorySample.mb(MemorySample.read().footprint))，当前缓存估算 \(MemorySample.mb(hub.bufferBytes))"
        )
        hub.slots[1].bind(nil)
        await hub.capture()
        #expect(hub.shots.map(\.id) == [.android, .harmony])
        #expect(hub.captureErrors[.ios] != nil)
        for slot in hub.slots { slot.bind(nil) }
        await hub.capture()
        #expect(hub.shots.isEmpty && !hub.comparing)
        await hub.shutdown()
    }

    @Test func exportKeepsOriginalBytesAndPreviousRun() async throws {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        await hub.capture()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try hub.saveSnapshots(in: root)
        let second = try hub.saveSnapshots(in: root)
        #expect(first != second)
        #expect(hub.shots.count == 3)
        for shot in hub.shots {
            let original = try Data(contentsOf: first.appendingPathComponent(shot.id.name + ".png"))
            #expect(original == shot.data)
            #expect(try Frame.decode(original, original: true).size == shot.frame.size)
        }
        await hub.shutdown()
    }

    @Test func memorySample() {
        let value = MemorySample.read()
        #expect(value.footprint > 0)
        #expect(value.total > 0 && value.active > 0 && value.active <= value.total)
    }
}

struct ProtocolTests {
    @Test func discoveryExcludesPhonesAndOfflineDevices() throws {
        let android = "List of devices attached\nemulator-5554 device model:Pixel_9\nemulator-5556 offline\n123456 device"
        let devices = try Device.parse(android, for: .android)
        #expect(devices.map(\.name) == ["Pixel 9"])
        let ios =
            #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-1":[{"name":"Phone","state":"Booted","udid":"A"},{"name":"Tablet","state":"Shutdown","udid":"B"}],"com.apple.CoreSimulator.SimRuntime.watchOS-11":[{"name":"Watch","state":"Booted","udid":"C"}]}}"#
        #expect(try Device.parse(ios, for: .ios).map(\.id) == ["A"])
        let hm = "USB123\n127.0.0.1:10001\n127.0.0.1:bad\n[Empty]"
        #expect(try Device.parse(hm, for: .harmony).map(\.id) == ["127.0.0.1:10001"])
    }

    @Test func routeAndCoordinateValidation() throws {
        for value in ["https://", "没有协议", "file:///etc", "javascript:alert(1)", "demo://a\nb"] {
            #expect(throws: HubError.self) { try HubCommand(action: .openPage, value: value).validLink() }
        }
        let route = "example://page?city=杭州&id=1"
        #expect(try HubCommand(action: .openPage, value: route).validLink() == route)
        #expect(DeviceTools.shellArgument("a'b&c") == "'a'\\''b&c'")
        let point = UnitPosition(x: 1, y: 0.5).pixels(in: CGSize(width: 390, height: 844))
        #expect(point.x == 389 && point.y == 422)
        #expect(throws: HubError.self) {
            try HubCommand(action: .tap, target: .ios, from: .init(x: -0.1, y: 0)).validInput()
        }
    }

    @Test func splitAndCoalescedMJPEG() {
        var decoder = JPEGBuffer()
        #expect(decoder.append(Data([13, 10, 255])) == nil)
        #expect(decoder.append(Data([216, 3, 255])) == nil)
        #expect(decoder.append(Data([217, 32])) == Data([255, 216, 3, 255, 217]))
        #expect(decoder.append(Data([255, 216, 1, 255, 217, 255, 216, 2, 255, 217])) == Data([255, 216, 2, 255, 217]))
    }

    @Test func harmonyHeaderAndMappingBounds() {
        // 44 字节头后是 2×3 像素，页尾填充不能算作画面内容。
        var words: [UInt32] = [0x5246_4d48, 1, 1, 0, 0, 0, 2, 3, 0, 0, 24, 1, 2, 3, 4, 5, 6, 0, 0]
        #expect(words.withUnsafeBytes { HarmonyFrames.dimensions($0)?.1 } == 3)
        words[1] = 0
        #expect(words.withUnsafeBytes { HarmonyFrames.dimensions($0) } == nil)
        words[1] = 1
        words[10] = 25
        #expect(words.withUnsafeBytes { HarmonyFrames.dimensions($0) } == nil)
        words[10] = 24
        words.removeLast(3)
        #expect(words.withUnsafeBytes { HarmonyFrames.dimensions($0) } == nil)
    }
}
