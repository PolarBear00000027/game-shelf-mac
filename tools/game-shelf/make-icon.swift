// Draws the Game Shelf icon: usage: make-icon OUT.iconset
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

func rgb(_ hex: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func draw(_ pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let scale = CGFloat(pixels) / 1024
    let context = NSGraphicsContext.current!.cgContext
    context.scaleBy(x: scale, y: scale)

    // The standard macOS icon shape inside its margin.
    let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
    NSGradient(starting: rgb(0x16303A), ending: rgb(0x24505C))!.draw(in: plate, angle: 90)
    plate.addClip()

    func box(_ rect: NSRect, _ color: Int, lean: CGFloat = 0) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.rotate(by: lean)
        context.setShadow(offset: CGSize(width: 0, height: -10 * scale), blur: 28 * scale, color: CGColor(gray: 0, alpha: 0.4))
        rgb(color).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: rect.width, height: rect.height), xRadius: 26, yRadius: 26).fill()
        context.restoreGState()
    }
    // Three game boxes on a shelf. The front one carries the play mark.
    box(NSRect(x: 214, y: 338, width: 190, height: 372), 0x8FA66A)
    box(NSRect(x: 640, y: 338, width: 176, height: 344), 0xF0E4CC, lean: 0.14)
    box(NSRect(x: 392, y: 338, width: 262, height: 442), 0xE0703A)
    let play = NSBezierPath()
    play.move(to: NSPoint(x: 478, y: 640)); play.line(to: NSPoint(x: 478, y: 484)); play.line(to: NSPoint(x: 598, y: 562)); play.close()
    play.lineJoinStyle = .round; play.lineWidth = 26
    NSColor.white.setFill(); NSColor.white.setStroke(); play.fill(); play.stroke()
    // The board
    context.setShadow(offset: CGSize(width: 0, height: -8 * scale), blur: 20 * scale, color: CGColor(gray: 0, alpha: 0.45))
    rgb(0xC79A63).setFill()
    NSBezierPath(roundedRect: NSRect(x: 164, y: 292, width: 696, height: 46), xRadius: 16, yRadius: 16).fill()
    return rep.representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try! draw(size).write(to: folder.appending(path: "icon_\(size)x\(size).png"))
    try! draw(size * 2).write(to: folder.appending(path: "icon_\(size)x\(size)@2x.png"))
}
