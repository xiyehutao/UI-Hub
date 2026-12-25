import SwiftUI

/// MCP 客户端只启动标准输入输出服务，复用已打开的桌面窗口和设备会话。
@main
enum UIHubEntry {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--mcp" {
            MCPServer.run()
        } else {
            UIHubApp.main()
        }
    }
}

struct UIHubApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var hub = Hub()

    var body: some Scene {
        Window("UI-Hub", id: "workspace") {
            Workspace(hub: hub)
                .onAppear {
                    delegate.hub = hub
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
                .task { await hub.start() }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in
                    hub.minimized = true
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
                    hub.minimized = false
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 844)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}

/// 退出前先归还会话，再关闭本次启动的 Appium。开发者自己启动的服务继续运行。
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var hub: Hub?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let hub else { return .terminateNow }
        Task {
            await hub.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct Workspace: View {
    @Bindable var hub: Hub
    @State private var choosing = false
    @State private var showMCP = false
    @State private var overlay = false
    @State private var zoom = 1.0
    @State private var offset = CGSize.zero
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if hub.comparing { comparisonBar } else { addressBar }
            Divider()
            ZStack {
                Color(rgb: scheme == .dark ? 0x191b21 : 0xf2f4f8)
                if hub.comparing {
                    Comparison(hub: hub, overlay: overlay && hub.shots.count > 1, zoom: zoom, offset: $offset)
                } else {
                    HStack(spacing: 16) {
                        ForEach(hub.slots) { slot in
                            DevicePanel(hub: hub, slot: slot) { choosing = true }
                        }
                    }.padding(18)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Image(systemName: hub.comparing ? "viewfinder" : "cursorarrow.click")
                Text(hub.comparing ? "拖动平移 · 双击复位" : "点击 · 滑动 · 长按后拖拽")
                if hub.demo {
                    Text("·").foregroundStyle(.tertiary)
                    Text("本地演示，不连接真实设备")
                }
                Spacer()
                MemoryPanel(hub: hub)
            }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 21).frame(height: 34)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .frame(minWidth: 976, minHeight: 668)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: $choosing) { DevicePicker(hub: hub) }
        .onChange(of: hub.shotTime) {
            zoom = 1
            offset = .zero
            overlay = false
        }
        .alert("UI-Hub", isPresented: Binding(get: { hub.banner != nil }, set: { if !$0 { hub.banner = nil } })) {
            Button("好") { hub.banner = nil }
        } message: {
            Text(hub.banner ?? "")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "rectangle.split.3x1.fill")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 29, height: 29).background(Color.indigo.gradient, in: RoundedRectangle(cornerRadius: 8))
                Text("UI-Hub").font(.system(size: 18, weight: .bold))
                if hub.demo {
                    Text("演示").font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(.orange.opacity(0.12), in: Capsule())
                }
            }
            Button { showMCP.toggle() } label: {
                Label("MCP", systemImage: "point.3.connected.trianglepath.dotted")
                    .foregroundStyle(hub.mcp.enabled ? Color.indigo : Color.primary)
            }.buttonStyle(ActionStyle()).help("管理本机 MCP 连接")
                .popover(isPresented: $showMCP) { MCPPanel(hub: hub) }
            Spacer()
            Button {
                choosing = true
            } label: {
                Label("连接设备", systemImage: "cable.connector")
            }.buttonStyle(ActionStyle()).disabled(hub.capturing || hub.scanning)
            Button {
                Task { await hub.capture() }
            } label: {
                Label(hub.capturing ? "正在截图" : hub.comparing ? "重新截图" : "截取三端", systemImage: "camera.viewfinder")
            }.buttonStyle(ActionStyle(primary: true))
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled(hub.capturing || !hub.slots.contains(where: { $0.device != nil }))
        }
        .overlay {
            HStack(spacing: 3) {
                tab(false, "实时调试", "rectangle.3.group")
                tab(true, "截图对比", "square.on.square")
            }.padding(3).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
        }
        .padding(.leading, 84).padding(.trailing, 20).frame(height: 64)
    }

    private func tab(_ compare: Bool, _ label: String, _ icon: String) -> some View {
        let active = hub.comparing == compare
        return Button {
            if compare && hub.shots.isEmpty { Task { await hub.capture() } } else { hub.comparing = compare }
        } label: {
            Label(label, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .frame(width: 112, height: 29)
                .background(active ? Color(nsColor: .controlBackgroundColor) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(hub.capturing)
    }

    private var addressBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "link").foregroundStyle(.secondary)
                TextField("输入 App 深链或 https:// 页面地址", text: $hub.route)
                    .font(.system(size: 13, design: .monospaced)).textFieldStyle(.plain)
                    .onSubmit(openLink)
                if !hub.route.isEmpty {
                    Button {
                        hub.route = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("清空地址")
                }
                if hub.demo {
                    Divider().frame(height: 16)
                    Menu("示例页面") {
                        ForEach(DemoPage.routes.indices, id: \.self) { index in
                            Button(DemoPage.names[index]) { hub.route = DemoPage.routes[index] }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }
            .padding(.horizontal, 12).frame(height: 35)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.10)))
            Button(action: openLink) {
                Label("联动打开", systemImage: "arrow.up.forward.app")
            }.buttonStyle(ActionStyle()).disabled(hub.route.isEmpty || hub.capturing)
                .keyboardShortcut(.return, modifiers: .command)
        }.padding(.horizontal, 20).frame(height: 59)
    }

    private func openLink() {
        guard !hub.capturing else { return }
        let request = HubCommand(action: .openPage, value: hub.route)
        do {
            _ = try request.validLink()
            hub.send(request)
        } catch { hub.banner = error.localizedDescription }
    }

    private var comparisonBar: some View {
        HStack(spacing: 16) {
            Label(hub.shotTime.formatted(date: .omitted, time: .standard), systemImage: "clock")
                .monospacedDigit().foregroundStyle(.secondary)
            Picker("对比方式", selection: $overlay) {
                Text("并排").tag(false)
                Text("叠加").tag(true)
            }.pickerStyle(.segmented).labelsHidden().frame(width: 142).disabled(hub.shots.count < 2)
            Spacer()
            Image(systemName: "magnifyingglass")
            Slider(value: $zoom, in: 1...4, step: 0.1).frame(width: 130)
            Button("\(Int((zoom * 100).rounded()))%") {
                zoom = 1
                offset = .zero
            }
            .buttonStyle(.plain).monospacedDigit().frame(width: 48)
            Button {
                hub.export()
            } label: {
                Label("导出原图", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(ActionStyle())
        }.padding(.horizontal, 20).frame(height: 59)
    }
}

struct ActionStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).padding(.horizontal, 14).frame(height: 34)
            .foregroundStyle(primary ? Color.white : .primary)
            .background(primary ? Color.indigo : Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.primary.opacity(0.09)))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.62 : 1)
            .contentShape(Rectangle())
    }
}

/// 设备列表刷新不打断已选设备，点击应用时才变更绑定。
private struct DevicePicker: View {
    let hub: Hub
    @State private var selected: [Platform: String] = [:]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("连接模拟器").font(.title2.bold())
                Spacer()
                if hub.scanning { ProgressView().controlSize(.small) }
                Button("刷新列表", systemImage: "arrow.clockwise") { Task { await refresh() } }.disabled(hub.scanning)
            }
            Text("选中已关机的 iOS 模拟器后，点「应用连接」即可开机。Android 和鸿蒙需先在本机启动，鸿蒙实时预览还需开启 -streamOutput。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(Platform.allCases) { platform in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(platform.name).fontWeight(.medium).frame(width: 110, alignment: .leading)
                        Picker(
                            platform.name,
                            selection: Binding(get: { selected[platform] ?? "" }, set: { selected[platform] = $0 })
                        ) {
                            Text("不连接").tag("")
                            ForEach(hub.available[platform] ?? []) { device in
                                if platform == .ios {
                                    Text("\(device.name) · \(device.needsBoot ? "已关机" : "运行中") · \(device.id.prefix(8))")
                                        .tag(device.id)
                                } else {
                                    Text("\(device.name)  ·  \(device.id)").tag(device.id)
                                }
                            }
                        }.labelsHidden().frame(maxWidth: .infinity)
                    }
                    if hub.available[platform, default: []].isEmpty {
                        Text(hub.issues[platform] ?? "未发现已开机的本地模拟器")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(3).padding(.leading, 118).textSelection(
                                .enabled)
                    }
                }
            }
            Divider()
            HStack {
                Button("进入演示") {
                    hub.configure(samples: true, selection: [:])
                    dismiss()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用连接") {
                    var devices: [Platform: Device] = [:]
                    for p in Platform.allCases { devices[p] = hub.available[p]?.first { $0.id == selected[p] } }
                    hub.configure(samples: false, selection: devices)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(hub.scanning)
            }
        }.padding(26).frame(width: 540)
            .task { await refresh() }
    }

    private func refresh() async {
        await hub.scan()
        for slot in hub.slots {
            let choices = hub.available[slot.id] ?? []
            let previous = selected[slot.id] ?? slot.device?.id
            selected[slot.id] = choices.first { $0.id == previous }?.id ?? Device.onlyRunning(in: choices)?.id
        }
    }
}
