// Dessine l'icône de Photo Sort : une photo qui glisse vers la droite, le geste pour garder.
//   swiftc outils/icone.swift -o build/icone && build/icone AppIcon.icns     (ou un nom en .png pour seulement voir l'image)
import AppKit
import SwiftUI

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func couleur(_ h: UInt32, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a) }
func coins(_ r: CGRect, _ rayon: CGFloat) -> CGPath { RoundedRectangle(cornerRadius: rayon, style: .continuous).path(in: r).cgPath }
func dans(_ p: CGPath, _ f: () -> Void) { ctx.saveGState(); ctx.addPath(p); ctx.clip(); f(); ctx.restoreGState() }
func degrade(_ l: [(UInt32, CGFloat)], de a: CGFloat, a b: CGFloat) {
    let g = CGGradient(colorsSpace: srgb, colors: l.map { couleur($0.0) } as CFArray, locations: l.map(\.1))!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: a), end: CGPoint(x: 0, y: b), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func remplirOmbre(_ p: CGPath, _ c: CGColor, bas: CGFloat, flou: CGFloat, force: CGFloat) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -bas), blur: flou, color: couleur(0, force))
    ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
    ctx.restoreGState()
}
func carte(_ x: CGFloat, _ y: CGFloat, angle: CGFloat, echelle: CGFloat = 1, _ f: (CGRect, CGPath) -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: x, y: y); ctx.rotate(by: angle * .pi / 180); ctx.scaleBy(x: echelle, y: echelle)
    let r = CGRect(x: -235, y: -300, width: 470, height: 600)
    f(r, coins(r, 74))
    ctx.restoreGState()
}

// fond : la forme des icônes du Mac, presque noire, avec un filet clair pour rester visible sur un Dock sombre
let corps = CGRect(x: 100, y: 100, width: 824, height: 824), fond = coins(corps, 185)
remplirOmbre(fond, couleur(0x1B1A24), bas: 12, flou: 28, force: 0.35)
dans(fond) {
    degrade([(0x47445A, 0), (0x1A1923, 1)], de: 924, a: 100)

    // là où elle était : deux traces
    for (x, y, angle, e, a) in [(396, 500, 6, 0.84, 0.11), (474, 506, -3, 0.92, 0.22)] as [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] {
        carte(x, y, angle: angle, echelle: e) { _, p in ctx.addPath(p); ctx.setFillColor(couleur(0xFFFFFF, a)); ctx.fillPath() }
    }

    // la photo : un ciel, un soleil, une colline
    carte(576, 512, angle: -11) { r, p in
        remplirOmbre(p, couleur(0x2A2358), bas: 14, flou: 46, force: 0.55)
        dans(p) {
            degrade([(0x4340A0, 0), (0xEC6480, 0.55), (0xFFBC62, 1)], de: r.maxY, a: r.minY + r.height * 0.2)
            let d = r.width * 0.42
            ctx.setFillColor(couleur(0xFFF3D4))
            ctx.fillEllipse(in: CGRect(x: r.midX - d / 2 + 30, y: r.minY + r.height * 0.32, width: d, height: d))
            ctx.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.42))
            ctx.addCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * 0.27), control1: CGPoint(x: r.minX + r.width * 0.36, y: r.minY + r.height * 0.60),
                         control2: CGPoint(x: r.minX + r.width * 0.60, y: r.minY + r.height * 0.12))
            ctx.addLine(to: CGPoint(x: r.maxX, y: r.minY)); ctx.addLine(to: r.origin); ctx.closePath()
            ctx.setFillColor(couleur(0x2A2358)); ctx.fillPath()
        }
    }
    ctx.addPath(fond); ctx.setStrokeColor(couleur(0xFFFFFF, 0.16)); ctx.setLineWidth(6); ctx.strokePath()
}
let image = ctx.makeImage()!

func reduire(_ t: Int) -> CGImage {
    let c = CGContext(data: nil, width: t, height: t, bitsPerComponent: 8, bytesPerRow: 0, space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .high
    c.draw(image, in: CGRect(x: 0, y: 0, width: t, height: t))
    return c.makeImage()!
}
func ecrire(_ im: CGImage, _ u: URL) {
    let d = CGImageDestinationCreateWithURL(u as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(d, im, nil)
    CGImageDestinationFinalize(d)
}

let sortie = URL(fileURLWithPath: CommandLine.arguments[1])
if sortie.pathExtension == "png" { ecrire(image, sortie); exit(0) }
let jeu = FileManager.default.temporaryDirectory.appendingPathComponent("PhotoSort-\(ProcessInfo.processInfo.processIdentifier).iconset")
try! FileManager.default.createDirectory(at: jeu, withIntermediateDirectories: true)
for t in [16, 32, 128, 256, 512] {
    ecrire(reduire(t), jeu.appendingPathComponent("icon_\(t)x\(t).png"))
    ecrire(reduire(t * 2), jeu.appendingPathComponent("icon_\(t)x\(t)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", jeu.path, "-o", sortie.path]
try! p.run(); p.waitUntilExit()
try? FileManager.default.removeItem(at: jeu)
exit(p.terminationStatus)
