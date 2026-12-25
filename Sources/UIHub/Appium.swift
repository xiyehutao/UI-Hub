import Foundation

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

enum Input {
    case tap(UnitPosition)
    case swipe(UnitPosition, UnitPosition)
    case text(String)
}

/// 每个实例独占一个 WebDriver 会话，服务地址仅允许本机回环。
struct Appium {
    var port = 4723
    var client = URLSession.shared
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

    func connect(_ device: Device) async throws -> String {
        let caps: JSON = [
            "platformName": device.platform.name,
            "appium:automationName": device.platform == .ios ? "XCUITest" : "UiAutomator2",
            "appium:udid": device.id, "appium:noReset": true,
            "appium:newCommandTimeout": 300, "appium:mjpegServerPort": device.platform.streamPort,
        ]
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
        let size = try await viewport(id)
        guard (size.width > size.height) == (preview.width > preview.height) else {
            throw HubError("屏幕方向已变化，请等待画面更新")
        }
        func move(_ point: UnitPosition, duration: Int) -> JSON {
            let (x, y) = point.pixels(in: size)
            return ["type": "pointerMove", "duration": duration, "origin": "viewport", "x": x, "y": y]
        }
        let start: UnitPosition
        let travel: JSON
        switch input {
        case .tap(let p):
            start = p
            travel = ["type": "pause", "duration": 65]
        case .swipe(let from, let to):
            start = from
            travel = move(to, duration: 320)
        case .text: return
        }
        let steps: [JSON] = [
            move(start, duration: 0), ["type": "pointerDown", "button": 0],
            travel, ["type": "pointerUp", "button": 0],
        ]
        let finger: JSON = ["type": "pointer", "id": "touch", "parameters": ["pointerType": "touch"], "actions": steps]
        _ = try await request(path + "/actions", method: "POST", body: ["actions": [finger]])
    }
}
