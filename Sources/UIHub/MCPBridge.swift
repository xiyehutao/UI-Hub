import Darwin
import SwiftUI

/// 每次工具调用只占用一条本机连接。套接字位于当前用户的私有目录，退出或关闭开关时停止接收新操作。
@MainActor @Observable
final class MCPBridge {
    nonisolated static let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ui-hub/mcp")
    nonisolated static let path = directory.appendingPathComponent("hub.sock").path
    private var listener: DispatchSourceRead?
    var enabled: Bool { listener != nil }

    /// macOS 的 Unix 套接字路径有固定长度上限，超长时不能截断成另一个地址。
    private nonisolated static func openSocket(listen: Bool) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [UInt8(0)]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw HubError("MCP 套接字路径过长") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HubError("无法创建 MCP 套接字") }
        let size = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                listen ? Darwin.bind(fd, $0, size) : Darwin.connect(fd, $0, size)
            }
        }
        if result != 0 {
            let reason = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    /// 客户端半关闭写端表示请求已发完。截图可以跨多个数据块，读到 EOF 才算收到完整响应。
    private nonisolated static func channel(_ fd: Int32, timeout: Int) -> FileHandle {
        var interval = timeval(tv_sec: timeout, tv_usec: 0)
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, option, &interval, socklen_t(MemoryLayout.size(ofValue: interval)))
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    /// stdio 子进程不持有模拟器会话。桌面端关掉开关后，已启动的客户端也不能再操作设备。
    nonisolated static func invoke(_ params: MCPServer.JSON) throws -> MCPServer.JSON {
        guard let fd = try? openSocket(listen: false) else {
            throw HubError("请先打开 UI-Hub，在 MCP 面板允许本机连接")
        }
        let handle = channel(fd, timeout: 60)
        defer { try? handle.close() }
        try handle.write(contentsOf: JSONSerialization.data(withJSONObject: params))
        shutdown(fd, SHUT_WR)
        guard let data = try handle.readToEnd(), let reply = try JSONSerialization.jsonObject(with: data) as? MCPServer.JSON
        else { throw HubError("UI-Hub 连接中断，操作结果未知") }
        return reply
    }

    func start(hub: Hub) throws {
        guard !enabled else { return }
        let files = FileManager.default
        try files.createDirectory(at: Self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // 异常退出会留下套接字文件，不能覆盖其他实例正在使用的监听地址。
        if let attributes = try? files.attributesOfItem(atPath: Self.path) {
            guard attributes[.type] as? FileAttributeType == .typeSocket else { throw HubError("MCP 路径已被占用") }
            do {
                let live = try Self.openSocket(listen: false)
                close(live)
                throw HubError("已有 UI-Hub 实例开启 MCP")
            } catch POSIXError.ECONNREFUSED {
                try files.removeItem(atPath: Self.path)
            }
        }
        let fd = try Self.openSocket(listen: true)
        guard listen(fd, 8) == 0 else {
            close(fd)
            unlink(Self.path)
            throw HubError("无法启动本机 MCP 连接")
        }
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self, weak hub] in
            guard let self, let hub, self.enabled else { return }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            _ = fcntl(client, F_SETFL, 0)
            _ = fcntl(client, F_SETFD, FD_CLOEXEC)
            Task.detached {
                let handle = Self.channel(client, timeout: 8)
                defer { try? handle.close() }
                do {
                    guard let data = try handle.readToEnd(),
                          let params = try JSONSerialization.jsonObject(with: data) as? MCPServer.JSON,
                          await self.enabled else { return }
                    let reply = await MCPServer.call(params, hub: hub)
                    try handle.write(contentsOf: JSONSerialization.data(withJSONObject: reply, options: .withoutEscapingSlashes))
                } catch {
                    // 对端提前关闭时结束本次请求，避免重复执行已经发出的手势。
                    return
                }
            }
        }
        listener = source
        source.resume()
    }

    func stop() {
        guard let listener else { return }
        self.listener = nil
        listener.cancel()
        unlink(Self.path)
    }
}

/// 配置中的路径来自实际启动的程序。只复制到剪贴板，不改动任何客户端的设置。
struct MCPPanel: View {
    let hub: Hub
    @State private var copied = false
    @State private var error: String?
    private var executable: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("本机 MCP").font(.headline)
                Spacer()
                Toggle("允许连接", isOn: Binding(get: { hub.mcp.enabled }, set: { value in
                    error = nil
                    do {
                        if value { try hub.mcp.start(hub: hub) } else { hub.mcp.stop() }
                    } catch let failure { error = failure.localizedDescription }
                })).toggleStyle(.switch).controlSize(.small)
            }
            Text("开启后，当前 Mac 账户下的客户端可读取已选设备的截图、发送手势和文字、打开链接。退出 UI-Hub 后自动关闭。")
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("stdio 启动命令").font(.subheadline.bold())
            Text("\"\(executable)\" --mcp").font(.system(.caption, design: .monospaced))
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Button(copied ? "已复制 MCP 配置" : "复制 MCP 配置") {
                let config: [String: Any] = ["mcpServers": ["ui-hub": ["command": executable, "args": ["--mcp"]]]]
                guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return }
                NSPasteboard.general.clearContents()
                copied = NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }.padding(18).frame(width: 360)
    }
}
