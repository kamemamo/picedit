import CoreGraphics
import CoreImage
import Foundation
import Vision

// Finding a person in a picture and their outline, with Vision. Used by PicEdit (Mac) and
// PicEdit Mask (iPhone), so it uses CoreGraphics / Core Image only — no AppKit or UIKit.

/// One person's outline, cut to where it is (pixels of the picture Vision looked at, y-down).
struct PersonMask {
    var rect: CGRect
    var img: CGImage        // grey, white = person, row 0 = top; size = rect
    var px: [UInt8]
    var area: Int { px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) } }
}

enum PersonFinder {
    /// One Core Image context for all searches (making one is slow).
    static let ci = CIContext(options: [.workingColorSpace: NSNull()])

    /// Loads the models once, so the first tap is not slow (call when a photo is opened).
    static func warmUp() {
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let img = ctx.makeImage() else { return }
        let h = VNImageRequestHandler(cgImage: img, options: [:])
        try? h.perform([VNGeneratePersonInstanceMaskRequest(), VNGenerateForegroundInstanceMaskRequest()])
    }

    static func clamp(_ v: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat { min(b, max(a, v)) }

    /// Vision's normalised rect (y-up) → rect in a picture of w×h (y-down).
    static func docRect(_ r: CGRect, _ W: CGFloat, _ H: CGFloat) -> CGRect {
        CGRect(x: r.minX * W, y: (1 - r.maxY) * H, width: r.width * W, height: r.height * H)
    }

    /// The person at `p` (pixels of `img`, y-down): Vision looks at a part of the picture around
    /// the point, small first (a finer outline, and fewer people to tell apart), larger when the
    /// person does not fit. With `head`, only the head (if a face is seen). `reach`: how far (pixels)
    /// from the point a person may be and still be taken, the nearest one first — a finger misses
    /// by more than a mouse. nil: nobody there.
    static func person(at p: CGPoint, in img: CGImage, head: Bool, reach: CGFloat = 0) -> (PersonMask, Bool)? {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let full = CGRect(x: 0, y: 0, width: iw, height: ih)
        let S = min(iw, ih)
        let sizes: [CGFloat] = [0.3, 0.5, 0.75].map { $0 * S }.filter { $0 >= 200 } + [0]   // 0 = the whole picture
        for (n, s) in sizes.enumerated() {
            let last = n == sizes.count - 1
            var t = full
            if s > 0 {
                t = CGRect(x: clamp(p.x - s / 2, 0, iw - s), y: clamp(p.y - s / 2, 0, ih - s), width: s, height: s).integral.intersection(full)
            }
            guard let part = img.cropping(to: t) else { continue }
            let tw = part.width, th = part.height
            let h = VNImageRequestHandler(cgImage: part, options: [:])
            let req = VNGeneratePersonInstanceMaskRequest()
            let faceReq = VNDetectFaceRectanglesRequest()
            try? h.perform(head ? [req, faceReq] : [req])
            guard let obs = req.results?.first else { continue }
            // the person under the point (or nearest to it, within a little)
            let lp = CGPoint(x: p.x - t.minX, y: p.y - t.minY)
            let near = Int(max(3, CGFloat(max(tw, th)) * 0.02, reach))
            let lx = Int(lp.x), ly = Int(lp.y)
            let xs = max(0, lx - near)..<max(0, min(tw, lx + near + 1)), ys = max(0, ly - near)..<max(0, min(th, ly + near + 1))
            var best: (img: CGImage, px: [UInt8], d: Int)?
            for i in obs.allInstances {
                guard let pb = try? obs.generateScaledMaskForImage(forInstances: [i], from: h),
                      let g = render(clean(CIImage(cvPixelBuffer: pb), smooth: CGFloat(max(tw, th)) * 0.0015, grow: 0)) else { continue }
                let px = grayBytes(g)
                // the nearest pixel of this person to the point (0 = right under it)
                var d = Int.max
                for y in ys { for x in xs where px[y * tw + x] > 127 { d = min(d, (x - lx) * (x - lx) + (y - ly) * (y - ly)) } }
                if d <= near * near, d < (best?.d ?? .max) { best = (g, px, d) }
            }
            guard var best, let b0 = bounds(best.px, tw, th) else { continue }
            // cut off by the edge of the part (not the picture's): look at a larger part
            let cut = (b0.minX <= 1 && t.minX > 0) || (b0.maxX >= CGFloat(tw) - 1 && t.maxX < iw)
                   || (b0.minY <= 1 && t.minY > 0) || (b0.maxY >= CGFloat(th) - 1 && t.maxY < ih)
            if cut && !last { continue }
            // finer edges (hair, clothes) from the same cut-out as "lift subject" in Photos
            if let fine = subjectRefine(h, best.img, best.px, tw, th, b0) { best.img = fine.0; best.px = fine.1 }
            guard let b = bounds(best.px, tw, th) else { continue }

            // grown a little so no edge of hair or clothes is left, with a soft 1-pixel edge
            let grow = max(2, b.height * 0.008)
            let mask = CIImage(cgImage: best.img).clampedToExtent()
                .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow])
                .applyingGaussianBlur(sigma: 0.7).cropped(to: CGRect(x: 0, y: 0, width: tw, height: th))
            guard let g = render(mask) else { continue }
            let region = b.insetBy(dx: -grow - 2, dy: -grow - 2).intersection(CGRect(x: 0, y: 0, width: tw, height: th))
            if head {
                // the face on this person: the head is around it, cut from the person's outline
                let faces = (faceReq.results ?? []).map { docRect($0.boundingBox, CGFloat(tw), CGFloat(th)) }
                    .filter { f in
                        let x = Int(f.midX), y = Int(f.midY)
                        return x >= 0 && x < tw && y >= 0 && y < th && best.px[y * tw + x] > 127
                    }
                if let f = faces.max(by: { $0.width < $1.width }) {
                    let R = CGRect(x: f.minX - f.width * 0.55, y: f.minY - f.height * 0.85, width: f.width * 2.1, height: f.height * 2.1)
                        .intersection(region).integral
                    let core = f.insetBy(dx: -f.width * 0.12, dy: -f.height * 0.15)
                    let rw = Int(R.width), rh = Int(R.height)
                    if rw > 0, rh > 0, let ctx = CGContext(data: nil, width: rw, height: rh, bitsPerComponent: 8, bytesPerRow: rw,
                                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) {
                        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: rw, height: rh))
                        // y-up here
                        ctx.draw(g, in: CGRect(x: -R.minX, y: R.maxY - CGFloat(th), width: CGFloat(tw), height: CGFloat(th)))
                        ctx.setFillColor(gray: 1, alpha: 1)
                        ctx.fillEllipse(in: CGRect(x: core.minX - R.minX, y: R.maxY - core.maxY, width: core.width, height: core.height))
                        if let hg = ctx.makeImage() {
                            return (PersonMask(rect: R.offsetBy(dx: t.minX, dy: t.minY), img: hg, px: grayBytes(hg)), true)
                        }
                    }
                }
            }
            guard let c = g.cropping(to: region) else { continue }
            return (PersonMask(rect: region.offsetBy(dx: t.minX, dy: t.minY), img: c, px: grayBytes(c)), false)
        }
        return nil
    }

    /// The person's outline taken from the subject cut-out (much finer at the edges), within a little
    /// of the person's own outline so a table or bag next to them is not taken in. nil when the
    /// cut-out does not agree with the person (then their own outline is used).
    static func subjectRefine(_ h: VNImageRequestHandler, _ img: CGImage, _ px: [UInt8], _ w: Int, _ hh: Int,
                                          _ b: CGRect) -> (CGImage, [UInt8])? {
        let req = VNGenerateForegroundInstanceMaskRequest()
        try? h.perform([req])
        guard let obs = req.results?.first else { return nil }
        let n = w * hh
        let area = px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }
        guard area > 0 else { return nil }
        var fg = [UInt8](repeating: 0, count: n)
        for i in obs.allInstances {
            guard let pb = try? obs.generateScaledMaskForImage(forInstances: [i], from: h),
                  let g = render(clean(CIImage(cvPixelBuffer: pb), smooth: 1, grow: 0)), g.width == w, g.height == hh else { continue }
            let q = grayBytes(g)
            var both = 0
            for j in 0..<n where q[j] > 127 && px[j] > 127 { both += 1 }
            if both * 5 > area { for j in 0..<n where q[j] > 127 { fg[j] = 255 } }
        }
        var agree = 0
        for j in 0..<n where fg[j] > 127 && px[j] > 127 { agree += 1 }
        guard agree * 10 >= area * 6 else { return nil }
        // within reach of the person's outline; their outline (a little inside) is always kept
        let reach = max(3, b.height * 0.03)
        let full = CGRect(x: 0, y: 0, width: w, height: hh)
        let base = CIImage(cgImage: img).clampedToExtent()
        guard let nearImg = render(base.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": reach]).cropped(to: full)),
              let coreImg = render(base.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": reach * 0.5]).cropped(to: full))
        else { return nil }
        let near = grayBytes(nearImg), core = grayBytes(coreImg)
        var out = [UInt8](repeating: 0, count: n)
        for j in 0..<n where (fg[j] > 127 && near[j] > 127) || core[j] > 127 { out[j] = 255 }
        guard let g = gray(out, w, hh) else { return nil }
        return (g, out)
    }

    static func gray(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let d = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Smoothed, then all or nothing (no half-transparent patches), then grown by `grow` pixels.
    static func clean(_ m: CIImage, smooth: CGFloat, grow: CGFloat) -> CIImage {
        let e = m.extent
        var o = m.clampedToExtent().applyingGaussianBlur(sigma: Double(max(1, smooth)))
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
        if grow >= 1 { o = o.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow]) }
        return o.cropped(to: e)
    }

    static func render(_ m: CIImage) -> CGImage? {
        ci.createCGImage(m, from: m.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    }

    /// The box around the white pixels (row 0 = top), or nil.
    static func bounds(_ px: [UInt8], _ w: Int, _ h: Int) -> CGRect? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] > 127 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 >= x0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    /// Pixels of a grey image, row 0 = top.
    static func grayBytes(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h)
        buf.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }
}
