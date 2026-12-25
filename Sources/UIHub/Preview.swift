import CoreGraphics
import Foundation
import FrameMemory
import ImageIO
import UniformTypeIdentifiers

/// 画面只保留显示需要的分辨率，原始像素尺寸单独用于输入换算。
struct Frame {
    static let previewLimit = 1280
    let image: CGImage
    let size: CGSize

    static func decode(_ data: Data, original: Bool = false) throws -> Frame {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int,
            let image = original
                ? CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
                : CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceThumbnailMaxPixelSize: previewLimit,
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary)
        else { throw HubError("无法解码设备画面") }
        return Frame(image: image, size: CGSize(width: width, height: height))
    }

    static func png(_ image: CGImage) throws -> Data {
        let bytes = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { throw HubError("无法创建 PNG") }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { throw HubError("截图编码失败") }
        return bytes as Data
    }
}

/// JPEG 起止标记可能跨网络分块。一次收到多帧时只解码最新一帧。
struct JPEGBuffer {
    private var bytes = Data()
    private static let start = Data([0xff, 0xd8])
    private static let end = Data([0xff, 0xd9])

    mutating func append(_ data: Data) -> Data? {
        let oldEnd = bytes.endIndex
        bytes.append(data)
        var search = max(bytes.startIndex, oldEnd - 1)
        var newest: Data?
        while let end = bytes.range(of: Self.end, in: search..<bytes.endIndex) {
            if let start = bytes.range(of: Self.start, in: bytes.startIndex..<end.lowerBound) {
                newest = bytes.subdata(in: start.lowerBound..<end.upperBound)
            }
            bytes.removeSubrange(bytes.startIndex..<end.upperBound)
            search = bytes.startIndex
        }
        if bytes.count > 16 * 1024 * 1024 { bytes = Data() }
        return newest
    }
}

/// 串行的 URLSession 回调负责拆帧。限制积压可以防止窗口繁忙时连续分配位图。
final class MJPEG: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private var buffer = JPEGBuffer()
    private var last = Date.distantPast
    let frames: AsyncThrowingStream<Data, Error>
    private let output: AsyncThrowingStream<Data, Error>.Continuation
    private var connection: URLSession?

    init(port: Int) {
        (frames, output) = AsyncThrowingStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        connection = session
        session.dataTask(with: URL(string: "http://127.0.0.1:\(port)/")!).resume()
    }

    func stop() { connection?.invalidateAndCancel() }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if let data = buffer.append(data), Date().timeIntervalSince(last) >= 0.085 {
            last = Date()
            output.yield(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        output.finish(throwing: error ?? HubError("预览连接已断开"))
    }
}

/// DevEco Emulator -streamOutput 的帧头按单字节对齐，不能按 Swift 结构体的 stride 寻址。
final class HarmonyFrames {
    static let header = 44
    private let memory: UnsafeMutableRawPointer
    private let capacity: Int
    private var lastIndex: UInt64?

    init(id: String) throws {
        guard let port = id.split(separator: ":").last, UInt16(port) != nil else { throw HubError("无效 HDC 端口") }
        let name = "emu-shm-frame-\(port)"
        var fd = openEmulatorFrame(name)
        if fd < 0 { fd = openEmulatorFrame("/" + name) }
        guard fd >= 0 else { throw HubError("未启用 -streamOutput") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size >= Self.header,
            let pointer = mmap(nil, Int(info.st_size), PROT_READ, MAP_SHARED, fd, 0), pointer != MAP_FAILED
        else { throw HubError("无法读取鸿蒙共享内存") }
        capacity = Int(info.st_size)
        memory = pointer
    }

    deinit { munmap(memory, capacity) }

    static func dimensions(_ raw: UnsafeRawBufferPointer) -> (Int, Int)? {
        guard raw.count >= header else { return nil }
        func field(_ offset: Int) -> Int {
            Int(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }
        let w = field(24)
        let h = field(28)
        let bytes = field(40)
        guard field(0) == 0x5246_4D48, field(4) == 1, field(32) == 0, field(36) == 0,
            (1...16384).contains(w), (1...16384).contains(h),
            w * h * 4 == bytes, bytes <= raw.count - header
        else { return nil }
        return (w, h)
    }

    /// 先缩放到私有位图，随后复查帧号，丢弃写入过程中发生变化的帧。
    func next() -> Frame? {
        let raw = UnsafeRawBufferPointer(start: memory, count: capacity)
        guard let (width, height) = Self.dimensions(raw) else { return nil }
        let index = frameIndex(memory)
        guard index != lastIndex else { return nil }
        let scale = min(1, Double(Frame.previewLimit) / Double(max(width, height)))
        let w = max(1, Int(Double(width) * scale))
        let h = max(1, Int(Double(height) * scale))
        let space = CGColorSpaceCreateDeviceRGB()
        let flags = CGImageAlphaInfo.noneSkipLast.rawValue
        guard
            let provider = CGDataProvider(
                dataInfo: nil, data: memory + Self.header,
                size: width * height * 4, releaseData: { _, _, _ in }),
            let source = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: flags),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: 0, space: space, bitmapInfo: flags)
        else { return nil }
        context.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard frameReady(memory) == 1,
            frameIndex(memory) == index,
            let image = context.makeImage()
        else { return nil }
        lastIndex = index
        return Frame(image: image, size: CGSize(width: width, height: height))
    }
}
