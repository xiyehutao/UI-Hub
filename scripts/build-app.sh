#!/bin/bash
# 在仓库内打包和本机签名，不向 /Applications 或用户配置目录写入文件。
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-release}"
swift build -c "$config" --product UIHub
bin="$(swift build -c "$config" --show-bin-path)"
app="$PWD/.build/UI-Hub.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/UIHub" "$app/Contents/MacOS/UIHub"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.uihub.desktop</string>
<key>CFBundleName</key><string>UI-Hub</string>
<key>CFBundleExecutable</key><string>UIHub</string>
<key>CFBundleIconFile</key><string>UIHub.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSAppTransportSecurity</key><dict>
<key>NSAllowsLocalNetworking</key><true/>
</dict>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

# 使用与窗口标识一致的三栏图案，按每档尺寸渲染图标。
mkdir -p .build/UIHub.iconset
swift - <<'SWIFT'
import AppKit
for size in [16,32,128,256,512] {
    for scale in 1...2 {
        let edge = size * scale
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: edge, pixelsHigh: edge,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        let factor = CGFloat(edge) / 100
        NSGraphicsContext.current!.cgContext.scaleBy(x: factor, y: factor)
        let base = NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 20, yRadius: 20)
        NSGradient(starting: .systemIndigo, ending: .systemBlue)!.draw(in: base, angle: 60)
        for i in 0...2 {
            NSColor.white.withAlphaComponent(i == 1 ? 1 : 0.83).setFill()
            let y = i == 1 ? 23 : 29
            NSBezierPath(roundedRect: NSRect(x: 23 + i * 19, y: y, width: 16, height: 100 - 2*y),
                         xRadius: 4, yRadius: 4).fill()
        }
        NSGraphicsContext.current = nil
        let suffix = scale == 2 ? "@2x" : ""
        let path = ".build/UIHub.iconset/icon_\(size)x\(size)\(suffix).png"
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }
}
SWIFT
iconutil --convert icns .build/UIHub.iconset -o "$app/Contents/Resources/UIHub.icns"
codesign --force --sign - "$app"
codesign --verify "$app"
echo "$app"
