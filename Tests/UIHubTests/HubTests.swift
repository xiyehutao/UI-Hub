import Foundation
import Testing

@testable import UIHub

/// 以本地样例覆盖和MCP 一样的请求路径，不要求电脑安装系统镜像。
@MainActor
struct HubTests {
    @Test func isolatedInputAndLinkedNavigation() async throws {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        let devices = await hub.execute(HubCommand(action: .devices))
        #expect(devices.count == 3 && devices.allSatisfy { $0.simulated && $0.canInput })
        let tap = try JSONDecoder().decode(
            HubCommand.self,
            from: Data(
                #"{"action":"tap","target":"ios","deviceID":"demo-ios","from":{"x":0.5,"y":0.93}}"#.utf8))
        let result = await hub.execute(tap)
        #expect(result.count == 1 && result[0].error == nil)
        #expect(hub.slots.map { $0.demo?.navigating } == [false, true, false])
        let swipe = HubCommand(action: .swipe, target: .android, from: .init(x: 0.4, y: 0.8), to: .init(x: 0.4, y: 0.3))
        _ = await hub.execute(swipe)
        #expect(hub.slots.map { $0.demo?.page } == [1, 0, 0])
        _ = await hub.execute(HubCommand(action: .inputText, target: .harmony, value: "杭州"))
        #expect(hub.slots.last?.demo?.note == "杭州")
        let opened = await hub.execute(HubCommand(action: .openPage, value: DemoPage.routes[2]))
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
        let hm = "USB123\n127.0.0.1:10001\n127.0.0.1:bad\n[Empty]"
        #expect(try Device.parse(hm, for: .harmony).map(\.id) == ["127.0.0.1:10001"])
    }

    /// 有多台已关机的设备时，仍应能直接连上唯一运行的 iPhone。
    @Test func simulatorSelectionRespectsBootState() throws {
        let list = """
            {"devices":{
              "com.apple.CoreSimulator.SimRuntime.iOS-27-1":[
                {"name":"iPhone","state":"Booted","udid":"A","isAvailable":true},
                {"name":"iPad","state":"Shutdown","udid":"B","isAvailable":true},
                {"name":"Unavailable","state":"Shutdown","udid":"C","isAvailable":false},
                {"name":"Starting","state":"Booting","udid":"D","isAvailable":true}
              ],
              "com.apple.CoreSimulator.SimRuntime.watchOS-11":[{"name":"Watch","state":"Booted","udid":"E"}]
            }}
            """
        let devices = try Device.parse(list, for: .ios)
        #expect(devices.map(\.id) == ["A", "B"])
        #expect(devices.map(\.name) == ["iPhone · iOS 27.1", "iPad · iOS 27.1"])
        #expect(devices.map(\.needsBoot) == [false, true])
        #expect(Device.onlyRunning(in: devices)?.id == "A")
        #expect(Device.onlyRunning(in: devices.filter(\.needsBoot)) == nil)
        let third = Device(platform: .ios, id: "F", name: "iPhone")
        #expect(Device.onlyRunning(in: devices + [third]) == nil)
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

/// 与外部客户端一样通过设备 ID 选择目标，测试不需要安装模型或启动模拟器。
@MainActor
struct MCPTests {
    @Test func handshakeAndDiscovery() throws {
        func request(_ json: String) -> MCPServer.JSON? {
            MCPServer.handle(Data(json.utf8)) { _ in Issue.record("握手不应连接设备"); return [:] }
        }
        let hello = request(#"{"jsonrpc":"2.0","method":"initialize","id":"init","params":{"protocolVersion":"2025-06-18"}}"#)
        #expect(hello?["id"] as? String == "init")
        #expect((hello?["result"] as? MCPServer.JSON)?["protocolVersion"] as? String == "2025-06-18")
        #expect(request(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        let list = request(#"{"jsonrpc":"2.0","method":"tools/list","id":2}"#)?["result"] as? MCPServer.JSON
        let tools = try #require(list?["tools"] as? [MCPServer.JSON])
        #expect(Set(tools.compactMap { $0["name"] as? String }) ==
            ["list_devices", "screenshot", "tap", "long_press", "drag", "swipe", "open_url", "input_text"])
        #expect(request(#"{"jsonrpc":"2.0","method":"tools/call","id":3,"params":{"name":"shell"}}"#)?["error"] != nil)
        #expect(request("bad json")?["error"] != nil)
    }

    /// 同一套坐标和手势应能发到任意一栏。返回的图像是可解码的 PNG，不包含自动生成的判定。
    @Test func atomicActions() async throws {
        let hub = Hub()
        hub.configure(samples: true, selection: [:])
        func call(_ name: String, _ args: MCPServer.JSON) async -> MCPServer.JSON {
            await MCPServer.call(["name": name, "arguments": args], hub: hub)
        }
        let result = await call("list_devices", [:])
        let rows = try #require((result["content"] as? [MCPServer.JSON])?.first?["text"] as? String)
        let devices = try #require(JSONSerialization.jsonObject(with: Data(rows.utf8)) as? [MCPServer.JSON])
        #expect(devices.count == 3)
        for row in devices {
            let id = try #require(row["deviceID"] as? String)
            for (name, args) in [
                ("open_url", ["url": DemoPage.routes[0]]), ("tap", ["x": 0.5, "y": 0.94]),
                ("long_press", ["x": 0.9, "y": 0.1]), ("swipe", ["direction": "up"]),
                ("drag", ["from": ["x": 0.2, "y": 0.2], "to": ["x": 0.7, "y": 0.7]]),
                ("input_text", ["text": "跨端测试"]),
            ] as [(String, MCPServer.JSON)] {
                let response = await call(name, args.merging(["deviceID": id]) { _, new in new })
                #expect(response["isError"] == nil)
            }
        }
        #expect(hub.slots.allSatisfy { $0.demo?.navigating == true && $0.demo?.note == "跨端测试" })
        let shot = await call("screenshot", ["deviceID": "demo-android"])
        let image = try #require((shot["content"] as? [MCPServer.JSON])?.last)
        #expect(image["mimeType"] as? String == "image/png")
        let png = try #require(Data(base64Encoded: image["data"] as? String ?? ""))
        #expect(try Frame.decode(png).size.width > 0)
        for invalid in [
            ["deviceID": "old", "x": 0, "y": 0], ["x": 0.1, "y": 0.1],
            ["deviceID": "demo-ios", "x": false, "y": 0.1], ["deviceID": "demo-ios", "x": 2, "y": 0],
            ["deviceID": "demo-ios", "x": 0, "y": 0, "target": "android"],
        ] as [MCPServer.JSON] {
            let error = await call("tap", invalid)
            #expect(error["isError"] as? Bool == true)
        }
        await hub.shutdown()
    }

    @Test func directionalSwipes() throws {
        let phone = DemoPage.device(.harmony)
        for (name, x, y) in [("left", 0.75, 0.5), ("right", 0.25, 0.5), ("up", 0.5, 0.75), ("down", 0.5, 0.25)] {
            let cmd = try MCPTool.swipe.command(["deviceID": phone.id, "direction": name], devices: [phone])
            #expect(cmd.from == UnitPosition(x: x, y: y))
            #expect(cmd.to == UnitPosition(x: 1 - x, y: 1 - y))
        }
    }
}
