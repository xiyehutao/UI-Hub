import SwiftUI
import UniformTypeIdentifiers

/// 安装包类型由目标平台决定。链接只用路径判断格式，查询参数原样交给下载服务。
extension Platform {
    var packageTypes: [String] {
        switch self {
        case .android: ["apk"]
        case .ios: ["app", "zip"]
        case .harmony: ["hap"]
        }
    }

    var linkType: String { self == .ios ? "zip" : packageTypes[0] }

    func packageLink(_ text: String) throws -> URL {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
            ["https", "http"].contains(scheme), url.host?.isEmpty == false, url.user == nil, url.password == nil
        else { throw HubError("请输入完整的 HTTP 或 HTTPS 下载链接。") }
        if self == .ios && url.pathExtension.lowercased() == "ipa" {
            throw HubError("Ad Hoc 和 TestFlight 包只能在真机上运行。请提供为 iOS Simulator 编译的 .app 压缩包。")
        }
        guard url.pathExtension.lowercased() == linkType else {
            throw HubError("请粘贴 .\(linkType) 安装包的直链。")
        }
        return url
    }
}

/// Taro 列表将构建记录放在页面里的 JSON 数据块中。只读取数据，不执行页面脚本或扫码跳转。
struct TestBuild {
    let label: String
    let url: URL

    static func parse(_ data: Data, for platform: Platform) throws -> [TestBuild] {
        struct History: Decodable {
            struct Row: Decodable {
                let version, builtAt, apkUrl, zipUrl, hapUrl: String?
            }
            let platforms: [String: [Row]]
        }
        let html = String(decoding: data, as: UTF8.self)
        let error = HubError("未找到 Taro 测试包列表，请检查页面地址或登录状态。")
        guard let start = html.range(of: #"id="install-list-history">"#)?.upperBound,
            let end = html[start...].range(of: "</script>")?.lowerBound,
            let history = try? JSONDecoder().decode(History.self, from: Data(html[start..<end].utf8))
        else { throw error }
        let key = platform == .harmony ? "Harmony" : platform.name
        let builds = (history.platforms[key] ?? []).sorted { ($0.builtAt ?? "") > ($1.builtAt ?? "") }
        // iOS 列表同时有真机 IPA 和模拟器 ZIP，只列出当前平台可以交给安装器的文件。
        return builds.compactMap { item in
            let link =
                switch platform {
                case .ios: item.zipUrl
                case .harmony: item.hapUrl
                case .android: item.apkUrl
                }
            guard let link, let url = try? platform.packageLink(link) else { return nil }
            let label = [item.version, item.builtAt].compactMap { $0 }.joined(separator: "  ·  ")
            return TestBuild(label: label.isEmpty ? url.lastPathComponent : label, url: url)
        }
    }
}

/// 安装期间固定目标设备。下载期间可以取消，交给系统安装器后等待它返回结果。
@MainActor @Observable
final class AppInstallation {
    enum Phase { case choosing, downloading, unpacking, installing, done }
    var phase = Phase.choosing
    private(set) var transfer: URLSessionDownloadTask?
    var error: String?

    func install(_ source: URL, on slot: DeviceSlot, target: Device, client: URLSession = .shared) async throws {
        guard slot.device == target, slot.demo == nil, !slot.busy, slot.source != .booting, slot.source != .lost else {
            throw HubError("请连接可用的 \(target.platform.name) 模拟器后重试。")
        }
        let revision = slot.revision
        slot.busy = true
        defer { if slot.revision == revision { slot.busy = false } }
        error = nil
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }

        var package = source
        if !source.isFileURL {
            let remote = try target.platform.packageLink(source.absoluteString)
            phase = .downloading
            package = work.appendingPathComponent("package." + target.platform.linkType)
            try await download(remote, to: package, client: client)
        }
        try Task.checkCancellation()
        if target.platform == .ios, package.pathExtension.lowercased() == "zip" {
            phase = .unpacking
            package = try await slot.tools.unpackSimulatorApp(package, into: work)
        }
        try Task.checkCancellation()
        guard slot.revision == revision, slot.device == target else { throw HubError("设备已切换，已取消安装。") }
        phase = .installing
        try await slot.tools.install(package, on: target)
        phase = .done
    }

    /// URLSession 将数据直接写入磁盘。回调结束后系统会移除临时文件，所以必须先移到工作目录。
    private func download(_ remote: URL, to file: URL, client: URLSession) async throws {
        var request = URLRequest(url: remote, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpShouldHandleCookies = false
        defer { transfer = nil }
        try await withCheckedThrowingContinuation { (reply: CheckedContinuation<Void, Error>) in
            let task = client.downloadTask(with: request) { temp, response, error in
                reply.resume(
                    with: Result {
                        if let error { throw error }
                        guard let temp, let http = response as? HTTPURLResponse else { throw HubError("未收到安装包。") }
                        guard http.statusCode == 200 else {
                            throw HubError("下载失败，HTTP \(http.statusCode)。请检查访问权限和链接有效期。")
                        }
                        // 部分内网链接过期时会用 200 返回登录页，不能把它交给设备安装。
                        let input = try FileHandle(forReadingFrom: temp)
                        defer { try? input.close() }
                        guard try input.read(upToCount: 4) == Data([0x50, 0x4b, 0x03, 0x04]) else {
                            throw HubError("下载内容不是安装包，请确认链接可直接下载且无需登录。")
                        }
                        try FileManager.default.moveItem(at: temp, to: file)
                    })
            }
            transfer = task
            task.resume()
        }
    }
}

/// 每个设备栏独立打开安装面板，链接和本地路径不会写入偏好设置。
struct InstallPanel: View {
    let slot: DeviceSlot
    let target: Device
    @State private var job = AppInstallation()
    private enum Source { case local, link, catalog }
    @State private var source = Source.local
    @State private var builds: [TestBuild] = []
    @State private var choice: URL?
    private var remote: Bool { source != .local }
    private var needsList: Bool { source == .catalog && builds.isEmpty }
    @State private var link = ""
    @State private var file: URL?
    @State private var task: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var platform: Platform { target.platform }
    private var running: Bool { task != nil }
    private var format: String {
        switch platform {
        case .android: "Android 安装包（.apk）"
        case .harmony: "HarmonyOS 安装包（.hap）"
        case .ios: remote ? "ZIP 根目录需包含一个模拟器主应用，自动忽略 App Clip" : "模拟器 .app 或含该应用的 .zip，不支持真机 IPA"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("安装 App").font(.title2.bold())
            DeviceHeading(platform: platform, name: target.name)
            Text(target.id).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                .padding(.top, -12).padding(.leading, 44)
            Divider()
            if job.phase == .done {
                Label("安装成功", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                Text("已安装到 \(target.name)，未自动启动应用。").foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Group {
                    Picker("安装来源", selection: $source) {
                        Text("本地文件").tag(Source.local)
                        Text("下载链接").tag(Source.link)
                        Text("Taro 列表").tag(Source.catalog)
                    }.pickerStyle(.segmented).labelsHidden()
                    if remote {
                        TextField(source == .catalog ? "粘贴 Taro 测试包列表网址" : "粘贴 .\(platform.linkType) 下载链接", text: $link)
                            .textFieldStyle(.roundedBorder)
                        if source == .catalog && !builds.isEmpty {
                            Picker("构建版本", selection: $choice) {
                                Text("请选择构建版本").tag(URL?.none)
                                ForEach(builds, id: \.url) { Text($0.label).tag(Optional($0.url)) }
                            }
                            if let choice {
                                Text(choice.absoluteString).font(.caption.monospaced()).textSelection(.enabled).lineLimit(4)
                            }
                        }
                    } else {
                        HStack {
                            Text(file?.lastPathComponent ?? "未选择安装包").lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(file == nil ? Color.secondary : Color.primary)
                            Spacer()
                            Button("选择文件…", action: chooseFile)
                        }.frame(height: 26)
                    }
                }.disabled(running)
                Text(format).font(.callout).foregroundStyle(.secondary)
                if remote
                    && (choice?.absoluteString ?? link).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        .hasPrefix("http://")
                {
                    Label("HTTP 链接未加密，请确认来源可信。", systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                }
                if running { progress }
                if let error = job.error {
                    Text(error).foregroundStyle(.red).font(.callout).lineLimit(6).textSelection(.enabled)
                }
                HStack {
                    Button(job.phase == .downloading ? "取消下载" : "取消") {
                        if let task {
                            task.cancel()
                            job.transfer?.cancel()
                        } else {
                            dismiss()
                        }
                    }.keyboardShortcut(.cancelAction).disabled(running && job.phase != .downloading)
                    Spacer()
                    Button(needsList ? "读取列表" : remote ? "下载并安装" : "安装") { install() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(
                            running || (source == .catalog && !needsList && choice == nil)
                                || (remote ? link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : file == nil))
                }
            }
        }
        .onChange(of: source) {
            link = ""
            choice = nil
            builds = []
            job.error = nil
        }
        .onChange(of: link) {
            choice = nil
            builds = []
            job.error = nil
        }
        .interactiveDismissDisabled(running)
        .padding(24).frame(width: 478)
    }

    @ViewBuilder private var progress: some View {
        if needsList {
            ProgressView("正在读取测试包列表…").progressViewStyle(.linear)
        } else if let download = job.transfer {
            // 只在面板可见时读取任务进度，避免每个网络分块都触发 SwiftUI 重绘。
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let received = download.countOfBytesReceived
                let expected = download.countOfBytesExpectedToReceive
                let size = ByteCountFormatter.string(fromByteCount: received, countStyle: .file)
                if expected > 0 {
                    let fraction = min(1, Double(received) / Double(expected))
                    ProgressView(value: fraction) { Text("正在下载 · \(size) · \(Int(fraction * 100))%") }
                } else {
                    ProgressView(received > 0 ? "正在下载 · \(size)" : "正在连接下载服务…").progressViewStyle(.linear)
                }
            }
        } else {
            ProgressView(job.phase == .unpacking ? "正在解压…" : "正在安装到 \(target.name)…").progressViewStyle(.linear)
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = platform.packageTypes.compactMap { UTType(filenameExtension: $0) }
        panel.treatsFilePackagesAsDirectories = false
        panel.prompt = "选择安装包"
        if panel.runModal() == .OK {
            file = panel.url
            job.error = nil
        }
    }

    /// 列表读取和安装分两步，选定版本后才能下载。地址只在当前面板有效。
    private func loadCatalog() async throws {
        guard let url = URL(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.scheme == "https", url.host != nil, url.user == nil, url.password == nil
        else { throw HubError("请输入 HTTPS 测试包列表地址。") }
        job.error = nil
        job.phase = .downloading
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.httpShouldHandleCookies = false
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HubError("读取列表失败，请检查内网连接和访问权限。") }
        builds = try TestBuild.parse(data, for: platform)
        guard !builds.isEmpty else { throw HubError("列表中没有可用的 .\(platform.linkType) 文件。") }
        job.phase = .choosing
    }

    private func install() {
        guard !running else { return }
        task = Task {
            defer { task = nil }
            do {
                if needsList {
                    try await loadCatalog()
                    return
                }
                let package = try source == .catalog ? choice : remote ? platform.packageLink(link) : file
                guard let package else { return }
                try await job.install(package, on: slot, target: target)
            } catch {
                job.phase = .choosing
                job.error = Task.isCancelled ? "下载已取消。" : error.localizedDescription
            }
        }
    }
}
