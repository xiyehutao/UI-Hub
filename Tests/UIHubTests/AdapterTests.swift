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
        case ("POST", "/session"):
            let caps = (body?["capabilities"] as? Object)?["alwaysMatch"] as? Object
            let ios = caps?["platformName"] as? String == "iOS"
            if caps?["appium:udid"] as? String != "fixture" || caps?["appium:mjpegServerPort"] as? Int != (ios ? 9102 : 9101)
                || caps?["appium:automationName"] as? String != (ios ? "XCUITest" : "UiAutomator2")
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
            if steps.count != 4 || steps.first?["x"] as? Int != 195 || steps.first?["y"] as? Int != 422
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
            try await api.input(.text("中文测试"), session: session, preview: preview)
            await api.close(session)
        }
        await #expect(throws: HubError.self) { try await api.viewport("invalid") }
    }

    /// 临时命令只记录参数。三个适配器使用真实 Process 管道，不接触本机设备。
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
              *"exec-out screencap"*) printf 'android' ;;
              *"simctl io"*) printf 'ios' > "$6" ;;
              *"file recv"*) printf 'harmony' > "$6" ;;
              *"uitest screenCap"*) print -r -- 'ScreenCap saved' ;;
              *"failure"*) print -r -- '[Fail]device not found' ;;
            esac
            """#
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let tools = DeviceTools(env: ["UIHUB_ADB": tool.path, "UIHUB_HDC": tool.path, "CALLS": log.path], xcrun: tool.path)
        let route = "example://detail?page=42&mode=edit"
        for platform in Platform.allCases {
            let device = Device(platform: platform, id: platform.rawValue + "-1", name: "test")
            try await tools.open(route, on: device)
            let bytes = try await tools.screenshot(device)
            #expect(String(decoding: bytes, as: UTF8.self) == platform.rawValue)
        }
        let calls = try String(contentsOf: log, encoding: .utf8)
        #expect(calls.contains("-s android-1 shell am start -W -a android.intent.action.VIEW -d '\(route)'"))
        #expect(calls.contains("simctl openurl ios-1 \(route)"))
        #expect(calls.contains("-t harmony-1 shell aa start -A ohos.want.action.viewData -U '\(route)'"))
        #expect(calls.contains("-t harmony-1 shell uitest screenCap"))
        await #expect(throws: HubError.self) { try await tools.run(.harmony, ["failure"]) }
    }
}
