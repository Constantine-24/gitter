// Draws Gitter's app icon and writes it into an asset catalog's AppIcon set.
//
// Two ivory corners enclose an ultramarine square on a midnight tile. The tile
// uses Apple's continuous rounded rectangle on the macOS icon grid. Draw each
// size directly in sRGB, with heavier corners at 16 px and a pixel-aligned
// centre square at 16 and 32 px.
//
// Re-run it from the repository root after changing the drawing, and commit what it writes:
//
//     swift scripts/make-icon.swift Gitter/Assets.xcassets/AppIcon.appiconset
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: swift scripts/make-icon.swift <appiconset-folder>\n".utf8))
    exit(2)
}
let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

/// Draws the icon at `px` x `px` pixels and returns it as PNG data.
func render(px: Int) -> Data {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    func bitmap() -> CGContext {
        CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4, space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }
    let ctx = bitmap()
    let canvas = CGRect(x: 0, y: 0, width: px, height: px)
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(px))
    ctx.scaleBy(x: CGFloat(px) / 1024, y: -CGFloat(px) / 1024)
    func color(_ hex: UInt32) -> CGColor {
        CGColor(colorSpace: srgb, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255,
                                               CGFloat(hex & 255) / 255, 1])!
    }

    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    ctx.setFillColor(color(0x161C2C))
    ctx.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))

    // Corner coordinates are fractions of the tile, measured from its top left.
    ctx.saveGState()
    ctx.translateBy(x: body.minX, y: body.minY)
    ctx.scaleBy(x: body.width, y: body.height)
    let corner = CGMutablePath()
    corner.move(to: CGPoint(x: 0.47, y: 0.235))
    corner.addLine(to: CGPoint(x: 0.30, y: 0.235))
    corner.addQuadCurve(to: CGPoint(x: 0.23, y: 0.305), control: CGPoint(x: 0.23, y: 0.235))
    corner.addLine(to: CGPoint(x: 0.23, y: 0.58))
    ctx.setStrokeColor(color(0xF8F7F1))
    ctx.setLineWidth(px == 16 ? 0.119 : 0.10)
    ctx.setLineCap(.round)
    ctx.addPath(corner)
    ctx.strokePath()

    var halfTurn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1, ty: 1)
    ctx.addPath(corner.copy(using: &halfTurn)!)
    ctx.strokePath()
    ctx.restoreGState()

    let pixelsPerUnit = CGFloat(px) / 1024
    let nominalSide = body.width * 0.23
    let side = px <= 32 ? (nominalSide * pixelsPerUnit / 2).rounded() * 2 / pixelsPerUnit : nominalSide
    ctx.setFillColor(color(0x2847D6))
    ctx.fill(CGRect(x: body.midX - side / 2, y: body.midY - side / 2, width: side, height: side))

    ctx.restoreGState()

    // Apply the continuous-corner silhouette to the finished artwork as an alpha mask.
    let mask = bitmap()
    mask.translateBy(x: 0, y: CGFloat(px))
    mask.scaleBy(x: pixelsPerUnit, y: -pixelsPerUnit)
    mask.addPath(RoundedRectangle(cornerRadius: 185, style: .continuous).path(in: body).cgPath)
    mask.fillPath()
    ctx.setBlendMode(.destinationIn)
    ctx.draw(mask.makeImage()!, in: canvas)

    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(destination))
    return data as Data
}

// (points, scale) for each file the macOS AppIcon set lists.
let slots: [(pt: Int, scale: Int)] = [
    (16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2),
]

var pngs: [Int: Data] = [:]      // one drawing per pixel size
var images: [[String: String]] = []
for slot in slots {
    let px = slot.pt * slot.scale
    if pngs[px] == nil { pngs[px] = render(px: px) }
    let name = "icon_\(slot.pt)x\(slot.pt)" + (slot.scale == 2 ? "@2x" : "") + ".png"
    try pngs[px]!.write(to: folder.appendingPathComponent(name))
    images.append(["filename": name, "idiom": "mac", "scale": "\(slot.scale)x", "size": "\(slot.pt)x\(slot.pt)"])
}

let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: folder.appendingPathComponent("Contents.json"))
print("wrote \(slots.count) icons for \(pngs.count) pixel sizes into \(folder.path)")
