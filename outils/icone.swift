// Dessine l'icône de Photo Sort (1024 px) : trois photos en éventail sur un fond indigo, un cœur et une croix.
//   swiftc outils/icone.swift -o build/icone && build/icone build/icone.png
import AppKit

let taille: CGFloat = 1024
let image = NSImage(size: NSSize(width: taille, height: taille))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

// fond : carré arrondi façon macOS, dégradé indigo → violet
let marge: CGFloat = 100
let fond = CGRect(x: marge, y: marge, width: taille - 2 * marge, height: taille - 2 * marge)
let chemin = CGPath(roundedRect: fond, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
ctx.addPath(chemin); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(chemin); ctx.clip()
let degrade = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
    NSColor(calibratedRed: 0.36, green: 0.30, blue: 0.95, alpha: 1).cgColor,
    NSColor(calibratedRed: 0.62, green: 0.27, blue: 0.86, alpha: 1).cgColor,
] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(degrade, start: CGPoint(x: fond.minX, y: fond.maxY), end: CGPoint(x: fond.maxX, y: fond.minY), options: [])
ctx.restoreGState()

// une photo : cadre blanc, ciel, soleil, montagnes
func photo(centre: CGPoint, angle: CGFloat, ciel: (NSColor, NSColor), opacite: CGFloat) {
    ctx.saveGState()
    ctx.translateBy(x: centre.x, y: centre.y)
    ctx.rotate(by: angle * .pi / 180)
    ctx.setAlpha(opacite)
    let l: CGFloat = 400, h: CGFloat = 480
    let cadre = CGRect(x: -l / 2, y: -h / 2, width: l, height: h)
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.addPath(CGPath(roundedRect: cadre, cornerWidth: 34, cornerHeight: 34, transform: nil))
    ctx.setFillColor(NSColor.white.cgColor); ctx.fillPath()
    ctx.setShadow(offset: .zero, blur: 0)
    let vue = cadre.insetBy(dx: 26, dy: 26).offsetBy(dx: 0, dy: 0)
    let vueChemin = CGPath(roundedRect: vue, cornerWidth: 18, cornerHeight: 18, transform: nil)
    ctx.saveGState()
    ctx.addPath(vueChemin); ctx.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [ciel.0.cgColor, ciel.1.cgColor] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: vue.maxY), end: CGPoint(x: 0, y: vue.minY), options: [])
    ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.85, blue: 0.35, alpha: 1).cgColor)
    ctx.fillEllipse(in: CGRect(x: vue.maxX - 140, y: vue.maxY - 140, width: 86, height: 86))
    ctx.setFillColor(NSColor(calibratedRed: 0.18, green: 0.45, blue: 0.40, alpha: 1).cgColor)
    ctx.move(to: CGPoint(x: vue.minX - 20, y: vue.minY))
    ctx.addLine(to: CGPoint(x: vue.minX + 110, y: vue.minY + 170))
    ctx.addLine(to: CGPoint(x: vue.minX + 190, y: vue.minY + 90))
    ctx.addLine(to: CGPoint(x: vue.minX + 270, y: vue.minY + 210))
    ctx.addLine(to: CGPoint(x: vue.maxX + 20, y: vue.minY + 40))
    ctx.addLine(to: CGPoint(x: vue.maxX + 20, y: vue.minY))
    ctx.closePath(); ctx.fillPath()
    ctx.restoreGState()
    ctx.restoreGState()
}

photo(centre: CGPoint(x: 410, y: 545), angle: 16, ciel: (NSColor(calibratedRed: 0.98, green: 0.55, blue: 0.45, alpha: 1), NSColor(calibratedRed: 0.99, green: 0.80, blue: 0.55, alpha: 1)), opacite: 1)
photo(centre: CGPoint(x: 614, y: 545), angle: -16, ciel: (NSColor(calibratedRed: 0.35, green: 0.70, blue: 0.95, alpha: 1), NSColor(calibratedRed: 0.70, green: 0.88, blue: 0.99, alpha: 1)), opacite: 1)
photo(centre: CGPoint(x: 512, y: 520), angle: 0, ciel: (NSColor(calibratedRed: 0.30, green: 0.62, blue: 0.98, alpha: 1), NSColor(calibratedRed: 0.62, green: 0.85, blue: 1.0, alpha: 1)), opacite: 1)

// pastilles : croix rouge à gauche, cœur vert à droite
func pastille(_ centre: CGPoint, _ couleur: NSColor, _ symbole: String) {
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: NSColor.black.withAlphaComponent(0.3).cgColor)
    ctx.setFillColor(couleur.cgColor)
    ctx.fillEllipse(in: CGRect(x: centre.x - 78, y: centre.y - 78, width: 156, height: 156))
    ctx.restoreGState()
    let config = NSImage.SymbolConfiguration(pointSize: 80, weight: .heavy).applying(.init(paletteColors: [.white]))
    if let s = NSImage(systemSymbolName: symbole, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let r = CGRect(x: centre.x - s.size.width / 2, y: centre.y - s.size.height / 2, width: s.size.width, height: s.size.height)
        s.draw(in: r)
    }
}
pastille(CGPoint(x: 268, y: 250), NSColor(calibratedRed: 0.95, green: 0.27, blue: 0.30, alpha: 1), "xmark")
pastille(CGPoint(x: 756, y: 250), NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.40, alpha: 1), "heart.fill")

image.unlockFocus()
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
let png = rep.representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
