import Darwin
import SwiftUI

/// 进程物理占用与系统页统计分开采样。模拟器和 Appium 都是独立进程。
struct MemorySample {
    var footprint: UInt64 = 0
    var active: UInt64 = 0
    var total = ProcessInfo.processInfo.physicalMemory
    var pressure: DispatchSource.MemoryPressureEvent = []

    static func read() -> MemorySample {
        var result = MemorySample()
        // 启动时系统可能已经处于高压，不能等下一次压力变化才更新指示灯。
        var level: UInt32 = 0
        var lengthInBytes = MemoryLayout.size(ofValue: level)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &lengthInBytes, nil, 0) == 0 {
            result.pressure = DispatchSource.MemoryPressureEvent(rawValue: UInt(level))
        }
        result.footprint = ProcessMemory.footprint(getpid()) ?? 0
        var vm = vm_statistics64_data_t()
        var words = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.stride)
        let length = Int(words)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let status = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: length) {
                host_statistics64(host, HOST_VM_INFO64, $0, &words)
            }
        }
        if status == KERN_SUCCESS {
            result.active = UInt64(vm.active_count + vm.wire_count + vm.compressor_page_count) * UInt64(vm_kernel_page_size)
        }
        return result
    }

    static func mb(_ bytes: UInt64) -> String {
        String(format: "%.0f MB", Double(bytes) / 1_048_576)
    }

    var system: String { String(format: "%.1f / %.0f GB", Double(active) / 1_073_741_824, Double(total) / 1_073_741_824) }
}

/// 按当前设备的端口或 UDID 识别根进程。即使同时开着多台同型号手机，也只统计选中的那一台。
enum ProcessMemory {
    static func root(_ device: Device) -> pid_t? {
        let process = Process()
        if device.platform == .ios {
            guard UUID(uuidString: device.id) != nil else { return nil }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            process.arguments = ["-f", "^launchd_sim .*/\(device.id)/data/"]
        } else {
            let android = device.platform == .android
            guard let port = UInt16(device.id.split(separator: android ? "-" : ":").last ?? "") else { return nil }
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
            process.arguments = ["-nP", "-a", "-c", android ? "qemu-system" : "Emulator", "-iTCP:\(port)", "-sTCP:LISTEN", "-t"]
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let ids = Set(String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { pid_t($0) })
        return ids.count == 1 ? ids.first : nil
    }

    /// macOS 会压缩内存。用与 UI-Hub 相同的 physical footprint 口径，避免把虚拟机配置的 RAM 当成占用。
    static func footprint(_ pid: pid_t) -> UInt64? {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? usage.ri_phys_footprint : nil
    }

    /// iOS 的应用和系统服务由 launchd_sim 管理。一并统计子进程，跳过采样期间已经退出的进程。
    static func read(_ devices: [Device]) async -> [String: UInt64] {
        guard !devices.isEmpty else { return [:] }
        return await Task.detached(priority: .utility) {
            var samples = [String: UInt64]()
            for device in devices {
                guard let pid = root(device), var bytes = footprint(pid) else { continue }
                var pending = [pid]
                var children = [pid_t](repeating: 0, count: Int(proc_listchildpids(pid, nil, 0)) + 16)
                while let parent = pending.popLast() {
                    let length = Int32(children.count * MemoryLayout<pid_t>.stride)
                    let count = proc_listchildpids(parent, &children, length)
                    for child in children.prefix(max(0, Int(count))) {
                        if let size = footprint(child) {
                            bytes += size
                            pending.append(child)
                        }
                    }
                }
                samples[device.id] = bytes
            }
            return samples
        }.value
    }
}

/// 状态条只读最新样本，弹层保留最近一分钟的趋势。
@MainActor @Observable
final class MemoryMonitor {
    var sample = MemorySample.read()
    var history: [Double] = []
    private var simulators = [String: UInt64]()

    /// 暂时无法归属到本机进程时留空，避免把未采集到的样本显示成零。
    func label(for device: Device) -> String {
        guard let bytes = simulators[device.id] else { return "—" }
        return bytes < 1_073_741_824 ? MemorySample.mb(bytes) : String(format: "%.2f GB", Double(bytes) / 1_073_741_824)
    }

    var pressure: DispatchSource.MemoryPressureEvent { sample.pressure }

    func sampleWhileVisible(_ devices: [Device]) async {
        while !Task.isCancelled {
            let values = await ProcessMemory.read(devices)
            guard !Task.isCancelled else { return }
            simulators = values
            sample = .read()
            history.append(Double(sample.footprint))
            if history.count > 30 { history.removeFirst() }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    var color: Color {
        pressure == .critical ? .red : pressure == .warning ? .orange : pressure == .normal ? .green : .secondary
    }
    var label: String { pressure == .critical ? "紧张" : pressure == .warning ? "偏高" : pressure == .normal ? "正常" : "未知" }
}

struct MemoryPanel: View {
    let hub: Hub
    private var monitor: MemoryMonitor { hub.memory }
    private var devices: [Device] { hub.demo ? [] : hub.slots.compactMap(\.device) }
    @State private var expanded = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "memorychip")
                Text("UI-Hub 内存 " + MemorySample.mb(monitor.sample.footprint))
                Text("·").foregroundStyle(.tertiary)
                Text("系统 " + monitor.sample.system)
                Circle().fill(monitor.color).frame(width: 6, height: 6)
            }.monospacedDigit()
        }
        .buttonStyle(.plain)
        .help("查看内存压力与预览缓存")
        .task(id: devices) { await monitor.sampleWhileVisible(devices) }
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("内存使用").font(.headline)
                    Spacer()
                    Circle().fill(monitor.color).frame(width: 7, height: 7)
                    Text("压力" + monitor.label).font(.callout)
                }
                LabeledContent("UI-Hub", value: MemorySample.mb(monitor.sample.footprint))
                Canvas { context, size in
                    let values = monitor.history
                    let peak = max(values.max() ?? 0, 1)
                    var path = Path()
                    for (i, value) in values.enumerated() {
                        let x = size.width * CGFloat(30 - values.count + i) / 29
                        let p = CGPoint(x: x, y: size.height * (1 - value / peak * 0.84))
                        if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                    }
                    context.stroke(path, with: .color(.blue), lineWidth: 2)
                }.frame(height: 54).background(.blue.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                ForEach(devices) { device in
                    LabeledContent(device.platform.name + " · " + device.name, value: monitor.label(for: device))
                        .lineLimit(1)
                }
                LabeledContent("画面与截图缓存（估算）", value: MemorySample.mb(hub.bufferBytes))
                LabeledContent("整机活跃内存（估算）", value: monitor.sample.system)
                Text("每 2 秒采样，曲线显示 UI-Hub 最近一分钟的占用。每台模拟器按 Mac 上的进程树估算，包含其中的应用。共享内存可能重复计入，无法读取时显示横线。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20).frame(width: 330)
        }
    }
}
