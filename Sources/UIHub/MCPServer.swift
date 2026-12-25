import Foundation

/// MCP 只暴露单步操作。客户端根据截图决定下一步，Hub 不保存对话、目标或验收结论。
enum MCPTool: String, CaseIterable {
    case listDevices = "list_devices", screenshot, tap, swipe, longPress = "long_press", drag
    case inputText = "input_text", openURL = "open_url"

    typealias JSON = [String: Any]

    /// 坐标以设备画面左上角为原点。滑动方向描述手指的移动方向。
    private var description: String {
        switch self {
        case .listDevices: "列出当前窗口已选设备及其 deviceID、预览和输入状态。simulated 表示演示设备。"
        case .screenshot: "读取指定设备当前的 PNG 原图，画面包含可能敏感的页面内容。"
        case .tap: "点击一次。x 从左到右、y 从上到下，范围均为 0 到 1。"
        case .longPress: "在指定位置长按后松开。坐标相对整张截图，左上为 (0,0)，右下为 (1,1)。"
        case .swipe: "在屏幕中央沿指定方向滑动半屏。方向指手指移动方向。"
        case .drag: "按住起点后拖到终点再松开。from 和 to 都使用相对坐标，左上为 (0,0)，右下为 (1,1)。"
        case .inputText: "向当前焦点输入文字。先点选输入框。"
        case .openURL: "向指定设备发送一次打开网页或应用深链的请求。"
        }
    }

    private var properties: JSON {
        if self == .listDevices { return [:] }
        let coordinate: JSON = ["type": "number", "minimum": 0, "maximum": 1]
        let point: JSON = ["type": "object", "properties": ["x": coordinate, "y": coordinate],
                           "required": ["x", "y"], "additionalProperties": false]
        let text: JSON = ["type": "string", "minLength": 1]
        var fields: JSON = ["deviceID": ["type": "string", "minLength": 1, "description": "list_devices 返回的设备 ID"]]
        switch self {
        case .tap, .longPress: fields["x"] = coordinate; fields["y"] = coordinate
        case .drag: fields["from"] = point; fields["to"] = point
        case .swipe: fields["direction"] = ["type": "string", "enum": Direction.allCases.map(\.rawValue)]
        case .inputText: fields["text"] = text
        case .openURL: fields["url"] = text
        case .screenshot, .listDevices: break
        }
        return fields
    }

    var definition: JSON {
        let fields = properties
        let schema: JSON = ["type": "object", "properties": fields, "required": fields.keys.sorted(),
                            "additionalProperties": false]
        return ["name": rawValue, "description": description, "inputSchema": schema,
                "annotations": ["readOnlyHint": self == .listDevices || self == .screenshot]]
    }

    enum Direction: String, CaseIterable {
        case up, down, left, right

        var start: UnitPosition {
            switch self {
            case .up: UnitPosition(x: 0.5, y: 0.75)
            case .down: UnitPosition(x: 0.5, y: 0.25)
            case .left: UnitPosition(x: 0.75, y: 0.5)
            case .right: UnitPosition(x: 0.25, y: 0.5)
            }
        }
    }

    /// 设备 ID 必须来自当前窗口。解析后仍交给 Hub 检查绑定，避免换机时把操作发到另一台设备。
    func command(_ args: JSON, devices: [Device]) throws -> HubCommand {
        guard Set(args.keys) == Set(properties.keys) else {
            throw HubError("参数应为 \(properties.keys.sorted().joined(separator: ", "))")
        }
        if self == .listDevices { return HubCommand(action: .devices) }
        guard let id = args["deviceID"] as? String, let device = devices.first(where: { $0.id == id }) else {
            throw HubError("设备未连接或已切换，请重新调用 list_devices")
        }
        func point(_ value: JSON) throws -> UnitPosition {
            func coordinate(_ key: String) throws -> Double {
                guard let n = value[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                      (0...1).contains(n.doubleValue) else { throw HubError("坐标 \(key) 必须是 0 到 1 之间的数字") }
                return n.doubleValue
            }
            return try UnitPosition(x: coordinate("x"), y: coordinate("y"))
        }
        func command(_ action: HubCommand.Action, _ from: UnitPosition? = nil, _ to: UnitPosition? = nil, value: String? = nil) -> HubCommand {
            HubCommand(action: action, target: device.platform, value: value, from: from, to: to, deviceID: id)
        }
        switch self {
        case .tap, .longPress:
            return try command(self == .tap ? .tap : .longPress, point(args))
        case .drag:
            guard let a = args["from"] as? JSON, let b = args["to"] as? JSON, a.count == 2, b.count == 2 else {
                throw HubError("拖拽需要起点和终点")
            }
            return try command(.drag, point(a), point(b))
        case .swipe:
            guard let name = args["direction"] as? String, let direction = Direction(rawValue: name) else {
                throw HubError("滑动方向可选 up、down、left、right")
            }
            let start = direction.start
            return command(.swipe, start, UnitPosition(x: 1 - start.x, y: 1 - start.y))
        case .inputText: return command(.inputText, value: args["text"] as? String)
        case .openURL: return command(.openPage, value: args["url"] as? String)
        case .screenshot: return command(.screenshot)
        case .listDevices: return HubCommand(action: .devices)
        }
    }
}

/// 兼容标准 stdio 客户端。握手和工具发现不要求窗口已打开，只有执行工具时才连接桌面端。
enum MCPServer {
    typealias JSON = [String: Any]
    private static let versions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static func failure(_ message: String) -> JSON {
        ["isError": true, "content": [["type": "text", "text": message]]]
    }

    /// 只在主线程取得设备和分派操作，原图编码和进程通信在后台完成。
    static func call(_ params: JSON, hub: Hub) async -> JSON {
        do {
            guard let name = params["name"] as? String, let tool = MCPTool(rawValue: name),
                  let args = (params["arguments"] ?? JSON()) as? JSON else { throw HubError("工具名或参数无效") }
            let command = try await MainActor.run { try tool.command(args, devices: hub.slots.compactMap { $0.device }) }
            let replies = await hub.execute(command)
            if let error = replies.first?.error { throw HubError(error) }
            let rows: [JSON] = replies.compactMap { reply in
                guard let device = reply.device else { return nil }
                return ["deviceID": device.id, "name": device.name, "platform": device.platform.name,
                        "simulated": reply.simulated, "canInput": reply.canInput, "preview": reply.preview]
            }
            let metadata = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
            var content: [JSON] = [["type": "text", "text": String(decoding: metadata, as: UTF8.self)]]
            if let png = replies.first?.png {
                content.append(["type": "image", "mimeType": "image/png", "data": png.base64EncodedString()])
            }
            return ["content": content]
        } catch {
            return failure(error.localizedDescription)
        }
    }

    /// 一行是一条 JSON-RPC 消息。通知没有响应，执行失败按 MCP 工具错误返回，客户端可读取原始原因。
    static func handle(_ line: Data, invoke: (JSON) throws -> JSON) -> JSON? {
        var id: Any = NSNull()
        func error(_ code: Int, _ message: String) -> JSON {
            ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
        }
        let object: Any
        do { object = try JSONSerialization.jsonObject(with: line, options: .fragmentsAllowed) }
        catch { return ["jsonrpc": "2.0", "id": id, "error": ["code": -32700, "message": "Invalid JSON"]] }
        guard let request = object as? JSON, request["jsonrpc"] as? String == "2.0",
              let method = request["method"] as? String else { return error(-32600, "Invalid Request") }
        guard let requestID = request["id"] else { return nil }
        id = requestID
        guard let params = (request["params"] ?? JSON()) as? JSON else { return error(-32602, "Invalid params") }
        let result: JSON
        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? ""
            result = ["protocolVersion": versions.contains(version) ? version : versions[0],
                      "capabilities": ["tools": JSON()], "serverInfo": ["name": "ui-hub", "version": "0.1.0"]]
        case "ping": result = [:]
        case "tools/list": result = ["tools": MCPTool.allCases.map(\.definition)]
        case "tools/call":
            guard let name = params["name"] as? String, MCPTool(rawValue: name) != nil else {
                return error(-32602, "Unknown tool")
            }
            do { result = try invoke(params) } catch { result = failure(error.localizedDescription) }
        default: return error(-32601, "Method not found")
        }
        return ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func run() {
        while let line = readLine() {
            autoreleasepool {
                guard let response = handle(Data(line.utf8), invoke: MCPBridge.invoke),
                      var data = try? JSONSerialization.data(withJSONObject: response, options: .withoutEscapingSlashes) else { return }
                data.append(10)
                FileHandle.standardOutput.write(data)
            }
        }
    }
}
