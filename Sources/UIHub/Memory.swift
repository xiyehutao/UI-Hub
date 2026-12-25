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
        var task = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: task) / MemoryLayout<integer_t>.stride)
        let limit = Int(count)
        let code = withUnsafeMutablePointer(to: &task) {
            $0.withMemoryRebound(to: integer_t.self, capacity: limit) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if code == KERN_SUCCESS { result.footprint = task.phys_footprint }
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

/// 状态条只读最新样本，弹层保留最近一分钟的趋势。
@MainActor @Observable
final class MemoryMonitor {
    var sample = MemorySample.read()
    var history: [Double] = []
    var pressure: DispatchSource.MemoryPressureEvent { sample.pressure }

    func sampleWhileVisible() async {
        while !Task.isCancelled {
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
    @State private var monitor = MemoryMonitor()
    @State private var expanded = false
    let bufferBytes: () -> UInt64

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
        .task { await monitor.sampleWhileVisible() }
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
                LabeledContent("画面与截图缓存（估算）", value: MemorySample.mb(bufferBytes()))
                LabeledContent("整机活跃内存（估算）", value: monitor.sample.system)
                Text("每 2 秒采样，趋势最多显示 1 分钟。UI-Hub 不含模拟器和 Appium。整机统计为活跃页、不可换出页与压缩器占用之和，和活动监视器口径有差异。")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(20).frame(width: 330)
        }
    }
}
