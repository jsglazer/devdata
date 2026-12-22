// make-icon.swift: draws the DevData app icon with CoreGraphics, in the style of DevSticky's and DevText's.
//
//   swift scripts/make-icon.swift App/Sources/Assets.xcassets
//
// Design: dark lime tile with a faint grid, circuit traces, and a glowing lime data table whose middle row holds a selected cell between bright curly braces (CSV and JSON). iOS gets a full-bleed opaque square (the system masks it); macOS gets the rounded tile inside the 1024 grid, with a shadow.
import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift make-icon.swift <Assets.xcassets>\n".utf8))
    exit(1)
}
let catalog = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
let lime: UInt32 = 0xC8FF3D
let limeDeep: UInt32 = 0x8DBB22
let top: UInt32 = 0x3A4A0C
let bottom: UInt32 = 0x090C02
let panel: UInt32 = 0x131A06
let white: UInt32 = 0xFCFFF2

/// `scale` is pixels per design unit: CoreGraphics shadows ignore the transform, so they scale by hand.
/// `small` draws only the braces and the selected cell, for 32 pixels and below.
func draw(_ ctx: CGContext, mac: Bool, scale: CGFloat, small: Bool) {
    func glow(_ blur: CGFloat, _ c: CGColor) { ctx.setShadow(offset: .zero, blur: blur * scale, color: c) }
    func stroke(_ path: CGPath, _ c: CGColor, _ w: CGFloat) { ctx.addPath(path); ctx.setStrokeColor(c); ctx.setLineWidth(w); ctx.strokePath() }
    func fill(_ path: CGPath, _ c: CGColor) { ctx.addPath(path); ctx.setFillColor(c); ctx.fillPath() }
    func line(_ pts: [CGPoint], _ c: CGColor, _ w: CGFloat) { let m = CGMutablePath(); m.addLines(between: pts); stroke(m, c, w) }
    func rr(_ r: CGRect, _ k: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: k, cornerHeight: k, transform: nil) }
    ctx.translateBy(x: 0, y: 1024); ctx.scaleBy(x: 1, y: -1)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    let tile = mac ? CGRect(x: 100, y: 100, width: 824, height: 824) : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    if mac {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * scale), blur: 28 * scale, color: color(0, 0.45))
        fill(rr(tile, 185), color(bottom))
        ctx.restoreGState()
        ctx.addPath(rr(tile, 185)); ctx.clip()
    }
    ctx.drawLinearGradient(CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!, start: pt(0, tile.minY), end: pt(0, tile.maxY), options: [])
    ctx.drawRadialGradient(CGGradient(colorsSpace: space, colors: [color(lime, 0.30), color(lime, 0)] as CFArray, locations: [0, 1])!, startCenter: pt(512, 512), startRadius: 0, endCenter: pt(512, 512), endRadius: 450, options: [])

    // data grid: header, a short row, a tall row holding { selected cell }, a short row
    let w = CGRect(x: 272, y: 256, width: 480, height: 490)
    let rows: [CGFloat] = [w.minY, w.minY + 84, w.minY + 158, w.minY + 416, w.maxY]
    let cw = w.width / 3
    let cy: CGFloat = small ? 512 : (rows[2] + rows[3]) / 2
    if !small {
        for g in stride(from: tile.minX, through: tile.maxX, by: 64) {
            line([pt(g, tile.minY), pt(g, tile.maxY)], color(lime, 0.07), 2)
            line([pt(tile.minX, g), pt(tile.maxX, g)], color(lime, 0.07), 2)
        }
        let traces: [[CGPoint]] = [
            [pt(272, 400), pt(226, 400), pt(190, 364)], [pt(272, cy), pt(180, cy)], [pt(272, 660), pt(226, 660), pt(190, 696)],
            [pt(752, 460), pt(798, 460), pt(834, 424)], [pt(752, 610), pt(844, 610)],
            [pt(432, 746), pt(432, 840)], [pt(592, 746), pt(592, 840)]
        ]
        for t in traces {
            line(t, color(limeDeep, 0.9), 11)
            let e = t.last!, node = CGPath(ellipseIn: CGRect(x: e.x - 18, y: e.y - 18, width: 36, height: 36), transform: nil)
            fill(node, color(bottom)); stroke(node, color(lime), 9)
        }
        fill(rr(w, 44), color(panel, 0.96))
        ctx.saveGState()
        ctx.addPath(rr(w, 44)); ctx.clip()
        ctx.setFillColor(color(lime, 0.24)); ctx.fill(CGRect(x: w.minX, y: w.minY, width: w.width, height: rows[1] - rows[0]))
        ctx.restoreGState()
        for i in 1...2 {
            let x = w.minX + cw * CGFloat(i)
            line([pt(x, w.minY), pt(x, w.maxY)], color(lime, 0.35), 6)
            line([pt(w.minX, rows[i + 1]), pt(w.maxX, rows[i + 1])], color(lime, 0.35), 6)
        }
        line([pt(w.minX, rows[1]), pt(w.maxX, rows[1])], color(lime, 0.85), 9)
        for c in 0..<3 {
            let x = w.minX + cw * CGFloat(c) + 38
            func bar(_ row: Int, _ len: CGFloat, _ a: CGFloat) {
                let y = (rows[row] + rows[row + 1]) / 2
                line([pt(x, y), pt(x + len, y)], color(lime, a), 20)
            }
            bar(0, 84, 0.95); bar(1, [70, 44, 80][c], 0.45); bar(3, [48, 78, 58][c], 0.45)
        }
        ctx.saveGState(); glow(28, color(lime, 0.9)); stroke(rr(w, 44), color(lime), 13); ctx.restoreGState()
    }
    // selected cell
    let cell = small ? CGRect(x: 422, y: 412, width: 180, height: 200) : CGRect(x: 512 - 56, y: cy - 92, width: 112, height: 184)
    ctx.saveGState(); glow(44, color(lime)); fill(rr(cell, small ? 28 : 14), color(lime)); ctx.restoreGState()

    // braces, mirrored about the center line
    let h: CGFloat = small ? 250 : 98, spine: CGFloat = small ? 292 : 354, arm: CGFloat = small ? 72 : 36, r: CGFloat = small ? 50 : 34
    let width: CGFloat = small ? 66 : 36
    for flip in [false, true] {
        func q(_ x: CGFloat, _ y: CGFloat) -> CGPoint { pt(flip ? 1024 - x : x, y) }
        let b = CGMutablePath()
        b.move(to: q(spine + arm, cy - h))
        b.addQuadCurve(to: q(spine, cy - h + r), control: q(spine, cy - h))
        b.addLine(to: q(spine, cy - r))
        b.addQuadCurve(to: q(spine - arm, cy), control: q(spine, cy))
        b.addQuadCurve(to: q(spine, cy + r), control: q(spine, cy))
        b.addLine(to: q(spine, cy + h - r))
        b.addQuadCurve(to: q(spine + arm, cy + h), control: q(spine, cy + h))
        ctx.saveGState(); glow(46, color(lime)); stroke(b, color(white), width); ctx.restoreGState()
    }
}
func render(_ size: Int, mac: Bool) -> Data {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)
    draw(ctx, mac: mac, scale: scale, small: size <= 32)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let iconSet = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconSet, withIntermediateDirectories: true)
let info = ["author": "xcode", "version": 1] as [String: Any]
func writeJSON(_ object: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]).write(to: url)
}
try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))
var images: [[String: String]] = [["filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]]
try render(1024, mac: false).write(to: iconSet.appendingPathComponent("ios-1024.png"))
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "mac-\(points)@\(scale)x.png"
        try render(points * scale, mac: true).write(to: iconSet.appendingPathComponent(name))
        images.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
try writeJSON(["images": images, "info": info], to: iconSet.appendingPathComponent("Contents.json"))
