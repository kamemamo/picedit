import simd
import CoreGraphics
import Foundation

/// Perspective correction: four corners dragged onto a flat surface (a building wall, a floor…)
/// are mapped onto a rectangle, so its corners become right angles — handy for texture / material sources.
extension EditorModel {
    /// The layer the perspective tool works on (image layers only).
    var perspLayer: Layer? { active.flatMap { $0.kind == .image ? $0 : nil } }

    /// Puts the four handles on the selected layer's corners (for distorting) and clears the guides.
    func resetPersp() {
        guides = []; guideDraft = nil; perspPoints = []
        guard let a = perspLayer else { perspCorners = nil; return }
        perspCorners = corners(a)
    }

    /// Document point → pixel of the layer's (lens-corrected) source image, y-down.
    func toLayerPixels(_ l: Layer, _ p: CGPoint) -> CGPoint {
        let s = R.size(l)
        let a = -l.rot * .pi / 180
        let dx = p.x - l.cx, dy = p.y - l.cy
        let rx = dx * cos(a) - dy * sin(a), ry = dx * sin(a) + dy * cos(a)
        return CGPoint(x: rx / (l.scale * (l.flipX ? -1 : 1)) + s.width / 2,
                       y: ry / (l.scaleY * (l.flipY ? -1 : 1)) + s.height / 2)
    }

    /// The layer's pixels as shown (flips applied, rotation not); `graded` adds its colour settings.
    func displayedPixels(_ l: Layer, graded: Bool, proxy: Bool) -> CGImage {
        var img = graded ? R.filtered(l) : R.source(l)
        if proxy { img = R.proxy(img, id: l.id) }
        guard l.flipX || l.flipY else { return img }
        let ctx = R.context(img.width, img.height)
        ctx.translateBy(x: l.flipX ? CGFloat(img.width) : 0, y: l.flipY ? CGFloat(img.height) : 0)
        ctx.scaleBy(x: l.flipX ? -1 : 1, y: l.flipY ? -1 : 1)
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage() ?? img
    }

    /// The picture with its corners dragged to `quad` (view coordinates), for drawing on the canvas while dragging.
    func distortPreview(viewQuad q: [CGPoint], backing: CGFloat) -> (img: CGImage, rect: CGRect)? {
        guard let l = perspLayer, q.count == 4 else { return nil }
        let minX = q.map(\.x).min()!, maxX = q.map(\.x).max()!, minY = q.map(\.y).min()!, maxY = q.map(\.y).max()!
        let rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let k = min(backing, 2400 / max(rect.width, rect.height))
        let size = CGSize(width: (rect.width * k).rounded(.up), height: (rect.height * k).rounded(.up))
        let rel = q.map { CGPoint(x: ($0.x - minX) * k, y: ($0.y - minY) * k) }
        let src = displayedPixels(l, graded: true, proxy: true)
        let key = "\(ObjectIdentifier(src).hashValue)|\(rel)|\(size)"
        if let c = R.perspPreviewCache["distort"], c.key == key { return (c.img, rect) }
        guard let img = R.warp(src, to: rel, size: size) else { return nil }
        R.perspPreviewCache["distort"] = (key, img)
        return (img, rect)
    }

    /// Bakes the distortion: the selected layer's corners go where the handles are.
    func applyDistort() {
        guard let i = activeIndex, layers[i].kind == .image, let q = perspCorners, q.count == 4 else {
            showToast("画像レイヤーを選択してください"); return
        }
        if commitTask != nil { commit() }
        var l = layers[i]
        // work at the picture's own resolution: document units / scale
        let s = max(l.scale, 0.0001)
        let minX = q.map(\.x).min()!, maxX = q.map(\.x).max()!, minY = q.map(\.y).min()!, maxY = q.map(\.y).max()!
        let size = CGSize(width: ((maxX - minX) / s).rounded(), height: ((maxY - minY) / s).rounded())
        guard size.width >= 1, size.height >= 1, size.width <= 16000, size.height <= 16000 else {
            showToast("大きすぎるか小さすぎて変形できません"); return
        }
        let rel = q.map { CGPoint(x: ($0.x - minX) / s, y: ($0.y - minY) / s) }
        guard let out = R.warp(displayedPixels(l, graded: false, proxy: false), to: rel, size: size) else {
            showToast("変形できませんでした"); return
        }
        l.image = R.normalize(out)
        l.lens = 0; l.rot = 0; l.flipX = false; l.flipY = false; l.stretch = 1
        l.cx = (minX + maxX) / 2; l.cy = (minY + maxY) / 2
        if perspFitCanvas {
            let W = Int(size.width * s), H = Int(size.height * s)
            let dx = Double(W) / 2 - l.cx, dy = Double(H) / 2 - l.cy
            layers = layers.map { var o = $0; o.cx += dx; o.cy += dy; return o }
            l.cx += dx; l.cy += dy
            layers[i] = l
            docW = max(1, W); docH = max(1, H); crop = nil; selection = nil
            fit()
        } else {
            layers[i] = l
        }
        commit()
        resetPersp()
        showToast("変形しました（\(out.width)×\(out.height)）")
    }
}

// MARK: - guided correction (lines that should be vertical / horizontal)


/// A line drawn along something that should be straight up or level (document coordinates).
struct GuideLine: Equatable {
    var a: CGPoint
    var b: CGPoint
    /// Steeper than 45° counts as a vertical line.
    var vertical: Bool { abs(b.y - a.y) > abs(b.x - a.x) }
}

extension EditorModel {
    /// Adds a drawn line; at most two vertical and two horizontal lines are kept (the oldest goes).
    func addGuide(_ g: GuideLine) {
        let same = guides.indices.filter { guides[$0].vertical == g.vertical }
        if same.count >= 2 { guides.remove(at: same[0]) }
        guides.append(g)
    }

    var pointsSummary: String {
        switch perspPoints.count {
        case 4: return "4 点：この四角が直角の長方形になるように、写真全体を補正します"
        case 0: return "長方形にしたい所の四隅を、1 つずつクリックしてください"
        default: return "\(perspPoints.count) / 4 点：残りの角をクリックしてください"
        }
    }

    var guideSummary: String {
        let v = guides.filter(\.vertical).count, h = guides.count - v
        if guidesParallelOnly {
            let pairs = (v >= 2 ? 1 : 0) + (h >= 2 ? 1 : 0)
            let what = guides.isEmpty ? "線を引いてください"
                : pairs == 0 ? "平行にするには、同じ向きの線を 2 本引いてください"
                : pairs == 2 ? "縦の 2 本も横の 2 本も、それぞれ平行にします" : "2 本の線を平行にします（向きはそのまま）"
            return "縦 \(v) 本・横 \(h) 本：\(what)"
        }
        let what: String
        switch (v, h) {
        case (0, 0): what = "線を引いてください"
        case (2, 2): what = "縦も横もまっすぐにします"
        case (2, _): what = h == 1 ? "縦をまっすぐにして、横の線を水平にします" : "縦の線をまっすぐにします（上すぼまり・下すぼまり）"
        case (_, 2): what = v == 1 ? "横をまっすぐにして、縦の線を垂直にします" : "横の線を水平にします（左右のすぼまり）"
        default: what = "傾きを直します（パースを直すには同じ向きの線を 2 本）"
        }
        return "縦 \(v) 本・横 \(h) 本：\(what)"
    }

    /// Where the four corners of the selected layer's picture go (output pixels, y-down) and the output size.
    /// `crop` is the part of the picture used (image pixels), or nil for all of it.
    func guideWarp() -> (corners: [CGPoint], size: CGSize, crop: CGRect?)? {
        guard let g = guideSolve() else { return nil }
        return (g.corners, g.size, g.crop)
    }

    /// Where a document point of the selected layer ends up in the corrected picture (for checks).
    func guideMapped(_ p: CGPoint) -> CGPoint? {
        guard let l = perspLayer, let g = guideSolve() else { return nil }
        let s = R.size(l), q = toLayerPixels(l, p)
        let r = g.M * SIMD3(Double(q.x - s.width / 2), Double(q.y - s.height / 2), 1)
        guard r.z > 1e-9 else { return nil }
        return CGPoint(x: r.x / r.z - g.minX, y: r.y / r.z - g.minY)
    }

    private typealias Warp = (M: simd_double3x3, minX: Double, minY: Double, corners: [CGPoint], size: CGSize, crop: CGRect?)

    /// The correction for the current mode: guide lines, or four points made into a rectangle.
    private func guideSolve() -> Warp? {
        perspMode == "points" ? pointsSolve() : linesSolve()
    }

    /// Four points → rectangle: a homography that puts the points on the corners of a right-angled
    /// rectangle (sides from the averaged lengths), applied to the whole picture.
    private func pointsSolve() -> Warp? {
        guard let l = perspLayer, perspPoints.count == 4 else { return nil }
        let s = R.size(l)
        let cx = Double(s.width) / 2, cy = Double(s.height) / 2
        let q = orderedQuad(perspPoints).map { p -> SIMD2<Double> in let t = toLayerPixels(l, p); return SIMD2(Double(t.x) - cx, Double(t.y) - cy) }
        func d(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { simd_length(a - b) }
        let w = (d(q[0], q[1]) + d(q[3], q[2])) / 2, h = (d(q[0], q[3]) + d(q[1], q[2])) / 2
        guard w > 2, h > 2 else { return nil }
        let c = (q[0] + q[1] + q[2] + q[3]) / 4
        let r = [SIMD2(c.x - w / 2, c.y - h / 2), SIMD2(c.x + w / 2, c.y - h / 2), SIMD2(c.x + w / 2, c.y + h / 2), SIMD2(c.x - w / 2, c.y + h / 2)]
        guard let M = homography(from: q, to: r) else { return nil }
        return finishWarp(M, cx: cx, cy: cy, size: s)
    }

    /// Sorts four points into top-left, top-right, bottom-right, bottom-left (y-down).
    func orderedQuad(_ p: [CGPoint]) -> [CGPoint] {
        let c = CGPoint(x: p.map(\.x).reduce(0, +) / 4, y: p.map(\.y).reduce(0, +) / 4)
        var s = p.sorted { atan2($0.y - c.y, $0.x - c.x) < atan2($1.y - c.y, $1.x - c.x) }   // TL, TR, BR, BL order around the centre
        if let i = s.indices.min(by: { s[$0].x + s[$0].y < s[$1].x + s[$1].y }) { s = Array(s[i...] + s[..<i]) }
        return s
    }

    /// The projective map sending the four points `a` to `b` (h33 = 1), or nil if they are degenerate.
    private func homography(from a: [SIMD2<Double>], to b: [SIMD2<Double>]) -> simd_double3x3? {
        var A = [[Double]](repeating: [Double](repeating: 0, count: 9), count: 8)
        for i in 0..<4 {
            let (x, y, u, v) = (a[i].x, a[i].y, b[i].x, b[i].y)
            A[2 * i] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            A[2 * i + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        // Gaussian elimination with partial pivoting
        for col in 0..<8 {
            guard let piv = (col..<8).max(by: { abs(A[$0][col]) < abs(A[$1][col]) }), abs(A[piv][col]) > 1e-12 else { return nil }
            A.swapAt(col, piv)
            for r in 0..<8 where r != col {
                let f = A[r][col] / A[col][col]
                if f != 0 { for k in col..<9 { A[r][k] -= f * A[col][k] } }
            }
        }
        let h = (0..<8).map { A[$0][8] / A[$0][$0] }
        return simd_double3x3(rows: [SIMD3(h[0], h[1], h[2]), SIMD3(h[3], h[4], h[5]), SIMD3(h[6], h[7], 1)])
    }

    private func linesSolve() -> Warp? {
        guard let l = perspLayer, !guides.isEmpty else { return nil }
        let s = R.size(l)
        let cx = Double(s.width) / 2, cy = Double(s.height) / 2
        // homogeneous points, origin at the picture's centre
        func hp(_ p: CGPoint) -> SIMD3<Double> { let q = toLayerPixels(l, p); return SIMD3(Double(q.x) - cx, Double(q.y) - cy, 1) }
        let segs = guides.map { (hp($0.a), hp($0.b), $0.vertical) }
        let vs = segs.filter { $0.2 }, hs = segs.filter { !$0.2 }
        func vanishing(_ x: [(SIMD3<Double>, SIMD3<Double>, Bool)]) -> SIMD3<Double>? {
            guard x.count >= 2 else { return nil }
            return cross(cross(x[0].0, x[0].1), cross(x[1].0, x[1].1))
        }
        let v = vanishing(vs), h = vanishing(hs)
        // the line through the vanishing points goes to infinity
        var line: SIMD3<Double>
        if let v, let h { line = cross(v, h) }
        else if let v { line = SIMD3(0, -v.z, v.y) }       // keeps rows level
        else if let h { line = SIMD3(-h.z, 0, h.x) }       // keeps columns upright
        else { line = SIMD3(0, 0, 1) }
        guard abs(line.z) > 1e-12 else { return nil }
        line /= line.z
        let P = simd_double3x3(rows: [SIMD3(1, 0, 0), SIMD3(0, 1, 0), line])
        func apply(_ M: simd_double3x3, _ p: SIMD3<Double>) -> SIMD2<Double>? {
            let r = M * p
            guard r.z > 1e-9 else { return nil }
            return SIMD2(r.x / r.z, r.y / r.z)
        }
        // directions of the guides after the projective step, then an affine step that makes them axis-aligned
        func direction(_ x: [(SIMD3<Double>, SIMD3<Double>, Bool)]) -> SIMD2<Double>? {
            var sum = SIMD2<Double>(0, 0)
            for (a, b, _) in x {
                guard let pa = apply(P, a), let pb = apply(P, b) else { return nil }
                var d = simd_normalize(pb - pa)
                if simd_dot(d, sum) < 0 { d = -d }
                sum += d
            }
            return simd_length(sum) > 0 ? simd_normalize(sum) : nil
        }
        var M = P
        if !guidesParallelOnly {
            var dv = direction(vs) ?? SIMD2(0, 1)
            var dh = direction(hs) ?? SIMD2(1, 0)
            if dv.y < 0 { dv = -dv }
            if dh.x < 0 { dh = -dh }
            let B = simd_double2x2(columns: (dh, dv))
            guard abs(B.determinant) > 0.05 else { return nil }   // vertical and horizontal guides nearly parallel
            let Ai = B.inverse
            let A3 = simd_double3x3(rows: [SIMD3(Ai[0][0], Ai[1][0], 0), SIMD3(Ai[0][1], Ai[1][1], 0), SIMD3(0, 0, 1)])
            M = A3 * P
        }
        // keep the scale at the centre of the picture
        guard let o = apply(M, SIMD3(0, 0, 1)), let ex = apply(M, SIMD3(1, 0, 1)), let ey = apply(M, SIMD3(0, 1, 1)) else { return nil }
        let sx = 1 / max(simd_length(ex - o), 1e-9), sy = 1 / max(simd_length(ey - o), 1e-9)
        M = simd_double3x3(rows: [SIMD3(sx, 0, 0), SIMD3(0, sy, 0), SIMD3(0, 0, 1)]) * M
        return finishWarp(M, cx: cx, cy: cy, size: s)
    }

    /// Applies `M` (centre-origin pixels) to the whole picture: crops the part that would stretch too far,
    /// limits the size, and returns where the picture's corners go.
    private func finishWarp(_ Min: simd_double3x3, cx: Double, cy: Double, size s: CGSize) -> Warp? {
        var M = Min
        func apply(_ M: simd_double3x3, _ p: SIMD3<Double>) -> SIMD2<Double>? {
            let r = M * p
            guard r.z > 1e-9 else { return nil }
            return SIMD2(r.x / r.z, r.y / r.z)
        }
        // Where the guides meet close to (or inside) the picture, the part near that point would stretch
        // without limit or fold over. Keep only the part where the projective weight w stays reasonable.
        let a = M[0][2], b = M[1][2], c = M[2][2]          // w = a·x + b·y + c (centre-origin pixels)
        func w(_ x: Double, _ y: Double) -> Double { a * x + b * y + c }
        let wMin = 0.3 * c                                   // c = w at the centre
        var x0 = -cx, x1 = cx, y0 = -cy, y1 = cy
        for _ in 0..<400 {
            let cs = [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]
            let ws = cs.map { w($0.0, $0.1) }
            let worst = ws.indices.min { ws[$0] < ws[$1] }!
            guard ws[worst] < wMin else { break }
            let (xc, yc) = cs[worst]
            // move the edge that changes w the most at that corner inward
            if abs(a) * (x1 - x0) >= abs(b) * (y1 - y0) {
                if xc == x0 { x0 += (x1 - x0) * 0.01 } else { x1 -= (x1 - x0) * 0.01 }
            } else {
                if yc == y0 { y0 += (y1 - y0) * 0.01 } else { y1 -= (y1 - y0) * 0.01 }
            }
        }
        // whole pixels, so the crop matches the bitmap exactly
        x0 = (x0 + cx).rounded(.up) - cx; y0 = (y0 + cy).rounded(.up) - cy
        x1 = (x1 + cx).rounded(.down) - cx; y1 = (y1 + cy).rounded(.down) - cy
        guard x1 - x0 >= 0.1 * 2 * cx, y1 - y0 >= 0.1 * 2 * cy else { return nil }
        let cropped = x0 > -cx || y0 > -cy || x1 < cx || y1 < cy
        let crop: CGRect? = cropped ? CGRect(x: x0 + cx, y: y0 + cy, width: x1 - x0, height: y1 - y0) : nil
        let src = [SIMD3(x0, y0, 1), SIMD3(x1, y0, 1), SIMD3(x1, y1, 1), SIMD3(x0, y1, 1)]
        var pts = src.compactMap { apply(M, $0) }
        guard pts.count == 4 else { return nil }
        // strongly converging lines spread the far side out a lot: shrink the whole result to a sensible size
        var W = pts.map(\.x).max()! - pts.map(\.x).min()!, H = pts.map(\.y).max()! - pts.map(\.y).min()!
        let limit = min(16000, 1.5 * Double(max(s.width, s.height)))
        if max(W, H) > limit {
            let k = limit / max(W, H)
            M = simd_double3x3(rows: [SIMD3(k, 0, 0), SIMD3(0, k, 0), SIMD3(0, 0, 1)]) * M
            pts = pts.map { $0 * k }
            W *= k; H *= k
        }
        let minX = pts.map(\.x).min()!, minY = pts.map(\.y).min()!
        guard W >= 1, H >= 1 else { return nil }
        return (M, minX, minY, pts.map { CGPoint(x: $0.x - minX, y: $0.y - minY) }, CGSize(width: W.rounded(), height: H.rounded()), crop)
    }

    /// Live preview of the guided correction, fitted in `box` pixels.
    func guidePreview(box: CGSize) -> CGImage? {
        guard let l = perspLayer, let w = guideWarp() else { return nil }
        let full = R.filtered(l)
        var small = R.proxy(full, id: l.id)
        if let c = w.crop {
            let f = CGFloat(small.width) / CGFloat(full.width)
            let r = CGRect(x: c.minX * f, y: c.minY * f, width: c.width * f, height: c.height * f).integral
                .intersection(CGRect(x: 0, y: 0, width: small.width, height: small.height))
            guard let cut = small.cropping(to: r) else { return nil }
            small = cut
        }
        let k = min(box.width / w.size.width, box.height / w.size.height, 1)
        let size = CGSize(width: max(1, (w.size.width * k).rounded()), height: max(1, (w.size.height * k).rounded()))
        let slot = "guides|\(box)"
        let key = "\(ObjectIdentifier(small).hashValue)|\(w.corners)|\(size)"
        if let c = R.perspPreviewCache[slot], c.key == key { return c.img }
        guard let img = R.warp(small, to: w.corners.map { CGPoint(x: $0.x * k, y: $0.y * k) }, size: size) else { return nil }
        if R.perspPreviewCache.count > 4 { R.perspPreviewCache.removeAll() }
        R.perspPreviewCache[slot] = (key, img)
        return img
    }

    /// Applies the guided correction to the selected image layer.
    func applyGuides() {
        guard let i = activeIndex, layers[i].kind == .image else { showToast("画像レイヤーを選択してください"); return }
        if perspMode == "points" {
            guard perspPoints.count == 4 else { showToast("長方形にしたい所の四隅を 4 点クリックしてください"); return }
        } else {
            guard !guides.isEmpty else { showToast("まっすぐにしたい線を引いてください"); return }
        }
        guard let w = guideWarp() else { showToast("補正できませんでした（点や線の位置を確かめてください）"); return }
        if commitTask != nil { commit() }
        var src = R.source(layers[i])
        if let c = w.crop {
            guard let cut = src.cropping(to: c) else { showToast("補正できませんでした"); return }
            src = cut
        }
        guard let out = R.warp(src, to: w.corners, size: w.size) else { showToast("補正できませんでした"); return }
        var l = layers[i]
        let centre = CGPoint(x: l.cx, y: l.cy)
        l.image = R.normalize(out)
        l.lens = 0; l.rot = 0; l.flipX = false; l.flipY = false
        if perspFitCanvas {
            let W = out.width, H = out.height
            let dx = Double(W) / 2 - centre.x, dy = Double(H) / 2 - centre.y
            layers = layers.map { var o = $0; o.cx += dx; o.cy += dy; return o }
            l.cx = Double(W) / 2; l.cy = Double(H) / 2; l.scale = 1; l.stretch = 1
            layers[i] = l
            docW = W; docH = H; crop = nil; selection = nil
            fit()
        } else {
            layers[i] = l
        }
        commit()
        guides = []
        resetPersp()
        showToast("補正しました（\(out.width)×\(out.height)）\(w.crop != nil ? "。線が交わる近くは切り落としました" : "")")
    }
}
