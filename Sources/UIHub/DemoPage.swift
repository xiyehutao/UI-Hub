import SwiftUI

/// 三端演示截图在同一进程中编码。串行复用编码器工作空间，避免一次分配三套临时位图。
actor DemoEncoder {
    static let shared = DemoEncoder()
    func encode(_ frame: Frame) throws -> Data {
        try autoreleasepool { try Frame.png(frame.image) }
    }
}

/// 演示页面完全在本机绘制，不启动浏览器，不向链接发送任何请求。
struct DemoPage {
    static let routes = ["uihub://trail/kanas", "uihub://trail/yading", "uihub://trail/lugu"]
    static let names = ["喀纳斯湖畔环线", "稻城亚丁雪山线", "泸沽湖日落小径"]
    let platform: Platform
    var route = routes[0]
    var liked = false
    var navigating = false
    var page = 0
    var note = ""
    var index: Int { Self.routes.firstIndex(of: route) ?? 0 }
    var height: CGFloat { platform == .ios ? 844 : platform == .android ? 866 : 832 }
    var title: String { Self.routes.contains(route) ? Self.names[index] : route }

    static func device(_ platform: Platform) -> Device {
        let name =
            switch platform {
            case .android: "Pixel 9"
            case .ios: "iPhone 16 Pro"
            case .harmony: "Mate 70 Pro"
            }
        return Device(platform: platform, id: "demo-" + platform.rawValue, name: name)
    }

    mutating func open(_ link: String) {
        self = DemoPage(platform: platform, route: link)
    }

    mutating func apply(_ input: Input) {
        switch input {
        case .text(let text): note = text
        case .swipe(let a, let b), .drag(let a, let b):
            page = (page + (a.y - b.y + a.x - b.x > 0 ? 1 : 2)) % 3
        case .tap(let p), .longPress(let p):
            if p.y < 0.16 && p.x < 0.25 {
                open(Self.routes[(index + 2) % 3])
            } else if (p.y < 0.16 && p.x > 0.75) || (p.y > 0.88 && p.x < 0.25) {
                liked.toggle()
            } else if p.y > 0.88 {
                navigating.toggle()
            } else if (0.65...0.76).contains(p.y) {
                page = min(Int(3 * p.x), 2)
            } else if p.y < 0.44 {
                open(Self.routes[(index + 1) % 3])
            } else {
                page = (page + 1) % 3
            }
        }
    }

    @MainActor func render() -> Frame? {
        autoreleasepool {
            let renderer = ImageRenderer(
                content: TrailView(state: self).frame(width: 390, height: height)
                    .environment(\.colorScheme, .light))
            renderer.scale = 2
            renderer.isOpaque = true
            guard let image = renderer.cgImage else { return nil }
            return Frame(image: image, size: CGSize(width: image.width, height: image.height))
        }
    }
}

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}

/// 同一张路线详情页使用不同长宽比，方便检查换行和底部安全区。
private struct TrailView: View {
    let state: DemoPage
    private let teal = Color(rgb: 0x08766b)
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Landscape(index: state.index)
                VStack(spacing: 19) {
                    HStack(spacing: 7) {
                        Text("9:41").fontWeight(.semibold)
                        Spacer()
                        Image(systemName: "cellularbars")
                        Image(systemName: "wifi")
                        Image(systemName: "battery.100percent")
                    }.font(.system(size: 15)).padding(.horizontal, 8)
                    HStack {
                        Image(systemName: "chevron.left").frame(width: 38, height: 38).background(
                            .white.opacity(0.9), in: Circle())
                        Spacer()
                        Image(systemName: state.liked ? "heart.fill" : "heart")
                            .foregroundStyle(state.liked ? .red : .black)
                            .frame(width: 38, height: 38).background(.white.opacity(0.9), in: Circle())
                    }.font(.system(size: 18, weight: .medium))
                }.padding(.horizontal, 20).padding(.top, 14)
            }.frame(height: state.height * 0.431)
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 5) {
                    Image(systemName: "mappin.and.ellipse")
                    Text(["新疆 · 阿勒泰", "四川 · 甘孜", "云南 · 丽江"][state.index])
                    Spacer()
                    Image(systemName: "star.fill").foregroundStyle(.orange)
                    Text("4.9").bold().foregroundStyle(.black)
                }.font(.system(size: 15, weight: .medium)).foregroundStyle(teal)
                Text(state.title).font(.system(size: 28, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                HStack(spacing: 0) {
                    stat("全程", ["6.8 km", "9.2 km", "4.5 km"][state.index])
                    Divider().frame(height: 32)
                    stat("预计用时", ["2.5 小时", "4 小时", "1.5 小时"][state.index])
                    Divider().frame(height: 32)
                    stat("难度", state.index == 1 ? "中等" : "轻松")
                }.padding(.vertical, 16).background(Color(rgb: 0xf1f7f5), in: RoundedRectangle(cornerRadius: 16))
                HStack(spacing: 0) {
                    ForEach(0..<3) { i in
                        let active = state.page == i
                        VStack(spacing: 9) {
                            Text(["路线概览", "沿途景点", "出行建议"][i]).font(.system(size: 17, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? teal : .secondary)
                            Capsule().fill(active ? teal : .clear).frame(width: 28, height: 3)
                        }.frame(maxWidth: .infinity)
                    }
                }.padding(.top, 6)
                Text(state.note.isEmpty ? description : state.note)
                    .font(.system(size: 16)).lineSpacing(6).foregroundStyle(Color(rgb: 0x53625e))
                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
                HStack(spacing: 24) {
                    VStack(spacing: 4) {
                        Image(systemName: state.liked ? "bookmark.fill" : "bookmark").font(.system(size: 22))
                        Text(state.liked ? "已收藏" : "收藏").font(.system(size: 12))
                    }.frame(width: 50).foregroundStyle(teal)
                    Label(state.navigating ? "结束导航" : "开始导航", systemImage: state.navigating ? "stop.fill" : "location.fill")
                        .font(.system(size: 18, weight: .semibold)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).frame(height: 53)
                        .background(state.navigating ? Color.orange : teal, in: Capsule())
                }
                Capsule().fill(.black.opacity(0.85)).frame(width: state.platform == .android ? 100 : 128, height: 5)
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 23).padding(.horizontal, 23).padding(.bottom, 10)
            .background(.white, in: RoundedRectangle(cornerRadius: 26))
            .padding(.top, -21)
        }.background(.white).foregroundStyle(Color(rgb: 0x162923))
    }

    private var description: String {
        if state.navigating { return "导航中 · 沿着湖边木栈道向前走 500 米，右转到达第一处观景台。" }
        return [
            "从湖畔栈道出发，穿过白桦林，沿着碧绿的湖水一路向北。傍晚回到码头，正好赶上日落。",
            "第一站  湖畔码头    0.8 km\n第二站  林间栈道    2.4 km\n第三站  雪山观景台    3.5 km",
            "清晨湖边风大，建议带一件防风外套。栈道雨后湿滑，记得穿上防滑的徒步鞋。",
        ][state.page]
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(spacing: 7) {
            Text(value).font(.system(size: 18, weight: .bold))
            Text(label).font(.system(size: 13)).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity)
    }
}

/// 按固定坐标画出远山、湖面和近景。使用确定性的纹理，使重复截图可比较。
private struct Landscape: View {
    let index: Int
    var body: some View {
        Canvas { c, size in
            c.scaleBy(x: size.width / 390, y: size.height / 360)
            func poly(_ points: [(Double, Double)], _ color: Int, opacity: Double = 1) {
                var p = Path()
                for (x, y) in points {
                    if p.isEmpty { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
                p.closeSubpath()
                c.fill(p, with: .color(Color(rgb: color).opacity(opacity)))
            }
            func gradient(_ y: Double, _ top: Int, _ bottom: Int) {
                c.fill(
                    Path(CGRect(x: 0, y: y, width: 390, height: 360 - y)),
                    with: .linearGradient(
                        Gradient(colors: [Color(rgb: top), Color(rgb: bottom)]),
                        startPoint: CGPoint(x: 0, y: y), endPoint: CGPoint(x: 0, y: y == 0 ? 200 : 360)))
            }
            gradient(0, [0x85c6df, 0xafaee2, 0xf3a488][index], 0xffebc4)
            c.fill(Path(ellipseIn: CGRect(x: 249, y: 64, width: 80, height: 80)), with: .color(Color(rgb: 0xfff4c9)))
            for (x, y, w) in [(48.0, 102.0, 76.0), (193, 68, 34), (301, 123, 86), (6, 130, 112)] {
                poly(
                    [
                        (x, y), (x + w * 0.22, y - 4), (x + w * 0.33, y - 4), (x + w * 0.5, y - 9), (x + w * 0.6, y - 7),
                        (x + w * 0.72, y - 3), (x + w, y),
                    ], 0xffffff, opacity: 0.8)
            }
            poly(
                [
                    (0, 130), (63, 160), (97, 126), (146, 152), (168, 125), (190, 134), (235, 113), (254, 126), (276, 116),
                    (335, 160), (390, 105), (390, 230), (0, 230),
                ], 0x85adbb)
            poly(
                [
                    (0, 165), (30, 143), (72, 166), (121, 120), (136, 125), (170, 88), (184, 103), (194, 102), (231, 140),
                    (246, 135), (324, 196), (390, 163), (390, 233), (0, 233),
                ], 0x427694)
            poly(
                [(68, 178), (121, 120), (136, 125), (170, 88), (162, 116), (154, 123), (150, 143), (123, 164), (115, 155)],
                0xa2c6d3)
            poly(
                [
                    (94, 145), (121, 120), (136, 125), (170, 88), (184, 103), (194, 102), (231, 140), (196, 121), (201, 138),
                    (181, 115), (176, 129), (166, 110), (145, 137), (134, 132), (126, 142), (119, 132),
                ], 0xf4f5e9)
            poly([(164, 174), (184, 128), (184, 146), (210, 156), (221, 146), (269, 163), (298, 196)], 0x6796a8)
            poly([(0, 112), (58, 155), (92, 168), (132, 192), (172, 198), (213, 213), (0, 235)], 0x327078)
            poly([(390, 131), (349, 150), (311, 180), (271, 190), (248, 204), (193, 216), (390, 229)], 0x37706e)
            gradient(211, [0x7bd9cb, 0x95ccda, 0xf8cc92][index], [0x087880, 0x275784, 0x916977][index])
            poly(
                [
                    (0, 213), (390, 210), (356, 239), (305, 244), (276, 257), (240, 248), (277, 238), (215, 219), (132, 238),
                    (85, 266), (0, 271),
                ], 0x1c7178, opacity: 0.32)
            for i in 0..<125 {
                let x = Double((i * 179) % 390)
                let y = Double(213 + (i * 43) % 127)
                let w = Double((i * 17) % 31 + 3)
                poly([(x, y), (x + w, y + 0.6), (x + w * 0.45, y + 1.4)], 0xfff8ca, opacity: 0.62)
            }
            func pine(_ x: Double, _ y: Double, _ h: Double, _ color: Int) {
                for j in 0..<4 {
                    let base = y - h * Double(j) * 0.175
                    let dx = h * (0.18 - Double(j) * 0.027)
                    poly([(x - dx, base), (x, base - h * 0.47), (x + dx, base), (x, base - 0.025 * h)], color)
                }
            }
            for i in 0...65 {
                let x = Double(i) * 6 - 4
                let dist = abs(x - 207) / 207
                let y = 212 + dist * dist * 31
                let h = Double(4 + i * 29 % 40) * dist * 1.65
                pine(x, y, h, i % 3 == 0 ? 0x215853 : 0x164947)
            }
            poly([(0, 232), (153, 216), (68, 235), (0, 250)], 0x164947)
            poly([(390, 224), (254, 215), (319, 227), (390, 247)], 0x164947)
            poly([(211, 278), (269, 273), (255, 284), (224, 285)], 0xda5c24)
            poly([(211, 278), (269, 273), (255, 278), (224, 281)], 0xffba55)
            poly([(236, 277), (241, 264), (246, 264), (249, 275)], 0x163a40)
            c.fill(Path(ellipseIn: CGRect(x: 239, y: 258, width: 7, height: 7)), with: .color(Color(rgb: 0x163a40)))
            poly([(234, 268), (258, 287), (255, 288)], 0x463024)
            for i in 0..<15 {
                let x = Double(i) * 9 - 3
                pine(x, 372, Double(60 + i * 41 % 94) * (1.15 - x / 144), 0x0c3938)
                pine(390 - x, 376, Double(30 + i * 17 % 91) * (1 - x / 150), 0x104341)
            }
        }.clipped()
    }
}
