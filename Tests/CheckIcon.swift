import AppKit

// Read the app as AppKit will at launch, not the input iconset or Finder cache.
func fail(_ reason:String) -> Never {
    FileHandle.standardError.write(Data("图标检查失败　\(reason)\n".utf8))
    exit(1)
}

guard CommandLine.arguments.count == 2,
      let bundle = Bundle(url:URL(fileURLWithPath:CommandLine.arguments[1])),
      let name = bundle.object(forInfoDictionaryKey:"CFBundleIconFile") as? String,
      name == "Orbit.icns",let url = bundle.url(forResource:name,withExtension:nil),
      let icon = NSImage(contentsOf:url),icon.isValid else {
    fail("请检查 Info.plist 和 Contents/Resources/Orbit.icns")
}

let images = icon.representations.compactMap { $0 as? NSBitmapImageRep }
for points in [16,32,128,256,512] {
    for scale in [1,2] {
        let width = points*scale
        let label = "\(points) pt @\(scale)x"
        guard let rep = images.first(where:{
            $0.size == NSSize(width:points,height:points) && $0.pixelsWide == width && $0.pixelsHigh == width
        }) else {fail("缺少 \(label)")}
        // Check the transparent corner and the teal arc of the approved artwork.
        guard rep.hasAlpha,let corner = rep.colorAt(x:0,y:0),corner.alphaComponent < 0.02,
              let arc = rep.colorAt(x:width*4/10,y:width*4/10)?.usingColorSpace(.sRGB),
              arc.alphaComponent > 0.98,arc.greenComponent-arc.redComponent > 0.3 else {
            fail("\(label) 未能读出海湾图案或透明边缘")
        }
    }
}
print("海湾图标检查通过，包含 16–512 pt 的 1x 和 2x 共 10 个规格")
