// Run from the repository root. All drawing coordinates refer to the approved 1254 px C study.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let input = URL(fileURLWithPath: "Design/IconStudies/Orbit-palette-C.png")
let output = URL(fileURLWithPath: ".build/Orbit.iconset", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
guard let source = CGImageSourceCreateWithURL(input as CFURL, nil),
      let art = CGImageSourceCreateImageAtIndex(source, 0, nil),
      art.width == 1254, art.height == 1254 else {
    fatalError("请检查海湾图标母版尺寸及裁切坐标")
}
let crop = CGRect(x: 102, y: 105, width: 1049, height: 1049)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func canvas(_ pixels: Int) -> CGContext {
    let c = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    return c
}

// Keep the hierarchy visible when the original 2 px separators become subpixel.
// Only reinforce existing boundaries, leaving the fine subdivisions to antialias away.
func separators(_ c: CGContext, pixels: Int, scale: CGFloat) {
    let width = max(0, 0.62 / scale - 2)
    guard width > 0 else { return }
    c.setStrokeColor(gray: 1, alpha: 0.73)
    c.setLineWidth(width)
    c.move(to: CGPoint(x: 675, y: 360))
    c.addLine(to: CGPoint(x: 854, y: 440))
    c.move(to: CGPoint(x: 413, y: 666))
    c.addLine(to: CGPoint(x: 817, y: 630))
    c.move(to: CGPoint(x: 675, y: 360))
    c.addCurve(to: CGPoint(x: 616, y: 618), control1: CGPoint(x: 636, y: 440), control2: CGPoint(x: 615, y: 525))
    c.addCurve(to: CGPoint(x: 956, y: 1152), control1: CGPoint(x: 616, y: 849), control2: CGPoint(x: 753, y: 1051))
    c.move(to: CGPoint(x: 420, y: 720))
    c.addCurve(to: CGPoint(x: 667, y: 1161), control1: CGPoint(x: 444, y: 893), control2: CGPoint(x: 534, y: 1044))
    c.strokePath()
    if pixels >= 32 {
        c.setLineWidth(width * 0.65)
        c.strokeLineSegments(between: [
            CGPoint(x: 762, y: 223), CGPoint(x: 913, y: 341),
            CGPoint(x: 426, y: 458), CGPoint(x: 629, y: 493),
            CGPoint(x: 262, y: 884), CGPoint(x: 448, y: 829),
            CGPoint(x: 322, y: 1027), CGPoint(x: 496, y: 941)
        ])
    }
}

func render(_ pixels: Int) -> CGImage {
    let side = CGFloat(pixels)
    let face: CGFloat
    switch pixels {
    case 16, 32, 64: face = side * 0.875
    case 128, 256: face = side * 0.8125
    default: face = side * 824 / 1024
    }
    let oversample = min(8, 1024 / pixels)
    let c = canvas(pixels * oversample)
    c.scaleBy(x: CGFloat(oversample), y: CGFloat(oversample))
    let pad = (side - face) / 2
    let rect = CGRect(x: pad, y: pad, width: face, height: face)
    let mask = CGPath(roundedRect: rect, cornerWidth: face/4, cornerHeight: face/4, transform: nil)
    // Clip away the presentation backdrop. The white tile, haze and colors come from the artwork.
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -side/100), blur: side/50, color: CGColor(gray: 0, alpha: 0.20))
    c.setFillColor(gray: 1, alpha: 1)
    c.addPath(mask)
    c.fillPath()
    c.restoreGState()
    c.addPath(mask)
    c.clip()
    let scale = face / crop.width
    c.translateBy(x: rect.minX - crop.minX * scale, y: rect.maxY + crop.minY * scale)
    c.scaleBy(x: scale, y: -scale)
    c.saveGState()
    c.translateBy(x: 0, y: CGFloat(art.height))
    c.scaleBy(x: 1, y: -1)
    c.draw(art, in: CGRect(x: 0, y: 0, width: art.width, height: art.height))
    c.restoreGState()
    separators(c, pixels: pixels, scale: scale)
    let image = c.makeImage()!
    if oversample == 1 { return image }
    let small = canvas(pixels)
    small.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    return small.makeImage()!
}

var images = [Int: CGImage]()
for points in [16, 32, 128, 256, 512] {
    for density in [1, 2] {
        let pixels = points * density
        let image = images[pixels] ?? render(pixels)
        images[pixels] = image
        let filename = "icon_\(points)x\(points)\(density == 2 ? "@2x" : "").png"
        let dest = CGImageDestinationCreateWithURL(output.appendingPathComponent(filename) as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, nil)
        precondition(CGImageDestinationFinalize(dest), "无法写入 \(filename)")
    }
}
