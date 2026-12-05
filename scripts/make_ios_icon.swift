// Renders the 1024×1024 icon of the iPhone app (PicEdit Mask).  Usage: swift scripts/make_ios_icon.swift out.png
// Design: the Mac icon's sunset photo print (upright) on graphite, with a person in it hidden under a mosaic.
// Full-bleed and opaque, as iOS wants (the system rounds the corners).
import AppKit

let S = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-ios.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func col(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}
func grad(_ colors: [CGColor], _ locs: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}
func linear(_ colors: [CGColor], _ locs: [CGFloat]?, from: CGPoint, to: CGPoint) {
    c.drawLinearGradient(grad(colors, locs), start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ colors: [CGColor], _ locs: [CGFloat]?, at p: CGPoint, r: CGFloat) {
    c.drawRadialGradient(grad(colors, locs), startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: [.drawsBeforeStartLocation])
}

// ── graphite background (full bleed) ────────────────────────────────
linear([col(0x3A3B41), col(0x1A1B1F), col(0x08090B)], [0, 0.5, 1], from: CGPoint(x: 512, y: 1024), to: CGPoint(x: 512, y: 0))
radial([col(0xFFFFFF, 0.08), col(0xFFFFFF, 0)], nil, at: CGPoint(x: 512, y: 780), r: 600)

// ── photo print ─────────────────────────────────────────────────────
c.saveGState()
c.translateBy(x: 512, y: 500)   // upright, not tilted
let photo = CGRect(x: -400, y: -330, width: 800, height: 660)
let card = CGPath(roundedRect: photo, cornerWidth: 16, cornerHeight: 16, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 10, height: -28), blur: 50, color: col(0, 0.65))
c.addPath(card); c.setFillColor(col(0xF4F1EA)); c.fillPath()
c.restoreGState()
c.saveGState()
c.addPath(card); c.clip()
linear([col(0xFFFFFF), col(0xE9E4DA)], nil, from: CGPoint(x: 0, y: photo.maxY), to: CGPoint(x: 0, y: photo.minY))
c.restoreGState()

let pic = photo.insetBy(dx: 18, dy: 18)
c.saveGState()
c.addRect(pic); c.clip()
let horizon = pic.minY + pic.height * 0.34
// sky
linear([col(0x0F3FC8), col(0x3D7BFF), col(0xFF6F61), col(0xFFA53D), col(0xFFE08A)], [0, 0.38, 0.7, 0.9, 1],
       from: CGPoint(x: 0, y: pic.maxY), to: CGPoint(x: 0, y: horizon))
// sun
let sun = CGPoint(x: pic.minX + pic.width * 0.78, y: horizon + 190)
radial([col(0xFFFBEA, 1), col(0xFFC24A, 0.8), col(0xFF8A3D, 0)], [0, 0.22, 1], at: sun, r: 300)
c.saveGState()
c.setShadow(offset: .zero, blur: 30, color: col(0xFFF1C8, 1))
c.setFillColor(col(0xFFFBEE)); c.fillEllipse(in: CGRect(x: sun.x - 38, y: sun.y - 38, width: 76, height: 76))
c.restoreGState()
// far mountains
c.setFillColor(col(0x7B5FC4))
c.move(to: CGPoint(x: pic.minX, y: horizon))
for (fx, h) in [(0.0, 40.0), (0.22, 60), (0.38, 96), (0.5, 124), (0.58, 146), (0.66, 110), (0.8, 68), (1, 46)] as [(CGFloat, CGFloat)] {
    c.addLine(to: CGPoint(x: pic.minX + pic.width * fx, y: horizon + h))
}
c.addLine(to: CGPoint(x: pic.maxX, y: horizon)); c.closePath(); c.fillPath()
// near mountains
let nearPath = CGMutablePath()
nearPath.move(to: CGPoint(x: pic.minX, y: horizon))
for (fx, h) in [(0.0, 30.0), (0.18, 60), (0.32, 120), (0.4, 152), (0.47, 124), (0.58, 64), (0.74, 36), (1, 26)] as [(CGFloat, CGFloat)] {
    nearPath.addLine(to: CGPoint(x: pic.minX + pic.width * fx, y: horizon + h))
}
nearPath.addLine(to: CGPoint(x: pic.maxX, y: horizon)); nearPath.closeSubpath()
c.saveGState()
c.addPath(nearPath); c.clip()
linear([col(0x3B1F55), col(0x120A20)], nil, from: CGPoint(x: 0, y: horizon + 150), to: CGPoint(x: 0, y: horizon))
c.restoreGState()
// lake
c.saveGState()
c.addRect(CGRect(x: pic.minX, y: pic.minY, width: pic.width, height: horizon - pic.minY)); c.clip()
linear([col(0xFFA36B), col(0xB55FA8), col(0x14246E)], [0, 0.35, 1], from: CGPoint(x: 0, y: horizon), to: CGPoint(x: 0, y: pic.minY))
c.saveGState()
c.translateBy(x: 0, y: 2 * horizon); c.scaleBy(x: 1, y: -1)
c.addPath(nearPath); c.setFillColor(col(0x120A20, 0.7)); c.fillPath()
c.restoreGState()
c.restoreGState()

// ── the person, hidden under a mosaic ───────────────────────────────
// head and shoulders standing in front of the lake, cut off by the bottom of the picture
let px = pic.minX + pic.width * 0.36
let headR: CGFloat = 82
let headC = CGPoint(x: px, y: pic.minY + 372)
let head = CGPath(ellipseIn: CGRect(x: headC.x - headR, y: headC.y - headR * 1.08, width: 2 * headR, height: 2 * headR * 1.12), transform: nil)
// neck and shoulders
let body = CGMutablePath()
let sw: CGFloat = 210, top = headC.y - headR - 28
body.move(to: CGPoint(x: px - 36, y: headC.y - headR + 6))
body.addLine(to: CGPoint(x: px - 40, y: top + 6))
body.addCurve(to: CGPoint(x: px - sw, y: top - 120), control1: CGPoint(x: px - 150, y: top - 4), control2: CGPoint(x: px - sw + 6, y: top - 40))
body.addLine(to: CGPoint(x: px - sw - 20, y: pic.minY - 10))
body.addLine(to: CGPoint(x: px + sw + 20, y: pic.minY - 10))
body.addLine(to: CGPoint(x: px + sw, y: top - 120))
body.addCurve(to: CGPoint(x: px + 40, y: top + 6), control1: CGPoint(x: px + sw - 6, y: top - 40), control2: CGPoint(x: px + 150, y: top - 4))
body.addLine(to: CGPoint(x: px + 36, y: headC.y - headR + 6))
body.closeSubpath()
let person = head.union(body)   // one outline, no seam at the neck

c.saveGState()
c.addPath(person); c.clip()
// big tiles in the dusk colours behind them, each a little different
let tile: CGFloat = 44
let palette: [UInt32] = [0x2B1D4A, 0x3A2560, 0x4B2F6E, 0x5E3A7C, 0x7B4A86, 0x9A5A8A, 0x24183F, 0x6C4A9A]
var seed: UInt32 = 7
func rnd() -> Int { seed = seed &* 1103515245 &+ 12345; return Int((seed >> 16) & 0x7fff) }
var y = pic.minY - 20
while y < headC.y + headR * 1.3 {
    var x = px - sw - 40
    while x < px + sw + 40 {
        // lighter towards the top, where the sky is
        let t = max(0, min(1, (y - pic.minY) / 480))
        let i = min(palette.count - 1, rnd() % 4 + Int(t * 4))
        c.setFillColor(col(palette[i])); c.fill(CGRect(x: x, y: y, width: tile, height: tile))
        x += tile
    }
    y += tile
}
// the tile seams
c.setStrokeColor(col(0x000000, 0.18)); c.setLineWidth(2)
var gx = px - sw - 40
while gx < px + sw + 40 { c.move(to: CGPoint(x: gx, y: pic.minY - 20)); c.addLine(to: CGPoint(x: gx, y: pic.maxY)); gx += tile }
var gy = pic.minY - 20
while gy < pic.maxY { c.move(to: CGPoint(x: pic.minX, y: gy)); c.addLine(to: CGPoint(x: pic.maxX, y: gy)); gy += tile }
c.strokePath()
c.restoreGState()
// the selection outline (the app's red)
c.saveGState()
c.setShadow(offset: .zero, blur: 18, color: col(0xFF4545, 0.9))
c.addPath(person); c.setStrokeColor(col(0xFF4D4D)); c.setLineWidth(9); c.setLineJoin(.round); c.strokePath()
c.restoreGState()

// vignette
radial([col(0, 0), col(0, 0.25)], [0.55, 1], at: CGPoint(x: pic.midX, y: pic.midY), r: pic.width * 0.66)
c.restoreGState() // picture clip
c.setStrokeColor(col(0, 0.18)); c.setLineWidth(2); c.stroke(pic)
// gloss across the print
c.saveGState()
c.addPath(card); c.clip()
c.move(to: CGPoint(x: photo.minX, y: photo.maxY)); c.addLine(to: CGPoint(x: photo.minX + 360, y: photo.maxY))
c.addLine(to: CGPoint(x: photo.minX + 110, y: photo.minY)); c.addLine(to: CGPoint(x: photo.minX, y: photo.minY)); c.closePath()
c.clip()
linear([col(0xFFFFFF, 0.16), col(0xFFFFFF, 0)], nil, from: CGPoint(x: photo.minX, y: photo.maxY), to: CGPoint(x: photo.minX + 260, y: photo.midY))
c.restoreGState()
c.restoreGState() // photo transform

let img = c.makeImage()!
try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
