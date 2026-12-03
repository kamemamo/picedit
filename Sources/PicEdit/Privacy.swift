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

/// What a click or drag on the picture does with the mask tool.
enum PickMode: String, CaseIterable, Identifiable {
    case pick, rect, color, add, erase
    var id: String { rawValue }
    var label: String {
        switch self { case .pick: "人"; case .rect: "四角"; case .color: "色"; case .add: "足す"; case .erase: "消す" }
    }
    var help: String {
        switch self { case .pick: "人をクリック"; case .rect: "四角で囲む"; case .color: "同じ色をクリック"; case .add: "ブラシで足す"; case .erase: "ブラシで消す" }
    }
    var symbol: String {
        switch self { case .pick: "person"; case .rect: "rectangle.dashed"; case .color: "eyedropper"; case .add: "paintbrush.pointed"; case .erase: "eraser" }
    }
    var isBrush: Bool { self == .add || self == .erase }
}

/// Something to hide: a person picked by clicking, an area drawn round, or a line of text "文字を探す" found.
struct MaskCandidate: Identifiable, Equatable {
    enum Kind { case person, area, color, text }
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
        guard !on.isEmpty else { showToast("隠すものが選ばれていません"); return }
        let regions = on.map { c in
            MaskRegion(rect: c.rect, path: c.shape == nil ? CGPath(rect: c.rect, transform: nil) : nil, shape: c.shape,
                       style: c.kind == .text ? textMaskStyle : maskStyle)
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
        let px = PersonFinder.grayBytes(s)
        guard let b = PersonFinder.bounds(px, s.width, s.height), let img = s.cropping(to: b) else { return nil }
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
            guard let img = PersonFinder.gray([UInt8](repeating: 0, count: w * h), w, h) else { return }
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
        // smallest box under the point, so a word inside a bigger box can be picked (not the brush layer);
        // a person only where they are, not anywhere in their box (someone else may be there)
        func under(_ c: MaskCandidate) -> Bool {
            guard !c.brush, c.rect.contains(p) else { return false }
            guard let s = c.shape else { return true }
            let x = Int((p.x - c.rect.minX) / c.rect.width * CGFloat(s.width)), y = Int((p.y - c.rect.minY) / c.rect.height * CGFloat(s.height))
            let px = PersonFinder.grayBytes(s)
            return x >= 0 && x < s.width && y >= 0 && y < s.height && px[y * s.width + x] > 127
        }
        guard let i = maskCandidates.indices.filter({ under(maskCandidates[$0]) })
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

    /// Adds the rectangle drawn with "四角で囲む" as something to hide.
    func addArea(_ r: CGRect) {
        saveCandidates()
        maskCandidates.append(MaskCandidate(rect: r, kind: .area, label: "四角", on: true))
    }

    /// 「同じ色」: the parts like the colour at `p` (document) become a candidate.
    /// With `replacing`, that candidate is worked out again (the settings changed) instead.
    func pickColor(at p: CGPoint, replacing old: UUID? = nil) {
        guard hasDoc else { return }
        guard !maskDetecting else { if old != nil { colorRepickPending = true } else { showToast("探しています…") }; return }
        guard let (img, k) = searchImage() else { return }
        maskDetecting = true
        let box = SendableImage(img), tol = colorTolerance, joined = colorContiguous
        let pp = CGPoint(x: p.x * k, y: p.y * k)
        Task.detached(priority: .userInitiated) {
            var found: (rect: CGRect, shape: CGImage)?
            let w = box.img.width, h = box.img.height
            if let px = ColorRegion.mask(box.img, at: pp, tolerance: tol, contiguous: joined), let b = PersonFinder.bounds(px, w, h) {
                let bx = Int(b.minX), by = Int(b.minY), bw = Int(b.width), bh = Int(b.height)
                var part = [UInt8](repeating: 0, count: bw * bh)
                for y in 0..<bh { for x in 0..<bw { part[y * bw + x] = px[(by + y) * w + bx + x] } }
                if let s = PersonFinder.gray(part, bw, bh) { found = (b, s) }
            }
            let result = found.map { SendableShape(rect: $0.rect, img: $0.shape) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.maskDetecting = false
                let i = old.flatMap { id in self.maskCandidates.firstIndex { $0.id == id } }
                if let f = result {
                    let r = CGRect(x: f.rect.minX / k, y: f.rect.minY / k, width: f.rect.width / k, height: f.rect.height / k)
                    let c = MaskCandidate(rect: r, kind: .color, label: "同じ色", on: true, shape: f.img)
                    if let i { self.maskCandidates[i] = c } else if old == nil { self.saveCandidates(); self.maskCandidates.append(c) }
                    if old == nil || i != nil { self.colorPick = (c.id, p) }
                } else if old == nil {
                    self.showToast("同じ色の所が見つかりませんでした")
                }
                if self.colorRepickPending { self.colorRepickPending = false; self.repickColor() }
            }
        }
    }

    /// The settings of 「同じ色」 changed: the last pick is worked out again with them.
    func repickColor() {
        guard tool == .mask, let c = colorPick, maskCandidates.contains(where: { $0.id == c.id }) else { return }
        pickColor(at: c.at, replacing: c.id)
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
            let found = PersonFinder.person(at: pp, in: box.img, head: head)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.maskDetecting = false
                guard let (m, gotHead) = found else {
                    self.showToast("ここに人は見つかりませんでした（「四角」で囲んで隠すこともできます）"); return
                }
                let r = CGRect(x: m.rect.minX / k, y: m.rect.minY / k, width: m.rect.width / k, height: m.rect.height / k)
                self.saveCandidates()
                self.maskCandidates.append(MaskCandidate(rect: r, kind: .person, label: gotHead ? "頭" : "人", on: true, shape: m.img))
                if head && !gotHead { self.showToast("顔が見えないので、人全体を選びました") }
            }
        }
    }

    nonisolated static func detectText(_ img: CGImage, _ W: CGFloat, _ H: CGFloat) -> [MaskCandidate] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.recognitionLanguages = ["ja-JP", "en-US"]
        req.usesLanguageCorrection = false   // keep numbers and addresses as written
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        return (req.results ?? []).compactMap { o in
            guard let c = o.topCandidates(1).first else { return nil }
            var r = PersonFinder.docRect(o.boundingBox, W, H)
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

private struct SendableShape: @unchecked Sendable {
    let rect: CGRect
    let img: CGImage
}
