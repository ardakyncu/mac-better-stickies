// Draws the app icon, a yellow note with the pad's strip on top, as a 1024 x 1024 PNG.
// usage: make-icon output.png
import AppKit

let space = CGColorSpace(name: CGColorSpace.sRGB)!, ink: UInt32 = 0x1c1c1e
func colour(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius, cornerHeight: radius, transform: nil)
}
let g = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
g.translateBy(x: 0, y: 1024); g.scaleBy(x: 1, y: -1) // The origin is at the top left.

// The note, with a soft shadow.
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: colour(0, 0.3))
g.beginTransparencyLayer(auxiliaryInfo: nil)
g.addPath(box(100, 100, 824, 824, 185)); g.clip()
let paper = CGGradient(colorsSpace: space, colors: [colour(0xffea80), colour(0xffd93d)] as CFArray, locations: [0, 1])!
g.drawLinearGradient(paper, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
g.endTransparencyLayer()
g.restoreGState()

func fill(_ path: CGPath, _ alpha: CGFloat) { g.addPath(path); g.setFillColor(colour(ink, alpha)); g.fillPath() }
fill(box(422, 196, 180, 34, 17), 0.82) // the strip
g.setStrokeColor(colour(ink)); g.setLineWidth(46); g.setLineCap(.round); g.setLineJoin(.round)
g.addLines(between: [CGPoint(x: 268, y: 500), CGPoint(x: 312, y: 544), CGPoint(x: 390, y: 456)]); g.strokePath() // a tick
fill(box(462, 478, 300, 44, 22), 1)
fill(box(268, 648, 494, 44, 22), 0.32)

try! NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
