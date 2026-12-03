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
        try? h.perform([VNGeneratePersonInstanceMaskRequest(), VNGenerateForegroundInstanceMaskRequest(), VNDetectHumanBodyPoseRequest()])
        SamSegmenter.shared?.warmUp()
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
    /// `tidy`: fill gaps along rows and columns, and add missing limbs from the body pose
    /// (off only to compare with the plain outline).
    static func person(at p: CGPoint, in img: CGImage, head: Bool, reach: CGFloat = 0, tidy: Bool = true) -> (PersonMask, Bool)? {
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
            if tidy {
                // hands, feet or a head the outline missed, from where the body's joints are
                // two people touching come out as one: keep the one whose body is at the point
                let poses = bodyPoses(h, best.px, tw, th)
                if poses.count > 1 { best.px = split(best.px, tw, th, poses, at: lp) }
                if !head, let limbs = poseLimbs(best.px, tw, th, poses, at: lp) { best.px = limbs }
                // no holes or notches inside the person: short gaps along each row and column are filled
                best.px = scanFill(best.px, tw, th, maxGap: Int(max(4, b0.height * 0.035)))
                if let g = gray(best.px, tw, th) { best.img = g }
            }
            guard let b = bounds(best.px, tw, th) else { continue }
            // Segment Anything, given the point and this person's box, outlines them far better
            if !head, let sam = SamSegmenter.shared,
               let m = samOutline(sam, img, at: nearestOn(best.px, tw, th, lp).map { CGPoint(x: $0.x + t.minX, y: $0.y + t.minY) } ?? p,
                                  box: b.offsetBy(dx: t.minX, dy: t.minY), area: best.px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }) {
                return (m, false)
            }

            // grown a little so no edge of hair or clothes is left, with a soft 1-pixel edge
            let grow = max(2, b.height * 0.005)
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

    /// The white pixel of the mask nearest `p` (itself if white), within 15% of the picture.
    static func nearestOn(_ px: [UInt8], _ w: Int, _ h: Int, _ p: CGPoint) -> CGPoint? {
        let lx = Int(p.x), ly = Int(p.y)
        if lx >= 0, lx < w, ly >= 0, ly < h, px[ly * w + lx] > 127 { return p }
        let r = max(w, h) * 15 / 100
        var best: (Int, Int, Int)?
        for y in max(0, ly - r)..<max(0, min(h, ly + r + 1)) {
            for x in max(0, lx - r)..<max(0, min(w, lx + r + 1)) where px[y * w + x] > 127 {
                let d = (x - lx) * (x - lx) + (y - ly) * (y - ly)
                if d < (best?.2 ?? .max) { best = (x, y, d) }
            }
        }
        return best.map { CGPoint(x: $0.0, y: $0.1) }
    }

    /// The person at `p` outlined by Segment Anything, inside a square around their `box` (both in
    /// pixels of `img`, y-down). `area`: the size of Vision's outline of them; an outline far smaller
    /// (a shirt, not the person) or far larger (the people around too) is not taken. nil: none.
    static func samOutline(_ sam: SamSegmenter, _ img: CGImage, at p: CGPoint, box: CGRect, area: Int) -> PersonMask? {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let side = min(min(iw, ih), max(box.width, box.height) * 1.25)
        let crop = CGRect(x: clamp(box.midX - side / 2, 0, iw - side), y: clamp(box.midY - side / 2, 0, ih - side),
                          width: side, height: side).integral.intersection(CGRect(x: 0, y: 0, width: iw, height: ih))
        let cw = Int(crop.width), chh = Int(crop.height)
        let lp = CGPoint(x: p.x - crop.minX, y: p.y - crop.minY)
        // the box a little larger than Vision's, as Vision's outline often stops short of hats and shoes
        let bx = box.offsetBy(dx: -crop.minX, dy: -crop.minY).insetBy(dx: -box.width * 0.04, dy: -box.height * 0.04)
        let found = sam.masks(img, crop: crop, points: [(lp, 1), (CGPoint(x: bx.minX, y: bx.minY), 2), (CGPoint(x: bx.maxX, y: bx.maxY), 3)])
        let lx = min(cw - 1, max(0, Int(lp.x))), ly = min(chh - 1, max(0, Int(lp.y)))
        guard let pick = found.first(where: { m in
            guard m.px[ly * cw + lx] > 127 else { return false }
            let a = m.px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }
            return a * 10 >= area * 4 && a * 10 <= area * 16
        }) else { return nil }
        // only the part joined to the point (SAM can leave a speck elsewhere)
        let px = connected(pick.px, cw, chh, from: [.root: CGPoint(x: lx, y: ly)])
        guard let b = bounds(px, cw, chh), let g0 = gray(px, cw, chh) else { return nil }
        // grown a little so no edge of hair or clothes is left, with a soft 1-pixel edge
        let grow = max(2, b.height * 0.005)
        let full = CGRect(x: 0, y: 0, width: cw, height: chh)
        guard let g = render(CIImage(cgImage: g0).clampedToExtent()
            .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow])
            .applyingGaussianBlur(sigma: 0.7).cropped(to: full)) else { return nil }
        let region = b.insetBy(dx: -grow - 2, dy: -grow - 2).intersection(full).integral
        guard let c = g.cropping(to: region) else { return nil }
        return PersonMask(rect: region.offsetBy(dx: crop.minX, dy: crop.minY), img: c, px: grayBytes(c))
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

    /// The mask with gaps of up to `maxGap` pixels between two parts of it filled, along every row
    /// and every column (a gap that reaches the edge of the person is not a gap: it stays open).
    static func scanFill(_ px: [UInt8], _ w: Int, _ h: Int, maxGap: Int) -> [UInt8] {
        var out = px
        func fill(_ count: Int, _ len: Int, _ at: (Int, Int) -> Int) {
            for line in 0..<count {
                var last = -1                           // the last white pixel on this line
                for i in 0..<len where px[at(line, i)] > 127 {
                    if last >= 0, i - last > 1, i - last - 1 <= maxGap {
                        for j in (last + 1)..<i { out[at(line, j)] = 255 }
                    }
                    last = i
                }
            }
        }
        fill(h, w) { y, x in y * w + x }                // rows
        fill(w, h) { x, y in y * w + x }                // columns
        return out
    }

    typealias Joints = [VNHumanBodyPoseObservation.JointName: CGPoint]

    /// The bones of a body pose (joint to joint), for drawing limbs and telling people apart.
    static let bones: [(VNHumanBodyPoseObservation.JointName, VNHumanBodyPoseObservation.JointName)] = [
        (.nose, .neck), (.leftShoulder, .rightShoulder), (.neck, .root), (.leftHip, .rightHip),
        (.leftShoulder, .leftHip), (.rightShoulder, .rightHip),
        (.leftShoulder, .leftElbow), (.leftElbow, .leftWrist), (.rightShoulder, .rightElbow), (.rightElbow, .rightWrist),
        (.leftHip, .leftKnee), (.leftKnee, .leftAnkle), (.rightHip, .rightKnee), (.rightKnee, .rightAnkle),
    ]

    /// The body poses standing on the mask (most of their joints on it), joints in pixels, y-down;
    /// only joints Vision is fairly sure of.
    static func bodyPoses(_ h: VNImageRequestHandler, _ px: [UInt8], _ w: Int, _ hh: Int) -> [Joints] {
        let req = VNDetectHumanBodyPoseRequest()
        try? h.perform([req])
        func inside(_ q: CGPoint) -> Bool {
            let x = Int(q.x), y = Int(q.y)
            return x >= 0 && x < w && y >= 0 && y < hh && px[y * w + x] > 127
        }
        var out: [Joints] = []
        for o in req.results ?? [] {
            var js: Joints = [:]
            for (k, v) in (try? o.recognizedPoints(.all)) ?? [:] where v.confidence > 0.3 {
                js[k] = CGPoint(x: v.location.x * CGFloat(w), y: (1 - v.location.y) * CGFloat(hh))
            }
            let n = js.values.filter(inside).count
            if n >= 4, n * 2 >= js.count { out.append(js) }
        }
        return out
    }

    /// A pose's bones as segments (a lone joint is a segment of length 0).
    static func segments(_ js: Joints) -> [(CGPoint, CGPoint)] {
        let segs = bones.compactMap { a, c -> (CGPoint, CGPoint)? in
            guard let u = js[a], let v = js[c] else { return nil }
            return (u, v)
        }
        return segs.isEmpty ? js.values.map { ($0, $0) } : segs
    }

    /// Squared distance from `p` to the nearest of the segments.
    static func distance(_ p: CGPoint, _ segs: [(CGPoint, CGPoint)]) -> CGFloat {
        var d = CGFloat.greatestFiniteMagnitude
        for (u, v) in segs {
            let dx = v.x - u.x, dy = v.y - u.y, l = dx * dx + dy * dy
            let t = l > 0 ? max(0, min(1, ((p.x - u.x) * dx + (p.y - u.y) * dy) / l)) : 0
            let ex = u.x + t * dx - p.x, ey = u.y + t * dy - p.y
            d = min(d, ex * ex + ey * ey)
        }
        return d
    }

    /// The pose of the person at `p`: the one whose bones are nearest.
    static func poseAt(_ p: CGPoint, _ poses: [Joints]) -> Joints? {
        poses.min { distance(p, segments($0)) < distance(p, segments($1)) }
    }

    /// One outline holding several people: only the part nearer the bones of the person at `p`
    /// than anyone else's.
    static func split(_ px: [UInt8], _ w: Int, _ hh: Int, _ poses: [Joints], at p: CGPoint) -> [UInt8] {
        guard let mine = poseAt(p, poses) else { return px }
        let me = segments(mine), others = poses.filter { $0 != mine }.map(segments)
        var out = px
        for y in 0..<hh {
            for x in 0..<w where px[y * w + x] > 127 {
                let q = CGPoint(x: x, y: y)
                let d = distance(q, me)
                if others.contains(where: { distance(q, $0) < d }) { out[y * w + x] = 0 }
            }
        }
        // a split can leave crumbs of the others: keep only what is joined to the person at `p`
        return connected(out, w, hh, from: mine)
    }

    /// The white pixels joined to the pose's joints (4-way), the rest dropped.
    static func connected(_ px: [UInt8], _ w: Int, _ hh: Int, from js: Joints) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: w * hh)
        var stack: [Int] = []
        for q in js.values {
            let x = Int(q.x), y = Int(q.y)
            if x >= 0, x < w, y >= 0, y < hh, px[y * w + x] > 127, out[y * w + x] == 0 { out[y * w + x] = 255; stack.append(y * w + x) }
        }
        if stack.isEmpty { return px }
        while let j = stack.popLast() {
            let x = j % w, y = j / w
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && nx < w && ny >= 0 && ny < hh {
                let k = ny * w + nx
                if px[k] > 127, out[k] == 0 { out[k] = 255; stack.append(k) }
            }
        }
        return out
    }

    /// The person's limbs drawn from their body pose (joints joined by lines as thick as a limb),
    /// added to the mask where they are near it. nil when no pose is found on this person.
    static func poseLimbs(_ px: [UInt8], _ w: Int, _ hh: Int, _ poses: [Joints], at p: CGPoint) -> [UInt8]? {
        typealias J = VNHumanBodyPoseObservation.JointName
        guard let js = poseAt(p, poses), let b = bounds(px, w, hh) else { return nil }
        guard let img = gray(px, w, hh) else { return nil }
        let H = b.height
        // two drawings: the body, which may only fill in gaps at the outline (it is often a little
        // wider than the person), and the hands and feet past the wrists and ankles, which may
        // reach out further, as the outline often stops short of them
        func canvas() -> CGContext? {
            guard let c = CGContext(data: nil, width: w, height: hh, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
            c.setFillColor(gray: 0, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: hh))
            c.translateBy(x: 0, y: CGFloat(hh)); c.scaleBy(x: 1, y: -1)   // draw y-down
            c.setStrokeColor(gray: 1, alpha: 1); c.setFillColor(gray: 1, alpha: 1)
            c.setLineCap(.round); c.setLineJoin(.round)
            return c
        }
        guard let bodyCtx = canvas(), let endCtx = canvas() else { return nil }
        func line(_ c: CGContext, _ p: CGPoint, _ q: CGPoint, _ width: CGFloat) {
            c.setLineWidth(width); c.move(to: p); c.addLine(to: q); c.strokePath()
        }
        func bone(_ a: J, _ c: J, _ width: CGFloat) {
            if let p = js[a], let q = js[c] { line(bodyCtx, p, q, width) }
        }
        /// from joint `c` on, along `a` → `c`, `by` of that length (a hand past the wrist, a foot past the ankle)
        func end(_ a: J, _ c: J, _ by: CGFloat, _ width: CGFloat) {
            guard let p = js[a], let q = js[c] else { return }
            line(endCtx, q, CGPoint(x: q.x + (q.x - p.x) * by, y: q.y + (q.y - p.y) * by), width)
        }
        let arm = H * 0.035, leg = H * 0.05, body = H * 0.06
        bone(.leftShoulder, .rightShoulder, body); bone(.leftHip, .rightHip, body); bone(.neck, .root, body)
        bone(.leftShoulder, .leftHip, arm); bone(.rightShoulder, .rightHip, arm)
        bone(.leftShoulder, .leftElbow, arm); bone(.rightShoulder, .rightElbow, arm)
        bone(.leftElbow, .leftWrist, arm); bone(.rightElbow, .rightWrist, arm)
        bone(.leftHip, .leftKnee, leg); bone(.rightHip, .rightKnee, leg)
        bone(.leftKnee, .leftAnkle, leg * 0.8); bone(.rightKnee, .rightAnkle, leg * 0.8)
        if let nose = js[.nose], let neck = js[.neck] {
            let r = max(H * 0.03, hypot(nose.x - neck.x, nose.y - neck.y) * 0.55)
            bodyCtx.fillEllipse(in: CGRect(x: nose.x - r, y: nose.y - r, width: r * 2, height: r * 2))
        }
        end(.leftElbow, .leftWrist, 0.3, arm); end(.rightElbow, .rightWrist, 0.3, arm)
        end(.leftKnee, .leftAnkle, 0.12, leg * 0.8); end(.rightKnee, .rightAnkle, 0.12, leg * 0.8)
        guard let b1 = bodyCtx.makeImage(), let b2 = endCtx.makeImage() else { return nil }
        let bodyPx = grayBytes(b1), endPx = grayBytes(b2)
        // only near the outline: a pose that is a little off must not paint the room
        let full = CGRect(x: 0, y: 0, width: w, height: hh)
        let base = CIImage(cgImage: img).clampedToExtent()
        guard let n1 = render(base.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": max(2, H * 0.012)]).cropped(to: full)),
              let n2 = render(base.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": H * 0.08]).cropped(to: full)) else { return nil }
        let nearBody = grayBytes(n1), nearEnd = grayBytes(n2)
        var out = px
        for j in 0..<(w * hh) where (bodyPx[j] > 127 && nearBody[j] > 127) || (endPx[j] > 127 && nearEnd[j] > 127) { out[j] = 255 }
        return out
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
