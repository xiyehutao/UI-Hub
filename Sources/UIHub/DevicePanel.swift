import SwiftUI

/// 三栏共用相同的标题和平台配色，方便从实时画面切到截图后仍能认出同一台设备。
struct DeviceHeading: View {
    let platform: Platform
    let name: String
    private var tint: Color {
        switch platform {
        case .android: Color(rgb: 0x119965)
        case .ios: .primary
        case .harmony: Color(rgb: 0x2876f5)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Group {
                switch platform {
                case .ios: Image(systemName: "apple.logo").font(.system(size: 20))
                case .harmony:
                    VStack(spacing: 2) {
                        Circle().stroke(lineWidth: 2.6).frame(width: 15, height: 15)
                        Capsule().frame(width: 16, height: 2.5)
                    }
                case .android:
                    Canvas { ctx, _ in
                        var shape = Path()
                        shape.addArc(
                            center: CGPoint(x: 12, y: 17), radius: 10, startAngle: .degrees(180), endAngle: .degrees(360),
                            clockwise: false)
                        ctx.fill(shape, with: .color(tint))
                        for x in [7.0, 17.0] {
                            var rod = Path()
                            rod.move(to: CGPoint(x: x, y: 10))
                            rod.addLine(to: CGPoint(x: x < 12 ? 4 : 20, y: 4))
                            ctx.stroke(rod, with: .color(tint), lineWidth: 1.6)
                            ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: 12, width: 2, height: 2)), with: .color(.white))
                        }
                    }.frame(width: 24, height: 22)
                }
            }
            .foregroundStyle(tint).frame(width: 34, height: 34)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(platform.name).font(.system(size: 15, weight: .semibold))
                Text(name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

struct DevicePanel: View {
    let hub: Hub
    let slot: DeviceSlot
    let choose: () -> Void
    @State private var editing = false
    @State private var installing: Device?
    @State private var text = ""
    @State private var contact: CGPoint?
    @State private var pressedAt: Date?
    @State private var movedAt: Date?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                DeviceHeading(platform: slot.id, name: slot.device?.name ?? "选择模拟器")
                    .help(slot.device?.id ?? "")
                Spacer()
                if let device = slot.device, slot.demo == nil {
                    Label(hub.memory.label(for: device), systemImage: "memorychip")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                        .help("模拟器进程树在 Mac 上的物理内存占用估算")
                }
                if slot.busy { ProgressView().controlSize(.small) }
                if slot.detail != nil {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(slot.detail ?? "")
                }
                Menu {
                    Button("选择设备", action: choose)
                    if let target = slot.device {
                        Button(slot.demo != nil ? "重置演示" : "重新连接") { slot.bind(target, sample: slot.demo != nil) }
                        if slot.demo == nil { Button("断开连接") { slot.bind(nil) } }
                    }
                    if let detail = slot.detail { Button("查看连接提示") { hub.banner = detail } }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 24, height: 24)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(hub.capturing)
            }.padding(.horizontal, 16).frame(height: 61)
            GeometryReader { geometry in
                ZStack {
                    if let frame = slot.frame {
                        screen(frame, in: geometry.size)
                    } else if slot.source == .booting {
                        ProgressView("正在启动 iOS 模拟器…")
                    } else if slot.source == .connecting || hub.scanning {
                        ProgressView("连接中…")
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: "iphone.slash").font(.system(size: 32)).foregroundStyle(.secondary)
                            Text(slot.detail ?? hub.issues[slot.id] ?? "尚未选择 \(slot.id.name) 模拟器")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(4)
                            Button("连接设备", action: choose)
                        }.padding()
                    }
                    if let notice = slot.notice {
                        VStack {
                            Spacer()
                            Text(notice).font(.callout).lineLimit(4).padding(.horizontal, 13).padding(.vertical, 9)
                                .foregroundStyle(.white).background(
                                    slot.isFailure ? Color.red.opacity(0.94) : Color.black.opacity(0.82),
                                    in: RoundedRectangle(cornerRadius: 10)
                                )
                                .padding(18)
                        }.allowsHitTesting(false)
                    }
                }.frame(width: geometry.size.width, height: geometry.size.height)
            }
            HStack(spacing: 8) {
                Circle().fill(slot.frame == nil ? Color.secondary : slot.demo != nil ? Color.orange : Color.green)
                    .frame(width: 6, height: 6)
                Text(
                    slot.source == .still && slot.id == .ios && slot.session == nil && slot.detail == nil
                        ? "正在连接触控…" : slot.source.rawValue
                ).font(.system(size: 11)).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
                    .help(slot.frame.map { "\(Int($0.size.width)) × \(Int($0.size.height))" } ?? "")
                Spacer()
                Button {
                    if slot.demo == nil, let target = slot.device { installing = target } else { choose() }
                } label: {
                    // 窗口较窄时，保留安装图标，优先显示设备状态和其余操作。
                    ViewThatFits(in: .horizontal) {
                        Label("安装 App", systemImage: "square.and.arrow.down").font(.system(size: 12, weight: .medium)).fixedSize()
                        Image(systemName: "square.and.arrow.down").font(.system(size: 15)).frame(width: 29, height: 27)
                            .accessibilityLabel("安装 App")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(slot.busy || slot.source == .booting || slot.source == .lost || hub.capturing)
                .help(slot.demo == nil && slot.device != nil ? "安装到当前 \(slot.id.name) 模拟器" : "先连接 \(slot.id.name) 模拟器")
                .sheet(item: $installing) { InstallPanel(slot: slot, target: $0) }
                tool("link", "仅在 \(slot.id.name) 打开地址栏链接", disabled: slot.device == nil || hub.route.isEmpty) {
                    hub.send(HubCommand(action: .openPage, target: slot.id, value: hub.route))
                }
                tool("keyboard", "向当前输入框发送文字", disabled: !slot.allowsInput) {
                    text = ""
                    editing = true
                }.popover(isPresented: $editing) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(slot.demo == nil ? "请先点选设备上的输入框" : "替换演示页介绍文字").font(.headline)
                        TextField("输入文字", text: $text).textFieldStyle(.roundedBorder).onSubmit(sendText)
                        HStack {
                            Spacer()
                            Button("发送", action: sendText).disabled(text.isEmpty)
                        }
                    }.padding(16).frame(width: 270)
                }
                tool("camera", "复制 \(slot.id.name) 原图", disabled: !slot.ready) { Task { await hub.copy(slot) } }
            }.padding(.horizontal, 16).frame(height: 54)
        }
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.primary.opacity(0.09)))
        .shadow(color: .black.opacity(0.035), radius: 5, y: 2)
    }

    private func sendText() {
        guard !text.isEmpty else { return }
        hub.send(HubCommand(action: .inputText, target: slot.id, value: text))
        editing = false
    }

    private func tool(_ icon: String, _ title: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15)).frame(width: 29, height: 27).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary).disabled(disabled || hub.capturing)
            .help(title).accessibilityLabel(title)
    }

    /// 手势只挂在等比缩放后的图像上。拖出边缘时钳制终点，外部留白不会收到点击。
    private func screen(_ frame: Frame, in container: CGSize) -> some View {
        let scale = min((container.width - 30) / frame.size.width, (container.height - 18) / frame.size.height)
        let w = max(1, frame.size.width * scale)
        let h = max(1, frame.size.height * scale)
        let corner: CGFloat = slot.demo == nil ? 3 : w * 0.097
        func position(_ p: CGPoint) -> UnitPosition {
            UnitPosition(x: max(0, min(1, p.x / w)), y: max(0, min(1, p.y / h)))
        }
        return Image(decorative: frame.image, scale: 1).resizable().frame(width: w, height: h)
            .overlay {
                if let contact {
                    Circle().fill(.indigo.opacity(0.28)).stroke(.white.opacity(0.8), lineWidth: 1.5)
                        .frame(width: 26, height: 26).position(contact)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner))
            .background(
                RoundedRectangle(cornerRadius: corner + 5).fill(Color(rgb: 0x22252c))
                    .padding(-5).shadow(color: .black.opacity(0.17), radius: 7, y: 4)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    if contact == nil { pressedAt = drag.time }
                    contact = drag.location
                    // 只计入移动前的停留时间，避免把慢速滑动识别成长按拖拽。
                    if movedAt == nil, hypot(drag.translation.width, drag.translation.height) > 5 {
                        movedAt = drag.time
                    }
                }.onEnded { drag in
                    defer {
                        contact = nil
                        pressedAt = nil
                        movedAt = nil
                    }
                    guard slot.allowsInput else {
                        slot.report(slot.detail ?? "设备暂时不能接受输入", error: true)
                        return
                    }
                    let delay = (movedAt ?? drag.time).timeIntervalSince(pressedAt ?? drag.time)
                    let held = delay * 1000 >= Double(Input.holdMS)
                    let moved = hypot(drag.translation.width, drag.translation.height) > 5
                    let action: HubCommand.Action = moved ? (held ? .drag : .swipe) : (held ? .longPress : .tap)
                    hub.send(
                        HubCommand(
                            action: action, target: slot.id,
                            from: position(drag.startLocation), to: position(drag.location), deviceID: slot.device?.id))
                }
            )
            .allowsHitTesting(!hub.capturing)
    }
}
