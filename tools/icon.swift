// Draws the icon of Photo Sort: a photo sliding to the right, the gesture for keeping.
//   swiftc tools/icon.swift -o build/icon && build/icon AppIcon.icns     (or a .png name just to see the picture)
import AppKit
import SwiftUI

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
func roundedRect(_ r: CGRect, _ radius: CGFloat) -> CGPath { RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: r).cgPath }
func inside(_ p: CGPath, _ f: () -> Void) { ctx.saveGState(); ctx.addPath(p); ctx.clip(); f(); ctx.restoreGState() }
func gradient(_ l: [(UInt32, CGFloat)], from a: CGFloat, to b: CGFloat) {
    let g = CGGradient(colorsSpace: srgb, colors: l.map { color($0.0) } as CFArray, locations: l.map(\.1))!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: a), end: CGPoint(x: 0, y: b), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func fillWithShadow(_ p: CGPath, _ c: CGColor, down: CGFloat, blur: CGFloat, opacity: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -down), blur: blur, color: color(0, opacity))
    ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
    ctx.restoreGState()
}
func card(_ x: CGFloat, _ y: CGFloat, angle: CGFloat, scale: CGFloat = 1, _ f: (CGRect, CGPath) -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: x, y: y); ctx.rotate(by: angle * .pi / 180); ctx.scaleBy(x: scale, y: scale)
    let r = CGRect(x: -235, y: -300, width: 470, height: 600)
    f(r, roundedRect(r, 74))
    ctx.restoreGState()
}

// background: the shape of Mac icons, almost black, with a light edge so that it stays visible on a dark Dock
let bodyRect = CGRect(x: 100, y: 100, width: 824, height: 824), plate = roundedRect(bodyRect, 185)
fillWithShadow(plate, color(0x1B1A24), down: 12, blur: 28, opacity: 0.35)
inside(plate) {
    gradient([(0x47445A, 0), (0x1A1923, 1)], from: 924, to: 100)

    // where it was: two traces
    for (x, y, angle, e, a) in [(396, 500, 6, 0.84, 0.11), (474, 506, -3, 0.92, 0.22)] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] {
        card(x, y, angle: angle, scale: e) { _, p in ctx.addPath(p); ctx.setFillColor(color(0xFFFFFF, a)); ctx.fillPath() }
    }

    // the photo: a sky, a sun, a hill
    card(576, 512, angle: -11) { r, p in
        fillWithShadow(p, color(0x2A2358), down: 14, blur: 46, opacity: 0.55)
        inside(p) {
            gradient([(0x4340A0, 0), (0xEC6480, 0.55), (0xFFBC62, 1)], from: r.maxY, to: r.minY + r.height * 0.2)
            let d = r.width * 0.42
            ctx.setFillColor(color(0xFFF3D4))
            ctx.fillEllipse(in: CGRect(x: r.midX - d / 2 + 30, y: r.minY + r.height * 0.32, width: d, height: d))
            ctx.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.42))
            ctx.addCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.27), control1: CGPoint(x: r.minX + r.width * 0.36, y: r.minY + r.height * 0.60),
                         control2: CGPoint(x: r.minX + r.width * 0.60, y: r.minY + r.height * 0.12))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: r.origin); ctx.closePath()
            ctx.setFillColor(color(0x2A2358)); ctx.fillPath()
        }
    }
    ctx.addPath(plate); ctx.setStrokeColor(color(0xFFFFFF, 0.16)); ctx.setLineWidth(6); ctx.strokePath()
}
let image = ctx.makeImage()!

func scaled(_ t: Int) -> CGImage {
    let c = CGContext(data: nil, width: t, height: t, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: t, height: t))
    return c.makeImage()!
}
func write(_ im: CGImage, _ u: URL) {
    let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, im, nil)
    CGImageDestinationFinalize(d)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
if output.pathExtension == "png" { write(image, output); exit(0) }
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(ProcessInfo.processInfo.processIdentifier).iconset")
try! FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for t in [16, 32, 128, 256, 512] {
    write(scaled(t), iconset.appendingPathComponent("icon_\(t)x\(t).png"))
    write(scaled(t * 2), iconset.appendingPathComponent("icon_\(t)x\(t)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try! p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: iconset)
exit(p.terminationStatus)
