import AppKit
import CoreImage
import Vision

/// How an area is hidden.
enum MaskStyle: String, CaseIterable, Identifiable {
    case mosaic, blur, fill
    var id: String { rawValue }
    var label: String {
        switch self { case .mosaic: "モザイク"; case .blur: "ぼかし"; case .fill: "塗りつぶし" }
    }
}

/// Mosaic block / blur size, relative to the area's shorter side.
enum MaskCoarse: String, CaseIterable, Identifiable {
    case fine, normal, coarse
    var id: String { rawValue }
    var label: String {
        switch self { case .fine: "細かい"; case .normal: "普通"; case .coarse: "粗い" }
    }
    var fraction: CGFloat {
        switch self { case .fine: 1 / 12; case .normal: 1 / 8; case .coarse: 1 / 5 }
    }
}

/// What clicking a person picks.
enum PickShape: String, CaseIterable, Identifiable {
    case body, head
    var id: String { rawValue }
    var label: String { self == .body ? "人全体" : "頭だけ" }
}

/// What a click or drag does while "人を隠す" is on.
enum PickMode: String, CaseIterable, Identifiable {
    case pick, add, erase
    var id: String { rawValue }
    var label: String {
        switch self { case .pick: "人を選ぶ"; case .add: "ブラシで足す"; case .erase: "ブラシで消す" }
    }
}

/// Something to hide: a person picked by clicking, or a line of text "文字を探す" found.
struct MaskCandidate: Identifiable, Equatable {
    enum Kind { case person, text }
    var id = UUID()
    var rect: CGRect          // document pixels
    var kind: Kind
    var label: String         // 人, 頭, 電話番号, メール…, or the text itself for plain text
    var on: Bool
    /// The outline to hide, covering `rect` (grey, white = hide; row 0 = top). nil: the whole rect.
    var shape: CGImage? = nil
    /// Painted with the "足す" brush (covers the whole document).
    var brush = false
}

/// One area to hide: a path, or a grey mask image laid over `rect` (document coordinates).
struct MaskRegion {
    var rect: CGRect
    var path: CGPath? = nil
    var shape: CGImage? = nil
    var style: MaskStyle
}

/// One person's outline, cut to where it is (pixels of the picture Vision looked at, y-down).
struct PersonMask {
    var rect: CGRect
    var img: CGImage        // grey, white = person, row 0 = top; size = rect
    var px: [UInt8]
    var area: Int { px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) } }
}

extension EditorModel {
    // MARK: masking

    /// Hides the selection on every picture layer under it.
    func maskSelection() {
        guard let s = selection else { showToast("隠したい所を範囲選択してください"); return }
        let n = applyMasks([MaskRegion(rect: s.rect, path: s.path, style: maskStyle)])
        if n > 0 { showToast("選択範囲を\(maskStyle.label)で隠しました") }
    }

    /// Hides the candidates that are turned on; faces with the chosen style, text with the text style.
    func maskCandidatesNow() {
        let on = maskCandidates.filter(\.on).compactMap(Self.tightened)
        guard !on.isEmpty else { showToast("隠す候補がありません（枠をクリックで選べます）"); return }
        let regions = on.map { c in
            MaskRegion(rect: c.rect, path: c.shape == nil ? CGPath(rect: c.rect, transform: nil) : nil, shape: c.shape,
                       style: c.kind == .person ? maskStyle : textMaskStyle)
        }
        if applyMasks(regions) > 0 {
            maskCandidates = []; candidateUndo = []
            showToast("\(on.count) か所を隠しました")
        }
    }

    /// Applies the masks to all picture layers (shown or hidden) that overlap them, so the
    /// hidden pixels are gone from the saved file too. Text layers are left as they are.
    /// Returns how many layers were changed.
    @discardableResult
    func applyMasks(_ regions: [MaskRegion]) -> Int {
        guard hasDoc, !regions.isEmpty else { return 0 }
        if commitTask != nil { commit() }
        var changed = 0
        for i in layers.indices where layers[i].kind == .image && layers[i].image != nil {
            let box = layerBounds(layers[i])
            let mine = regions.filter { $0.rect.intersects(box) }
            guard !mine.isEmpty else { continue }
            mask(&layers[i], mine)
            changed += 1
        }
        if changed == 0 {
            showToast("隠せる画像レイヤーがありません（文字レイヤーは対象外です）")
            return 0
        }
        commit()
        return changed
    }

    /// The layer's bounding box in document coordinates.
    private func layerBounds(_ l: Layer) -> CGRect {
        let q = corners(l)
        let xs = q.map(\.x), ys = q.map(\.y)
        return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }

    /// Document coordinates → the layer's own pixels (y-down), as `erase` does it.
    private func docToLayer(_ l: Layer, _ w: CGFloat, _ h: CGFloat) -> CGAffineTransform {
        CGAffineTransform(translationX: w / 2, y: h / 2)
            .scaledBy(x: 1 / (l.scale * (l.flipX ? -1 : 1)), y: 1 / (l.scaleY * (l.flipY ? -1 : 1)))
            .rotated(by: -l.rot * .pi / 180)
            .translatedBy(x: -l.cx, y: -l.cy)
    }

    func mask(_ l: inout Layer, _ regions: [MaskRegion]) {
        rasterize(&l)
        guard let src = l.image else { return }
        let w = CGFloat(src.width), h = CGFloat(src.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let ctx = R.flippedContext(src.width, src.height)
        Renderer.drawUpright(ctx, src, full)
        var t = docToLayer(l, w, h)
        for r in regions {
            guard let p = (r.path ?? CGPath(rect: r.rect, transform: nil)).copy(using: &t) else { continue }
            let box = p.boundingBoxOfPath.integral.intersection(full)
            guard !box.isNull, box.width >= 1, box.height >= 1 else { continue }
            let size = max(2, min(box.width, box.height) * maskCoarse.fraction)
            var patch: CGImage?
            switch r.style {
            case .fill:
                break
            case .mosaic:
                if let cur = ctx.makeImage(), let cut = cur.cropping(to: box) { patch = Self.pixelate(cut, block: Int(size.rounded())) }
            case .blur:
                if let cur = ctx.makeImage() { patch = blurred(cur, box: box, sigma: size * 0.8) }
            }
            ctx.saveGState()
            if let shape = r.shape {
                // the mask image is laid over the region's rect in document coordinates
                ctx.concatenate(t)
                ctx.translateBy(x: r.rect.minX, y: r.rect.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.clip(to: CGRect(origin: .zero, size: r.rect.size), mask: shape)
                ctx.scaleBy(x: 1, y: -1); ctx.translateBy(x: -r.rect.minX, y: -r.rect.maxY)
                ctx.concatenate(t.inverted())
            } else {
                ctx.addPath(p); ctx.clip()
            }
            if r.style == .fill {
                ctx.setFillColor(maskColor.cg); ctx.fill(box)
            } else if let patch {
                ctx.setBlendMode(.copy)   // replace, so nothing of the original shows through semi-transparent pixels
                Renderer.drawUpright(ctx, patch, box)
            }
            ctx.restoreGState()
        }
        l.image = ctx.makeImage()   // also drops the original file bytes, so a saved document has only the masked pixels
    }

    /// Each `block`×`block` square becomes the average of its pixels (grid from the patch's top-left).
    nonisolated static func pixelate(_ img: CGImage, block: Int) -> CGImage? {
        let w = img.width, h = img.height, b = max(1, block)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
        var y0 = 0
        while y0 < h {
            let y1 = min(h, y0 + b)
            var x0 = 0
            while x0 < w {
                let x1 = min(w, x0 + b)
                var sum = [Int](repeating: 0, count: 4)
                for y in y0..<y1 { for x in x0..<x1 { let o = (y * w + x) * 4; for c in 0..<4 { sum[c] += Int(px[o + c]) } } }
                let n = (y1 - y0) * (x1 - x0)
                let avg = sum.map { UInt8(($0 + n / 2) / n) }
                for y in y0..<y1 { for x in x0..<x1 { let o = (y * w + x) * 4; for c in 0..<4 { px[o + c] = avg[c] } } }
                x0 = x1
            }
            y0 = y1
        }
        return ctx.makeImage()
    }

    /// A strong Gaussian blur of `box` (y-down pixels of `img`), using the pixels around it too.
    private func blurred(_ img: CGImage, box: CGRect, sigma: CGFloat) -> CGImage? {
        let H = CGFloat(img.height)
        // Core Image is y-up
        let r = CGRect(x: box.minX, y: H - box.maxY, width: box.width, height: box.height)
        let out = CIImage(cgImage: img).clampedToExtent().applyingGaussianBlur(sigma: Double(sigma)).cropped(to: r)
        return R.ci.createCGImage(out, from: r)
    }

    /// A shaped candidate cut down to where its shape is painted (nil when nothing is).
    nonisolated static func tightened(_ c: MaskCandidate) -> MaskCandidate? {
        guard let s = c.shape else { return c }
        let px = grayBytes(s)
        guard let b = bounds(px, s.width, s.height), let img = s.cropping(to: b) else { return nil }
        var t = c
        let sx = c.rect.width / CGFloat(s.width), sy = c.rect.height / CGFloat(s.height)
        t.rect = CGRect(x: c.rect.minX + b.minX * sx, y: c.rect.minY + b.minY * sy, width: b.width * sx, height: b.height * sy)
        t.shape = img
        return t
    }

    // MARK: editing the candidates

    private func saveCandidates() {
        candidateUndo.append(maskCandidates)
        if candidateUndo.count > 40 { candidateUndo.removeFirst() }
    }

    /// "ひとつ戻す": the candidates as they were before the last pick, toggle or brush stroke.
    func undoCandidates() {
        guard let last = candidateUndo.popLast() else { return }
        maskCandidates = last
    }

    /// Starts a brush stroke at `p` (document): "足す" paints more to hide, "消す" takes away
    /// from every shaped candidate it passes over.
    func beginBrush(at p: CGPoint) {
        saveCandidates()
        brushContexts = [:]
        if pickMode == .add, !maskCandidates.contains(where: \.brush) {
            let k = min(1, 3000 / CGFloat(max(docW, docH)))
            let w = max(1, Int(CGFloat(docW) * k)), h = max(1, Int(CGFloat(docH) * k))
            guard let img = Self.gray([UInt8](repeating: 0, count: w * h), w, h) else { return }
            maskCandidates.append(MaskCandidate(rect: CGRect(x: 0, y: 0, width: docW, height: docH), kind: .person, label: "",
                                                on: true, shape: img, brush: true))
        }
        brush(from: p, to: p)
    }

    func brush(from a: CGPoint, to b: CGPoint) {
        let r = CGFloat(brushSize) / 2 / zoom   // brush size is on screen
        let reach = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)).insetBy(dx: -r, dy: -r)
        var list = maskCandidates
        for i in list.indices {
            let c = list[i]
            guard let shape = c.shape, c.on else { continue }
            if pickMode == .add ? !c.brush : !c.rect.intersects(reach) { continue }
            let w = shape.width, h = shape.height
            let ctx: CGContext
            if let x = brushContexts[c.id] { ctx = x } else {
                guard let x = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { continue }
                x.draw(shape, in: CGRect(x: 0, y: 0, width: w, height: h))
                x.setLineCap(.round); x.setLineJoin(.round)
                brushContexts[c.id] = x; ctx = x
            }
            // document → this shape's pixels (y-up)
            let sx = CGFloat(w) / c.rect.width, sy = CGFloat(h) / c.rect.height
            func q(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - c.rect.minX) * sx, y: CGFloat(h) - (p.y - c.rect.minY) * sy) }
            ctx.setStrokeColor(gray: pickMode == .add ? 1 : 0, alpha: 1)
            ctx.setLineWidth(2 * r * sx)
            ctx.move(to: q(a)); ctx.addLine(to: q(b)); ctx.strokePath()
            list[i].shape = ctx.makeImage()
        }
        maskCandidates = list
    }

    func endBrush() { brushContexts = [:] }

    func clearCandidates() {
        saveCandidates()
        maskCandidates = []
    }

    // MARK: finding people and text

    func toggleCandidate(at p: CGPoint) -> Bool {
        // smallest box under the point, so a word inside a bigger box can be picked (not the brush layer)
        guard let i = maskCandidates.indices.filter({ !maskCandidates[$0].brush && maskCandidates[$0].rect.contains(p) })
            .min(by: { maskCandidates[$0].rect.width * maskCandidates[$0].rect.height < maskCandidates[$1].rect.width * maskCandidates[$1].rect.height })
        else { return false }
        saveCandidates()
        maskCandidates[i].on.toggle()
        return true
    }

    func setAllCandidates(_ on: Bool) {
        for i in maskCandidates.indices { maskCandidates[i].on = on }
    }

    /// Looks for text in the picture as shown. Runs on this Mac only (Vision); nothing is sent anywhere.
    func findText() {
        guard hasDoc, !maskDetecting, let (img, _) = searchImage() else { return }
        let W = CGFloat(docW), H = CGFloat(docH)
        maskDetecting = true
        let box = SendableImage(img)
        Task.detached(priority: .userInitiated) {
            let text = Self.detectText(box.img, W, H)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.maskDetecting = false
                self.maskCandidates.removeAll { $0.kind == .text }
                self.maskCandidates += text
                let on = text.filter(\.on).count
                self.showToast(text.isEmpty ? "文字は見つかりませんでした" : "文字が \(text.count) 行見つかりました（個人情報らしいもの \(on) 行）")
            }
        }
    }

    /// The picture as shown, at most ~4000 px (enough for small text and fine outlines), and its scale.
    private func searchImage() -> (CGImage, CGFloat)? {
        if commitTask != nil { commit() }
        let k = min(1, 4000 / CGFloat(max(docW, docH)))
        if let c = searchCache, c.version == contentVersion, c.k == k { return (c.img, k) }
        guard let img = R.composite(layers: layers, bg: bg, w: docW, h: docH, scale: k, opaque: true) else { return nil }
        searchCache = (contentVersion, k, img)
        return (img, k)
    }

    /// "人を隠す": the person at `p` (document) becomes a candidate, in their own outline.
    func pickPerson(at p: CGPoint) {
        guard hasDoc else { return }
        guard !maskDetecting else { showToast("探しています…"); return }
        guard let (img, k) = searchImage() else { return }
        maskDetecting = true
        let box = SendableImage(img), head = pickShape == .head
        let pp = CGPoint(x: p.x * k, y: p.y * k)
        Task.detached(priority: .userInitiated) {
            let found = Self.person(at: pp, in: box.img, head: head)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.maskDetecting = false
                guard let (m, gotHead) = found else {
                    self.showToast("ここに人は見つかりませんでした（範囲選択で囲んで隠すこともできます）"); return
                }
                let r = CGRect(x: m.rect.minX / k, y: m.rect.minY / k, width: m.rect.width / k, height: m.rect.height / k)
                self.saveCandidates()
                self.maskCandidates.append(MaskCandidate(rect: r, kind: .person, label: gotHead ? "頭" : "人", on: true, shape: m.img))
                if head && !gotHead { self.showToast("顔が見えないので、人全体を選びました") }
            }
        }
    }

    /// Vision's normalised rect (y-up) → rect in a picture of w×h (y-down).
    nonisolated static func docRect(_ r: CGRect, _ W: CGFloat, _ H: CGFloat) -> CGRect {
        CGRect(x: r.minX * W, y: (1 - r.maxY) * H, width: r.width * W, height: r.height * H)
    }

    /// The person at `p` (pixels of `img`, y-down): Vision looks at a part of the picture around
    /// the point, small first (a finer outline, and fewer people to tell apart), larger when the
    /// person does not fit. With `head`, only the head (if a face is seen). nil: nobody there.
    nonisolated static func person(at p: CGPoint, in img: CGImage, head: Bool) -> (PersonMask, Bool)? {
        let iw = CGFloat(img.width), ih = CGFloat(img.height)
        let full = CGRect(x: 0, y: 0, width: iw, height: ih)
        let S = min(iw, ih)
        let ci = CIContext(options: [.workingColorSpace: NSNull()])
        let sizes: [CGFloat] = [0.3, 0.5, 0.75].map { $0 * S }.filter { $0 >= 200 } + [0]   // 0 = the whole picture
        for (n, s) in sizes.enumerated() {
            let last = n == sizes.count - 1
            var t = full
            if s > 0 {
                t = CGRect(x: clampv(p.x - s / 2, 0, iw - s), y: clampv(p.y - s / 2, 0, ih - s), width: s, height: s).integral.intersection(full)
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
            let near = Int(max(3, CGFloat(max(tw, th)) * 0.02))
            var best: (img: CGImage, px: [UInt8], hits: Int)?
            for i in obs.allInstances {
                guard let pb = try? obs.generateScaledMaskForImage(forInstances: [i], from: h),
                      let g = render(clean(CIImage(cvPixelBuffer: pb), smooth: CGFloat(max(tw, th)) * 0.0015, grow: 0), ci) else { continue }
                let px = grayBytes(g)
                var hits = 0
                for y in max(0, Int(lp.y) - near)..<min(th, Int(lp.y) + near + 1) {
                    for x in max(0, Int(lp.x) - near)..<min(tw, Int(lp.x) + near + 1) where px[y * tw + x] > 127 { hits += 1 }
                }
                let centre = Int(lp.y) >= 0 && Int(lp.y) < th && Int(lp.x) >= 0 && Int(lp.x) < tw && px[Int(lp.y) * tw + Int(lp.x)] > 127
                if centre { hits += 1_000_000 }
                if hits > 0, hits > (best?.hits ?? 0) { best = (g, px, hits) }
            }
            guard var best, let b0 = bounds(best.px, tw, th) else { continue }
            // cut off by the edge of the part (not the picture's): look at a larger part
            let cut = (b0.minX <= 1 && t.minX > 0) || (b0.maxX >= CGFloat(tw) - 1 && t.maxX < iw)
                   || (b0.minY <= 1 && t.minY > 0) || (b0.maxY >= CGFloat(th) - 1 && t.maxY < ih)
            if cut && !last { continue }
            // finer edges (hair, clothes) from the same cut-out as "lift subject" in Photos
            if let fine = subjectRefine(h, best.img, best.px, tw, th, b0, ci) { best.img = fine.0; best.px = fine.1 }
            guard let b = bounds(best.px, tw, th) else { continue }

            // grown a little so no edge of hair or clothes is left, with a soft 1-pixel edge
            let grow = max(2, b.height * 0.008)
            let mask = CIImage(cgImage: best.img).clampedToExtent()
                .applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow])
                .applyingGaussianBlur(sigma: 0.7).cropped(to: CGRect(x: 0, y: 0, width: tw, height: th))
            guard let g = render(mask, ci) else { continue }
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
    nonisolated static func subjectRefine(_ h: VNImageRequestHandler, _ img: CGImage, _ px: [UInt8], _ w: Int, _ hh: Int,
                                          _ b: CGRect, _ ci: CIContext) -> (CGImage, [UInt8])? {
        let req = VNGenerateForegroundInstanceMaskRequest()
        try? h.perform([req])
        guard let obs = req.results?.first else { return nil }
        let n = w * hh
        let area = px.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }
        guard area > 0 else { return nil }
        var fg = [UInt8](repeating: 0, count: n)
        for i in obs.allInstances {
            guard let pb = try? obs.generateScaledMaskForImage(forInstances: [i], from: h),
                  let g = render(clean(CIImage(cvPixelBuffer: pb), smooth: 1, grow: 0), ci), g.width == w, g.height == hh else { continue }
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
        guard let nearImg = render(base.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": reach]).cropped(to: full), ci),
              let coreImg = render(base.applyingFilter("CIMorphologyMinimum", parameters: ["inputRadius": reach * 0.5]).cropped(to: full), ci)
        else { return nil }
        let near = grayBytes(nearImg), core = grayBytes(coreImg)
        var out = [UInt8](repeating: 0, count: n)
        for j in 0..<n where (fg[j] > 127 && near[j] > 127) || core[j] > 127 { out[j] = 255 }
        guard let g = gray(out, w, hh) else { return nil }
        return (g, out)
    }

    nonisolated static func gray(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let d = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: d, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Smoothed, then all or nothing (no half-transparent patches), then grown by `grow` pixels.
    nonisolated static func clean(_ m: CIImage, smooth: CGFloat, grow: CGFloat) -> CIImage {
        let e = m.extent
        var o = m.clampedToExtent().applyingGaussianBlur(sigma: Double(max(1, smooth)))
            .applyingFilter("CIColorThreshold", parameters: ["inputThreshold": 0.5])
        if grow >= 1 { o = o.applyingFilter("CIMorphologyMaximum", parameters: ["inputRadius": grow]) }
        return o.cropped(to: e)
    }

    nonisolated static func render(_ m: CIImage, _ ci: CIContext) -> CGImage? {
        ci.createCGImage(m, from: m.extent, format: .L8, colorSpace: CGColorSpaceCreateDeviceGray())
    }

    /// The box around the white pixels (row 0 = top), or nil.
    nonisolated static func bounds(_ px: [UInt8], _ w: Int, _ h: Int) -> CGRect? {
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] > 127 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } }
        return x1 >= x0 ? CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1) : nil
    }

    /// Pixels of a grey image, row 0 = top.
    nonisolated static func grayBytes(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        var buf = [UInt8](repeating: 0, count: w * h)
        buf.withUnsafeMutableBytes { p in
            let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        return buf
    }

    nonisolated static func detectText(_ img: CGImage, _ W: CGFloat, _ H: CGFloat) -> [MaskCandidate] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ja-JP", "en-US"]
        req.usesLanguageCorrection = false   // keep numbers and addresses as written
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            var r = docRect(o.boundingBox, W, H)
            r = r.insetBy(dx: -r.height * 0.25, dy: -r.height * 0.2)   // a margin so no edge of a letter shows
            r = r.intersection(CGRect(x: 0, y: 0, width: W, height: H))
            guard !r.isNull, r.width >= 1, r.height >= 1 else { return nil }
            let kind = sensitiveKind(c.string)
            return MaskCandidate(rect: r, kind: .text, label: kind ?? c.string, on: kind != nil)
        }
    }

    /// What kind of personal information a line of text looks like, or nil.
    nonisolated static func sensitiveKind(_ s: String) -> String? {
        let t = s.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? s
        func has(_ pattern: String) -> Bool { t.range(of: pattern, options: .regularExpression) != nil }
        if has(#"[A-Za-z0-9._%+\-]+\s?@\s?[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#) { return "メールアドレス" }
        if has(#"(TEL|Tel|tel|電話|携帯|FAX|Fax)"#) || has(#"\b0\d{1,4}[-(\s]\d{1,4}[-)\s]\d{3,4}\b"#) || has(#"\b0[789]0\d{8}\b"#) { return "電話番号" }
        if has(#"〒|(?<![\d\-])\d{3}-\d{4}(?![\d\-])"#) { return "郵便番号・住所" }
        if has(#"(北海道|東京都|京都府|大阪府|.{2,3}県).{1,8}(市|区|町|村|郡)"#) || has(#"\d+丁目|\d+番地?|\d+-\d+-\d+"#) { return "住所" }
        if has(#"(https?://|www\.)"#) { return "URL" }
        // card / account / ID numbers: a run of 6 or more digits (spaces and hyphens between allowed)
        let digits = t.replacingOccurrences(of: #"[\s\-]"#, with: "", options: .regularExpression)
        if digits.range(of: #"\d{6,}"#, options: .regularExpression) != nil { return "番号" }
        if let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue | NSTextCheckingResult.CheckingType.address.rawValue),
           let m = d.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) {
            return m.resultType == .address ? "住所" : "電話番号"
        }
        return nil
    }
}

/// CGImage handed to a background task (it is immutable).
private struct SendableImage: @unchecked Sendable {
    let img: CGImage
    init(_ img: CGImage) { self.img = img }
}
