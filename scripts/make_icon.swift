// Renders the 1024×1024 app icon PNG.  Usage: swift scripts/make_icon.swift out.png
// Design: a photo print (sunset landscape) framed by two polished-metal crop rulers on a graphite squircle.
import AppKit

let S = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let c = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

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

// ── background squircle ─────────────────────────────────────────────
let bgRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircle = CGPath(roundedRect: bgRect, cornerWidth: 185, cornerHeight: 185, transform: nil)
c.saveGState()
c.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: col(0, 0.45))
c.addPath(squircle); c.setFillColor(col(0x18191C)); c.fillPath()
c.restoreGState()

c.saveGState()
c.addPath(squircle); c.clip()
// graphite
linear([col(0x46474D), col(0x26272B), col(0x111215)], [0, 0.5, 1], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))
radial([col(0xFFFFFF, 0.07), col(0xFFFFFF, 0)], nil, at: CGPoint(x: 512, y: 760), r: 520)

// ── squircle rim light ──────────────────────────────────────────────
c.saveGState()
c.addPath(squircle)
c.setLineWidth(6)
c.replacePathWithStrokedPath(); c.clip()
linear([col(0xFFFFFF, 0.28), col(0xFFFFFF, 0.02)], nil, from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 500))
c.restoreGState()


// ── photo print ─────────────────────────────────────────────────────
c.saveGState()
c.translateBy(x: 512, y: 512)
c.rotate(by: -6 * .pi / 180)
let photo = CGRect(x: -410, y: -280, width: 820, height: 560)
// soft contact shadow
c.saveGState()
c.setShadow(offset: CGSize(width: 10, height: -26), blur: 46, color: col(0, 0.6))
c.addPath(CGPath(roundedRect: photo, cornerWidth: 14, cornerHeight: 14, transform: nil))
c.setFillColor(col(0xF4F1EA)); c.fillPath()
c.restoreGState()
// paper
c.saveGState()
c.addPath(CGPath(roundedRect: photo, cornerWidth: 14, cornerHeight: 14, transform: nil)); c.clip()
linear([col(0xFFFFFF), col(0xE9E4DA)], nil, from: CGPoint(x: 0, y: photo.maxY), to: CGPoint(x: 0, y: photo.minY))
c.restoreGState()

// picture area
let pic = photo.insetBy(dx: 14, dy: 14)
c.saveGState()
c.addRect(pic); c.clip()
let horizon = pic.minY + pic.height * 0.36
// sky
linear([col(0x203A7A), col(0x4D6FC4), col(0xC77FA0), col(0xFFB36B), col(0xFFD79A)], [0, 0.35, 0.68, 0.9, 1],
       from: CGPoint(x: 0, y: pic.maxY), to: CGPoint(x: 0, y: horizon))
// sun + glow
let sun = CGPoint(x: pic.minX + pic.width * 0.76, y: horizon + 165)
radial([col(0xFFF6DC, 1), col(0xFFC46B, 0.65), col(0xFF9A5A, 0)], [0, 0.22, 1], at: sun, r: 300)
c.saveGState()
c.setShadow(offset: .zero, blur: 30, color: col(0xFFF1C8, 1))
c.setFillColor(col(0xFFFBEE)); c.fillEllipse(in: CGRect(x: sun.x - 34, y: sun.y - 34, width: 68, height: 68))
c.restoreGState()
// soft, sunlit clouds (squashed radial blobs)
for (x, y, w, a) in [(pic.minX + 130, horizon + 250, 170.0, 0.55), (pic.minX + 210, horizon + 228, 120.0, 0.45),
                     (pic.minX + 420, horizon + 268, 150.0, 0.4), (pic.minX + 470, horizon + 250, 90.0, 0.35)] {
    c.saveGState()
    c.translateBy(x: x, y: y); c.scaleBy(x: 1, y: 0.16)
    radial([col(0xFFE6CF, a), col(0xFFC9A8, a * 0.5), col(0xFFC9A8, 0)], [0, 0.5, 1], at: .zero, r: w)
    c.restoreGState()
}
// far mountains
c.setFillColor(col(0x7C6C9E, 0.9))
c.move(to: CGPoint(x: pic.minX, y: horizon))
let far: [(CGFloat, CGFloat)] = [(0, 40), (0.22, 58), (0.38, 92), (0.5, 120), (0.58, 140), (0.66, 108), (0.8, 66), (1, 44)]
for (fx, h) in far { c.addLine(to: CGPoint(x: pic.minX + pic.width * fx, y: horizon + h)) }
c.addLine(to: CGPoint(x: pic.maxX, y: horizon)); c.closePath(); c.fillPath()
// near mountains with light on the ridges
let nearPath = CGMutablePath()
nearPath.move(to: CGPoint(x: pic.minX, y: horizon))
let near: [(CGFloat, CGFloat)] = [(0, 30), (0.18, 58), (0.32, 118), (0.4, 150), (0.47, 122), (0.58, 62), (0.74, 34), (1, 24)]
for (fx, h) in near { nearPath.addLine(to: CGPoint(x: pic.minX + pic.width * fx, y: horizon + h)) }
nearPath.addLine(to: CGPoint(x: pic.maxX, y: horizon)); nearPath.closeSubpath()
c.saveGState()
c.addPath(nearPath); c.clip()
linear([col(0x5B3F63), col(0x2A2440)], nil, from: CGPoint(x: 0, y: horizon + 150), to: CGPoint(x: 0, y: horizon))
linear([col(0xFF9A5A, 0.35), col(0xFF9A5A, 0)], nil, from: CGPoint(x: pic.maxX, y: horizon + 120), to: CGPoint(x: pic.minX + pic.width * 0.5, y: horizon))
c.restoreGState()
// lake reflecting the sky
c.saveGState()
c.addRect(CGRect(x: pic.minX, y: pic.minY, width: pic.width, height: horizon - pic.minY)); c.clip()
linear([col(0xE7A07A), col(0x8A6A9A), col(0x23305C)], [0, 0.35, 1], from: CGPoint(x: 0, y: horizon), to: CGPoint(x: 0, y: pic.minY))
// mountain reflection
c.saveGState()
c.translateBy(x: 0, y: 2 * horizon); c.scaleBy(x: 1, y: -1)
c.addPath(nearPath); c.setFillColor(col(0x2A2440, 0.55)); c.fillPath()
c.restoreGState()
c.restoreGState()
// vignette
radial([col(0, 0), col(0, 0.28)], [0.55, 1], at: CGPoint(x: pic.midX, y: pic.midY), r: pic.width * 0.62)
c.restoreGState()
// inner edge of the picture
c.setStrokeColor(col(0, 0.18)); c.setLineWidth(2); c.stroke(pic)
// gloss across the print
c.saveGState()
c.addPath(CGPath(roundedRect: photo, cornerWidth: 14, cornerHeight: 14, transform: nil)); c.clip()
c.move(to: CGPoint(x: photo.minX, y: photo.maxY)); c.addLine(to: CGPoint(x: photo.minX + 380, y: photo.maxY))
c.addLine(to: CGPoint(x: photo.minX + 120, y: photo.minY)); c.addLine(to: CGPoint(x: photo.minX, y: photo.minY)); c.closePath()
c.clip()
linear([col(0xFFFFFF, 0.18), col(0xFFFFFF, 0)], nil, from: CGPoint(x: photo.minX, y: photo.maxY), to: CGPoint(x: photo.minX + 260, y: photo.midY))
c.restoreGState()
c.restoreGState() // photo transform

// ── metal crop rulers ───────────────────────────────────────────────
func roundedPoly(_ pts: [CGPoint], _ r: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let n = pts.count
    p.move(to: CGPoint(x: (pts[0].x + pts[1].x) / 2, y: (pts[0].y + pts[1].y) / 2))
    for i in 1...n { p.addArc(tangent1End: pts[i % n], tangent2End: pts[(i + 1) % n], radius: r) }
    p.closeSubpath()
    return p
}
func metalBracket(_ t: CGAffineTransform) {
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(t) }
    let shape = roundedPoly([P(178, 846), P(508, 846), P(508, 754), P(270, 754), P(270, 516), P(178, 516)], 16)
    let box = shape.boundingBox

    // drop shadow
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -22), blur: 30, color: col(0, 0.7))
    c.addPath(shape); c.setFillColor(col(0x55585E)); c.fillPath()
    c.restoreGState()

    c.saveGState()
    c.addPath(shape); c.clip()
    // polished aluminium
    linear([col(0xF4F5F7), col(0xB9BDC4), col(0x8E939B), col(0xE6E8EC), col(0x9CA1A9), col(0x6F747C)], [0, 0.18, 0.38, 0.55, 0.78, 1],
           from: CGPoint(x: box.minX, y: box.maxY), to: CGPoint(x: box.maxX, y: box.minY))
    // brushed grain along each arm
    c.setLineWidth(1)
    for i in stride(from: 0, to: 92, by: 3) {
        let k = CGFloat(i)
        c.setStrokeColor(col(i % 2 == 0 ? 0xFFFFFF : 0x000000, 0.05))
        c.move(to: P(178, 754 + k)); c.addLine(to: P(508, 754 + k)); c.strokePath()
        c.move(to: P(178 + k, 516)); c.addLine(to: P(178 + k, 754)); c.strokePath()
    }
    // ruler ticks along the inner edges
    c.setStrokeColor(col(0x1B1D21, 0.8)); c.setLineCap(.butt)
    var j = 0
    for x in stride(from: CGFloat(292), through: 496, by: 13) {
        let len: CGFloat = j % 5 == 0 ? 34 : 17
        c.setLineWidth(j % 5 == 0 ? 3.5 : 2.5)
        c.move(to: P(x, 754)); c.addLine(to: P(x, 754 + len)); c.strokePath(); j += 1
    }
    j = 0
    for y in stride(from: CGFloat(732), through: 528, by: -13) {
        let len: CGFloat = j % 5 == 0 ? 34 : 17
        c.setLineWidth(j % 5 == 0 ? 3.5 : 2.5)
        c.move(to: P(270, y)); c.addLine(to: P(270 - len, y)); c.strokePath(); j += 1
    }
    // bevel: light from the top-left, shade to the bottom-right
    c.addPath(shape); c.setLineWidth(12); c.replacePathWithStrokedPath(); c.clip()
    linear([col(0xFFFFFF, 0.95), col(0xFFFFFF, 0.2), col(0x000000, 0.45)], [0, 0.45, 1],
           from: CGPoint(x: box.minX, y: box.maxY), to: CGPoint(x: box.maxX, y: box.minY))
    c.restoreGState()

    // glowing orange cutting edge
    let edge = CGMutablePath(); edge.addLines(between: [P(508, 754), P(270, 754), P(270, 516)])
    c.saveGState()
    c.setShadow(offset: .zero, blur: 16, color: col(0xFF7A1A, 0.9))
    c.addPath(edge); c.setLineWidth(7); c.setLineCap(.round); c.setLineJoin(.miter)
    c.setStrokeColor(col(0xFF8A2A)); c.strokePath()
    c.restoreGState()
    c.addPath(edge); c.setLineWidth(2.5); c.setStrokeColor(col(0xFFD6A8)); c.strokePath()

    // screw
    let sc = P(224, 800), r: CGFloat = 21
    c.saveGState()
    c.setShadow(offset: CGSize(width: 0, height: -2), blur: 3, color: col(0, 0.6))
    c.setFillColor(col(0x3A3D42)); c.fillEllipse(in: CGRect(x: sc.x - r - 3, y: sc.y - r - 3, width: 2 * r + 6, height: 2 * r + 6))
    c.restoreGState()
    c.saveGState()
    c.addEllipse(in: CGRect(x: sc.x - r, y: sc.y - r, width: 2 * r, height: 2 * r)); c.clip()
    linear([col(0xF8F9FA), col(0xA5AAB1), col(0x5F646B)], nil, from: CGPoint(x: sc.x - r, y: sc.y + r), to: CGPoint(x: sc.x + r, y: sc.y - r))
    c.restoreGState()
    c.saveGState()
    c.translateBy(x: sc.x, y: sc.y); c.rotate(by: 0.6)
    c.setFillColor(col(0x2A2C30)); c.fill(CGRect(x: -15, y: -3.5, width: 30, height: 7))
    c.setFillColor(col(0xFFFFFF, 0.5)); c.fill(CGRect(x: -15, y: -4.5, width: 30, height: 1.2))
    c.restoreGState()
}
metalBracket(.identity)
metalBracket(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1024, ty: 1024))

c.restoreGState() // end squircle clip: the photo corners are cut off by the icon frame

let img = c.makeImage()!
try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
