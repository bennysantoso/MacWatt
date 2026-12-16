// Generate the Finder icon locally from vector paths.
import AppKit
let output = URL(fileURLWithPath: CommandLine.arguments[1])
func chunk(_ kind: String, _ payload: Data) -> Data {
    var result = Data(kind.utf8)
    var bytes = UInt32(payload.count+8).bigEndian
    withUnsafeBytes(of: &bytes) { result.append(contentsOf: $0) }
    result.append(payload)
    return result
}
var contents = Data()
for (size, tags) in [(16,["icp4","ic11"]), (32,["icp5","ic12"]), (128,["ic07","ic13"]), (256,["ic08","ic14"]), (512,["ic09","ic10"])] {
    for scale in [1, 2] {
        let pixels = size * scale
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil, pixelsWide:pixels, pixelsHigh:pixels,
            bitsPerSample:8, samplesPerPixel:4, hasAlpha:true, isPlanar:false,
            colorSpaceName:.deviceRGB, bytesPerRow:0, bitsPerPixel:0)!
        let ctx = NSGraphicsContext(bitmapImageRep:bitmap)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        let k = CGFloat(pixels)/100
        ctx.cgContext.scaleBy(x:k,y:k)
        let tile = NSBezierPath(roundedRect:NSRect(x:6,y:6,width:88,height:88),xRadius:21,yRadius:21)
        let ink = NSColor(srgbRed:0.035,green:0.09,blue:0.16,alpha:1)
        let teal = NSColor(srgbRed:0.08,green:0.32,blue:0.37,alpha:1)
        NSGradient(starting:ink,ending:teal)!.draw(in:tile,angle:55)
        let bolt = NSBezierPath()
        bolt.move(to:NSPoint(x:58,y:84))
        for (x,y) in [(26,44),(46,44),(40,16),(74,57),(54,57)] {
            bolt.line(to:NSPoint(x:x,y:y))
        }
        bolt.close()
        NSGradient(starting:.systemCyan,ending:NSColor(srgbRed:0.47,green:1,blue:0.72,alpha:1))!.draw(in:bolt,angle:90)
        ctx.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        contents.append(chunk(tags[scale-1],bitmap.representation(using:.png,properties:[:])!))
    }
}
try chunk("icns",contents).write(to:output)
