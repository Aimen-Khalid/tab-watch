import AppKit
let out = CommandLine.arguments[1]
for (n, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let k = CGFloat(px) / 1024
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat, _ c: NSColor) { c.setFill(); NSBezierPath(roundedRect: NSRect(x: x*k, y: y*k, width: w*k, height: h*k), xRadius: rad*k, yRadius: rad*k).fill() }
    box(100, 100, 824, 824, 185, NSColor(red: 0.13, green: 0.17, blue: 0.24, alpha: 1))
    box(330, 420, 430, 330, 44, NSColor(red: 0.42, green: 0.53, blue: 0.68, alpha: 1))
    box(230, 270, 470, 360, 44, .white)
    box(280, 520, 370, 44, 22, NSColor(red: 0.16, green: 0.47, blue: 0.96, alpha: 1))
    box(280, 430, 250, 44, 22, NSColor(red: 0.95, green: 0.58, blue: 0.2, alpha: 1))
    box(280, 340, 150, 44, 22, NSColor(red: 0.25, green: 0.7, blue: 0.42, alpha: 1))
    try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/icon_\(n).png"))
}
