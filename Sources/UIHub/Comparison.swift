import SwiftUI

/// 并排模式保持原始比例。叠加模式以相同内容宽度和顶边对齐，避免把较长的页面压扁。
struct Comparison: View {
    let hub: Hub
    let overlay: Bool
    let zoom: CGFloat
    @Binding var offset: CGSize
    @State private var first = 0
    @State private var second = 1
    @State private var opacity = 0.5
    @GestureState private var drag = CGSize.zero

    var body: some View {
        Group {
            if overlay && hub.shots.indices.contains(first) && hub.shots.indices.contains(second) {
                stacked
            } else {
                HStack(spacing: 16) {
                    ForEach(Platform.allCases) { platform in
                        let shot = hub.shots.first { $0.id == platform }
                        VStack(spacing: 12) {
                            DeviceHeading(platform: platform, name: shot?.device.name ?? "截图失败")
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let shot {
                                viewport([shot])
                                Text(dimensions(shot)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                            } else {
                                Spacer()
                                Text(hub.captureErrors[platform] ?? "没有截图").foregroundStyle(.secondary)
                                Spacer()
                            }
                        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
        }
        .padding(18)
        .onChange(of: hub.shotTime) {
            first = 0
            second = 1
        }
        .onChange(of: zoom) { if zoom == 1 { offset = .zero } }
        .onChange(of: overlay) { offset = .zero }
    }

    private func dimensions(_ shot: Snapshot) -> String {
        "\(Int(shot.frame.size.width)) × \(Int(shot.frame.size.height)) px"
    }

    private var stacked: some View {
        HStack(spacing: 18) {
            viewport([hub.shots[first], hub.shots[second]])
            VStack(alignment: .leading, spacing: 18) {
                Text("图层").font(.headline)
                selector("上层", selection: $second, excluding: first)
                HStack {
                    Text("不透明度")
                    Spacer()
                    Text(opacity.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
                Slider(value: $opacity, in: 0...1)
                Divider()
                selector("底图", selection: $first, excluding: second)
                Button("交换图层", systemImage: "arrow.up.arrow.down") {
                    let tmp = first
                    first = second
                    second = tmp
                }
                Text("按等宽、顶部对齐。可拖动截图或调整缩放，查看不同屏幕比例下的布局偏移。")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }.padding(20).frame(width: 236)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func selector(_ label: String, selection: Binding<Int>, excluding: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(label, selection: selection) {
                ForEach(hub.shots.indices, id: \.self) { i in
                    Text(hub.shots[i].id.name).tag(i).disabled(i == excluding)
                }
            }
            Text(dimensions(hub.shots[selection.wrappedValue])).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// 拖动位置使用相对于图像的位移，使三个不同宽度的视口同步平移。
    private func viewport(_ images: [Snapshot]) -> some View {
        GeometryReader { geo in
            let ratio = images.map { $0.frame.size.height / $0.frame.size.width }.max() ?? 1
            let width = min(geo.size.width, geo.size.height / ratio) * zoom
            let height = width * ratio
            let dx = max(0, (width - geo.size.width) / 2)
            let dy = max(0, (height - geo.size.height) / 2)
            ZStack(alignment: .top) {
                ForEach(images) { shot in
                    Image(decorative: shot.frame.image, scale: 1).resizable()
                        .frame(width: width, height: width * shot.frame.size.height / shot.frame.size.width).opacity(
                            shot.id == images.first?.id ? 1 : opacity)
                }
            }
            .frame(width: width, height: height, alignment: .top)
            .offset(
                x: min(dx, max(-dx, (offset.width + drag.width) * width)),
                y: min(dy, max(-dy, (offset.height + drag.height) * height))
            )
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped().contentShape(Rectangle())
            .gesture(
                DragGesture().updating($drag) { value, state, _ in
                    state = CGSize(width: value.translation.width / width, height: value.translation.height / height)
                }.onEnded { value in
                    offset = CGSize(
                        width: min(dx, max(-dx, offset.width * width + value.translation.width)) / width,
                        height: min(dy, max(-dy, offset.height * height + value.translation.height)) / height)
                }
            )
            .onTapGesture(count: 2) { offset = .zero }
        }
    }
}
