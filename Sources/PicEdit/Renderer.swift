import AppKit
import CoreImage
import CoreText

/// Draws layers with CoreGraphics. All document drawing uses a y-down coordinate system
/// (origin at the top-left of the canvas), like the web version.
@MainActor
final class Renderer {
    static let shared = Renderer()

    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    lazy var ci = CIContext(options: [.workingColorSpace: cs, .outputColorSpace: cs])
    /// linear-light context for the RawLab color engine (same working space RawLab develops in)
    lazy var ciLinear = CIContext(options: [.workingFormat: CIFormat.RGBAh, .outputColorSpace: cs])
    private var gradeCache: [Int: (src: ObjectIdentifier, g: ColorSettings, img: CGImage)] = [:]

    private var textCache: [Int: (key: String, img: CGImage)] = [:]
    private var filterCache: [Int: (src: ObjectIdentifier, f: Filters, img: CGImage)] = [:]
    private var thumbCache: [Int: (key: String, img: CGImage)] = [:]
    private var smallCache: [Int: (src: ObjectIdentifier, img: CGImage)] = [:]
    private var lensCache: [Int: (src: ObjectIdentifier, k: Double, img: CGImage)] = [:]
    private var proxyCache: [Int: (src: ObjectIdentifier, img: CGImage)] = [:]
    /// Perspective previews by size (the panel and the canvas overlay each keep one).
    var perspPreviewCache: [String: (key: String, img: CGImage)] = [:]

    /// A copy of `img` no larger than `maxSide`, for live previews.
    func proxy(_ img: CGImage, id: Int, maxSide: CGFloat = 1200) -> CGImage {
        let sid = ObjectIdentifier(img)
        if let c = proxyCache[id], c.src == sid { return c.img }
        let f = min(1, maxSide / CGFloat(max(img.width, img.height)))
        guard f < 1 else { return img }
        let ctx = context(Int(max(1, CGFloat(img.width) * f)), Int(max(1, CGFloat(img.height) * f)))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        let out = ctx.makeImage()!
        proxyCache[id] = (sid, out)
        return out
    }

    /// Radial (Brown–Conrady, first term) un-distortion: each output pixel samples the source
    /// at c + d·(1 + k·r²), r measured against the half diagonal.
    private static let lensKernel = CIWarpKernel(source:
        "kernel vec2 lens(vec2 c, float k, float rn) { vec2 d = destCoord() - c; float r2 = dot(d, d) / (rn * rn); return c + d * (1.0 + k * r2); }")

    /// `img` with lens distortion corrected; `amount` is the layer's -100…100 setting.
    func lensCorrected(_ img: CGImage, amount: Double, id: Int) -> CGImage {
        guard amount != 0, let kernel = Self.lensKernel else { return img }
        let sid = ObjectIdentifier(img)
        if let c = lensCache[id], c.src == sid, c.k == amount { return c.img }
        let input = CIImage(cgImage: img)
        let ext = input.extent
        let k = -amount / 100 * 0.35
        let out = kernel.apply(extent: ext, roiCallback: { _, _ in ext }, image: input,
                               arguments: [CIVector(x: ext.midX, y: ext.midY), k, hypot(ext.width, ext.height) / 2])
        guard let out, let cg = ci.createCGImage(out, from: ext, format: .RGBA8, colorSpace: cs) else { return img }
        lensCache[id] = (sid, amount, cg)
        return cg
    }

    /// Maps the quad `q` (image pixels, y-down: top-left, top-right, bottom-right, bottom-left)
    /// of `img` onto a `size` rectangle.
    func rectify(_ img: CGImage, quad q: [CGPoint], size: CGSize) -> CGImage? {
        let h = CGFloat(img.height)
        func v(_ p: CGPoint) -> CIVector { CIVector(x: p.x, y: h - p.y) }   // Core Image is y-up
        let out = CIImage(cgImage: img).applyingFilter("CIPerspectiveCorrection", parameters: [
            "inputTopLeft": v(q[0]), "inputTopRight": v(q[1]), "inputBottomRight": v(q[2]), "inputBottomLeft": v(q[3]),
        ])
        guard out.extent.width >= 1, out.extent.height >= 1,
              let flat = ci.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: cs) else { return nil }
        let W = max(1, Int(size.width.rounded())), H = max(1, Int(size.height.rounded()))
        let ctx = context(W, H)
        ctx.interpolationQuality = .high
        ctx.draw(flat, in: CGRect(x: 0, y: 0, width: W, height: H))
        return ctx.makeImage()
    }

    /// A copy of `img` no larger than 256 px, for thumbnails.
    func small(_ img: CGImage, id: Int) -> CGImage {
        let sid = ObjectIdentifier(img)
        if let c = smallCache[id], c.src == sid { return c.img }
        let f = min(1, 256 / CGFloat(max(img.width, img.height)))
        guard f < 1 else { return img }
        let ctx = context(Int(max(1, CGFloat(img.width) * f)), Int(max(1, CGFloat(img.height) * f)))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        let out = ctx.makeImage()!
        smallCache[id] = (sid, out)
        return out
    }

    // MARK: contexts

    func context(_ w: Int, _ h: Int) -> CGContext {
        let c = CGContext(data: nil, width: max(1, w), height: max(1, h), bitsPerComponent: 8, bytesPerRow: 0,
                          space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        return c
    }

    /// Bitmap context whose coordinates are y-down.
    func flippedContext(_ w: Int, _ h: Int) -> CGContext {
        let c = context(w, h)
        c.translateBy(x: 0, y: CGFloat(max(1, h)))
        c.scaleBy(x: 1, y: -1)
        return c
    }

    /// Draws an image upright inside a rect of a y-down context.
    static func drawUpright(_ ctx: CGContext, _ img: CGImage, _ r: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: r.size))
        ctx.restoreGState()
    }

    /// Re-draws any image into a plain sRGB RGBA bitmap.
    func normalize(_ img: CGImage) -> CGImage {
        let c = context(img.width, img.height)
        c.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return c.makeImage() ?? img
    }

    // MARK: layer sources

    func source(_ l: Layer) -> CGImage {
        switch l.kind {
        case .image:
            guard let img = l.image else { return context(1, 1).makeImage()! }
            return l.lens == 0 ? img : lensCorrected(img, amount: l.lens, id: l.id)
        case .text:
            let key = l.textKey
            if let c = textCache[l.id], c.key == key { return c.img }
            let img = renderText(l)
            textCache[l.id] = (key, img)
            return img
        }
    }

    func size(_ l: Layer) -> CGSize {
        let s = source(l)
        return CGSize(width: s.width, height: s.height)
    }

    func invalidateText() { textCache.removeAll() }

    func makeFont(_ l: Layer) -> CTFont {
        let fm = NSFontManager.shared
        var f: NSFont = fm.font(withFamily: l.fontFamily, traits: [], weight: 5, size: l.size)
            ?? NSFont(name: l.fontFamily, size: l.size) ?? .systemFont(ofSize: l.size)
        if l.bold { f = fm.convert(f, toHaveTrait: .boldFontMask) }
        if l.italic {
            let it = fm.convert(f, toHaveTrait: .italicFontMask)
            if fm.traits(of: it).contains(.italicFontMask) {
                f = it
            } else {
                // Japanese fonts have no italic: slant it.
                var m = CGAffineTransform(a: 1, b: 0, c: 0.21, d: 1, tx: 0, ty: 0)
                return CTFontCreateCopyWithAttributes(f as CTFont, l.size, &m, nil)
            }
        }
        return f as CTFont
    }

    func renderText(_ l: Layer) -> CGImage {
        let font = makeFont(l)
        if l.vertical { return renderVerticalText(l, font) }
        let fgKey = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: l.letter, fgKey: true]
        let strs = l.text.components(separatedBy: "\n")
        let lines = strs.map { CTLineCreateWithAttributedString(NSAttributedString(string: $0.isEmpty ? " " : $0, attributes: attrs)) }
        let widths = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }
        let maxW = max(1, widths.max() ?? 1)
        let asc = CTFontGetAscent(font), desc = CTFontGetDescent(font)
        let lh = CGFloat(l.size * l.lineHeight)
        let n = CGFloat(lines.count)
        let bgPad = l.bgOn ? CGFloat(l.size) * 0.35 : 0
        let pad = ceil(CGFloat(l.strokeW) + (l.shadow ? CGFloat(l.size) * 0.25 + 4 : 0) + bgPad + 4)
        let W = Int(ceil(maxW + pad * 2)), H = Int(ceil(lh * n + pad * 2))
        let ctx = context(W, H) // y-up (CoreText's natural orientation)

        if l.bgOn {
            let r = CGRect(x: pad - bgPad, y: pad - bgPad, width: maxW + bgPad * 2, height: lh * n + bgPad * 2)
            let rad = min(CGFloat(l.size) * 0.2, r.width / 2 - 0.01, r.height / 2 - 0.01)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: max(0, rad), cornerHeight: max(0, rad), transform: nil))
            ctx.setFillColor(l.bgColor.cg)
            ctx.fillPath()
        }

        ctx.textMatrix = .identity
        ctx.setLineJoin(.round)
        ctx.setFillColor(l.color.cg)
        ctx.setStrokeColor(l.strokeColor.cg)
        ctx.setLineWidth(CGFloat(l.strokeW) * 2)

        func drawAll(_ mode: CGTextDrawingMode) {
            ctx.setTextDrawingMode(mode)
            for (i, line) in lines.enumerated() {
                let baseDown = pad + lh * CGFloat(i) + lh / 2 + (asc - desc) / 2
                let x: CGFloat
                switch l.align {
                case .left: x = pad
                case .right: x = CGFloat(W) - pad - widths[i]
                case .center: x = (CGFloat(W) - widths[i]) / 2
                }
                ctx.textPosition = CGPoint(x: x, y: CGFloat(H) - baseDown)
                CTLineDraw(line, ctx)
            }
        }
        if l.shadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: l.size * 0.06, height: -l.size * 0.06), blur: l.size * 0.15,
                          color: CGColor(gray: 0, alpha: 0.65))
            drawAll(l.strokeW > 0 ? .fillStroke : .fill)
            ctx.restoreGState()
        }
        if l.strokeW > 0 { drawAll(.stroke) }
        drawAll(.fill)
        return ctx.makeImage()!
    }

    /// 縦書き: CoreText's vertical frame progression (columns run right to left,
    /// CJK punctuation and ー use their vertical forms, Latin runs sideways).
    func renderVerticalText(_ l: Layer, _ font: CTFont) -> CGImage {
        let fgKey = NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String)
        let para = NSMutableParagraphStyle()
        para.alignment = l.align == .left ? .left : l.align == .right ? .right : .center   // top / bottom / middle
        para.minimumLineHeight = l.size * l.lineHeight
        para.maximumLineHeight = l.size * l.lineHeight
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .kern: l.letter, fgKey: true, .verticalGlyphForm: true, .paragraphStyle: para]
        let str = NSAttributedString(string: l.text.isEmpty ? " " : l.text, attributes: attrs)
        let fs = CTFramesetterCreateWithAttributedString(str)
        let frameAttrs = [kCTFrameProgressionAttributeName: CTFrameProgression.rightToLeft.rawValue] as CFDictionary
        let big = CGFloat.greatestFiniteMagnitude
        let sug = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(location: 0, length: 0), frameAttrs, CGSize(width: big, height: big), nil)
        let fw = ceil(sug.width) + 2, fh = ceil(sug.height) + 2
        let bgPad = l.bgOn ? CGFloat(l.size) * 0.35 : 0
        // glyphs poke slightly outside the suggested frame, so pad a little more than horizontal text
        let pad = ceil(CGFloat(l.strokeW) + (l.shadow ? CGFloat(l.size) * 0.25 + 4 : 0) + bgPad + CGFloat(l.size) * 0.15 + 4)
        let W = Int(fw + pad * 2), H = Int(fh + pad * 2)
        let ctx = context(W, H)
        let box = CGRect(x: pad, y: pad, width: fw, height: fh)

        if l.bgOn {
            let r = box.insetBy(dx: -bgPad, dy: -bgPad)
            let rad = min(CGFloat(l.size) * 0.2, r.width / 2 - 0.01, r.height / 2 - 0.01)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: max(0, rad), cornerHeight: max(0, rad), transform: nil))
            ctx.setFillColor(l.bgColor.cg)
            ctx.fillPath()
        }
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), frameAttrs)
        ctx.textMatrix = .identity
        ctx.setLineJoin(.round)
        ctx.setFillColor(l.color.cg)
        ctx.setStrokeColor(l.strokeColor.cg)
        ctx.setLineWidth(CGFloat(l.strokeW) * 2)
        func drawAll(_ mode: CGTextDrawingMode) { ctx.setTextDrawingMode(mode); CTFrameDraw(frame, ctx) }
        if l.shadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: l.size * 0.06, height: -l.size * 0.06), blur: l.size * 0.15,
                          color: CGColor(gray: 0, alpha: 0.65))
            drawAll(l.strokeW > 0 ? .fillStroke : .fill)
            ctx.restoreGState()
        }
        if l.strokeW > 0 { drawAll(.stroke) }
        drawAll(.fill)
        return ctx.makeImage()!
    }

    // MARK: filters

    private var histCache: (key: String, before: [Float], after: [Float])?

    /// Brightness histograms (256 bins, 0...1) of a small copy of the layer: before levels/curve, and after
    /// every color setting. Drawn behind the tone curve, as in RawLab.
    func toneHistograms(_ l: Layer) -> (before: [Float], after: [Float]) {
        let src = small(source(l), id: -1_000_000 - l.id)
        let key = "\(ObjectIdentifier(src).hashValue)|\(l.grade)"
        if let c = histCache, c.key == key { return (c.before, c.after) }
        var noTone = l.grade
        noTone.levelsBlack = 0; noTone.levelsGamma = 1; noTone.levelsWhite = 1; noTone.curve = []
        let input = CIImage(cgImage: src)
        func hist(_ s: ColorSettings) -> [Float] {
            let out = ColorEngine.apply(s, to: input).cropped(to: input.extent)
            guard let cg = ciLinear.createCGImage(out, from: input.extent, format: .RGBA8, colorSpace: cs) else { return [] }
            let ctx = context(cg.width, cg.height)
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
            var bins = [Float](repeating: 0, count: 256)
            for y in 0..<ctx.height {
                let row = p + y * ctx.bytesPerRow
                for x in 0..<ctx.width {
                    let o = x * 4
                    let a = Float(row[o + 3])
                    guard a > 0 else { continue }
                    // un-premultiply, then Rec. 709 luma of the display values
                    let lum = (0.2126 * Float(row[o]) + 0.7152 * Float(row[o + 1]) + 0.0722 * Float(row[o + 2])) * 255 / a
                    bins[min(255, max(0, Int(lum.rounded())))] += 1
                }
            }
            // scale to the tallest bin, ignoring the clipped ends so they do not flatten the rest
            let peak = max(bins[1..<255].max() ?? 1, 1)
            return bins.map { min($0 / peak, 1) }
        }
        let before = hist(noTone), after = hist(l.grade)
        histCache = (key, before, after)
        return (before, after)
    }

    /// Source with the RawLab color settings applied (before the simple filters).
    func graded(_ l: Layer) -> CGImage {
        let src = source(l)
        if l.grade.isIdentity { return src }
        let sid = ObjectIdentifier(src)
        if let c = gradeCache[l.id], c.src == sid, c.g == l.grade { return c.img }
        let input = CIImage(cgImage: src)
        let out = ColorEngine.apply(l.grade, to: input).cropped(to: input.extent)
        guard let img = ciLinear.createCGImage(out, from: input.extent, format: .RGBA8, colorSpace: cs) else { return src }
        gradeCache[l.id] = (sid, l.grade, img)
        return img
    }

    func filtered(_ l: Layer) -> CGImage {
        let src = graded(l)
        if l.filters.isIdentity { return src }
        let sid = ObjectIdentifier(src)
        if let c = filterCache[l.id], c.src == sid, c.f == l.filters { return c.img }
        let f = l.filters
        var img = CIImage(cgImage: src)
        let ext = img.extent
        if f.brightness != 100 {
            let s = f.brightness / 100
            img = img.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: s, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: s, w: 0),
            ])
        }
        let sat = (f.saturate / 100) * (1 - f.grayscale / 100)
        if f.contrast != 100 || sat != 1 {
            img = img.applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: sat, kCIInputContrastKey: f.contrast / 100, kCIInputBrightnessKey: 0,
            ])
        }
        if f.hue != 0 { img = img.applyingFilter("CIHueAdjust", parameters: [kCIInputAngleKey: f.hue * .pi / 180]) }
        if f.sepia > 0 { img = img.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: f.sepia / 100]) }
        if f.invert > 0 {
            let inv = img.applyingFilter("CIColorInvert")
            img = f.invert >= 100 ? inv : inv.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: img, kCIInputTimeKey: 1 - f.invert / 100,
            ])
        }
        if f.blur > 0 { img = img.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: f.blur]) }
        guard let out = ci.createCGImage(img.cropped(to: ext), from: ext) else { return src }
        filterCache[l.id] = (sid, f, out)
        return out
    }

    // MARK: drawing

    /// Draws one layer into a y-down context in document coordinates.
    /// `raw` ignores visibility, opacity, blend mode and filters (used for cutting pixels out).
    func drawLayer(_ l: Layer, in ctx: CGContext, raw: Bool = false, proxy: Bool = false) {
        guard l.visible || raw else { return }
        let full = raw ? source(l) : filtered(l)
        // geometry always uses the full-size source; `proxy` only swaps in a small copy of the pixels
        let src = proxy ? small(full, id: l.id) : full
        let w = CGFloat(full.width), h = CGFloat(full.height)
        ctx.saveGState()
        if !raw {
            ctx.setAlpha(l.opacity)
            ctx.setBlendMode(l.blend.cg)
        }
        ctx.translateBy(x: l.cx, y: l.cy)
        ctx.rotate(by: l.rot * .pi / 180)
        ctx.scaleBy(x: l.scale * (l.flipX ? -1 : 1), y: l.scale * (l.flipY ? -1 : 1))
        ctx.interpolationQuality = .high
        Renderer.drawUpright(ctx, src, CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        ctx.restoreGState()
    }

    func compose(layers: [Layer], bg: RGBA?, w: Int, h: Int, in ctx: CGContext) {
        if let bg {
            ctx.setFillColor(bg.cg)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        }
        for l in layers { drawLayer(l, in: ctx) }
    }

    /// Bounds (pixels, y-down) of the pixels that are not fully transparent; nil when the image is empty.
    func opaqueBounds(_ img: CGImage) -> CGRect? {
        let w = img.width, h = img.height
        guard w > 0, h > 0 else { return nil }
        let ctx = context(w, h)   // row 0 of the buffer is the top of the image
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let bpr = ctx.bytesPerRow
        let p = data.bindMemory(to: UInt8.self, capacity: bpr * h)
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = p + y * bpr
            var first = -1, last = -1
            for x in 0..<w where row[x * 4 + 3] != 0 {
                if first < 0 { first = x }
                last = x
            }
            guard first >= 0 else { continue }
            minX = min(minX, first); maxX = max(maxX, last)
            if minY == h { minY = y }
            maxY = y
        }
        guard maxX >= 0 else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// The whole document rendered at `scale`.
    func composite(layers: [Layer], bg: RGBA?, w: Int, h: Int, scale k: CGFloat, opaque: Bool = false) -> CGImage? {
        let W = max(1, Int((CGFloat(w) * k).rounded())), H = max(1, Int((CGFloat(h) * k).rounded()))
        let ctx = flippedContext(W, H)
        if opaque && bg == nil {
            ctx.setFillColor(.white)
            ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        }
        ctx.scaleBy(x: CGFloat(W) / CGFloat(w), y: CGFloat(H) / CGFloat(h))
        compose(layers: layers, bg: bg, w: w, h: h, in: ctx)
        return ctx.makeImage()
    }

    /// Layer thumbnail framed like the canvas: shows where the layer sits, its transparent
    /// surroundings, and its filters / rotation / flip (but not opacity or blend mode).
    func thumb(_ l: Layer, docW: Int, docH: Int) -> CGImage {
        let src = source(l)
        let key = "\(ObjectIdentifier(src).hashValue)|\(docW)x\(docH)|\(l.cx),\(l.cy),\(l.scale),\(l.rot),\(l.flipX),\(l.flipY)|\(l.filters)|\(l.grade)"
        if let c = thumbCache[l.id], c.key == key { return c.img }
        let k = min(88 / CGFloat(max(1, docW)), 64 / CGFloat(max(1, docH)))
        let W = max(1, Int((CGFloat(docW) * k).rounded())), H = max(1, Int((CGFloat(docH) * k).rounded()))
        let ctx = flippedContext(W, H)
        ctx.scaleBy(x: CGFloat(W) / CGFloat(docW), y: CGFloat(H) / CGFloat(docH))
        var shown = l
        shown.visible = true; shown.opacity = 1; shown.blend = .normal
        drawLayer(shown, in: ctx, proxy: true)
        let img = ctx.makeImage()!
        thumbCache[l.id] = (key, img)
        return img
    }
}
