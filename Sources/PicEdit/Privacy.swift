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

/// Something "顔を探す" / "文字を探す" found: a face or a line of text.
struct MaskCandidate: Identifiable, Equatable {
    enum Kind { case face, text }
    var id = UUID()
    var rect: CGRect          // document pixels
    var kind: Kind
    var label: String         // 顔, 電話番号, メール…, or the text itself for plain text
    var on: Bool
}

extension EditorModel {
    // MARK: masking

    /// Hides the selection on every picture layer under it.
    func maskSelection() {
        guard let s = selection else { showToast("隠したい所を範囲選択してください"); return }
        let n = applyMasks([(s.path, s.rect, maskStyle)])
        if n > 0 { showToast("選択範囲を\(maskStyle.label)で隠しました") }
    }

    /// Hides the candidates that are turned on; faces with the chosen style, text with the text style.
    func maskCandidatesNow() {
        let on = maskCandidates.filter(\.on)
        guard !on.isEmpty else { showToast("隠す候補がありません（枠をクリックで選べます）"); return }
        let regions = on.map { c in (CGPath(rect: c.rect, transform: nil), c.rect, c.kind == .face ? maskStyle : textMaskStyle) }
        if applyMasks(regions) > 0 {
            maskCandidates = []
            showToast("\(on.count) か所を隠しました")
        }
    }

    /// Applies the masks to all picture layers (shown or hidden) that overlap them, so the
    /// hidden pixels are gone from the saved file too. Text layers are left as they are.
    /// Returns how many layers were changed.
    @discardableResult
    func applyMasks(_ regions: [(path: CGPath, rect: CGRect, style: MaskStyle)]) -> Int {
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

    func mask(_ l: inout Layer, _ regions: [(path: CGPath, rect: CGRect, style: MaskStyle)]) {
        rasterize(&l)
        guard let src = l.image else { return }
        let w = CGFloat(src.width), h = CGFloat(src.height)
        let full = CGRect(x: 0, y: 0, width: w, height: h)
        let ctx = R.flippedContext(src.width, src.height)
        Renderer.drawUpright(ctx, src, full)
        var t = docToLayer(l, w, h)
        for r in regions {
            guard let p = r.path.copy(using: &t) else { continue }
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
            ctx.addPath(p); ctx.clip()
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

    // MARK: finding faces and text

    func toggleCandidate(at p: CGPoint) -> Bool {
        // smallest box under the point, so a word inside a bigger box can be picked
        guard let i = maskCandidates.indices.filter({ maskCandidates[$0].rect.contains(p) })
            .min(by: { maskCandidates[$0].rect.width * maskCandidates[$0].rect.height < maskCandidates[$1].rect.width * maskCandidates[$1].rect.height })
        else { return false }
        maskCandidates[i].on.toggle()
        return true
    }

    func setAllCandidates(_ on: Bool) {
        for i in maskCandidates.indices { maskCandidates[i].on = on }
    }

    /// Looks for faces or text in the picture as shown. Runs on this Mac only (Vision); nothing is sent anywhere.
    func findCandidates(faces: Bool) {
        guard hasDoc, !maskDetecting else { return }
        if commitTask != nil { commit() }
        // work on at most ~4000 px: enough for small text, quick enough
        let k = min(1, 4000 / CGFloat(max(docW, docH)))
        guard let img = R.composite(layers: layers, bg: bg, w: docW, h: docH, scale: k, opaque: true) else { return }
        let W = CGFloat(docW), H = CGFloat(docH)
        maskDetecting = true
        let box = SendableImage(img)
        Task.detached(priority: .userInitiated) {
            let found = faces ? Self.detectFaces(box.img, W, H) : Self.detectText(box.img, W, H)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.maskDetecting = false
                let kind: MaskCandidate.Kind = faces ? .face : .text
                self.maskCandidates.removeAll { $0.kind == kind }
                self.maskCandidates += found
                let on = found.filter(\.on).count
                if found.isEmpty {
                    self.showToast(faces ? "顔は見つかりませんでした" : "文字は見つかりませんでした")
                } else if faces {
                    self.showToast("顔が \(found.count) か所見つかりました")
                } else {
                    self.showToast("文字が \(found.count) 行見つかりました（個人情報らしいもの \(on) 行）")
                }
            }
        }
    }

    /// Vision's normalised rect (y-up) → document rect (y-down).
    nonisolated static func docRect(_ r: CGRect, _ W: CGFloat, _ H: CGFloat) -> CGRect {
        CGRect(x: r.minX * W, y: (1 - r.maxY) * H, width: r.width * W, height: r.height * H)
    }

    nonisolated static func detectFaces(_ img: CGImage, _ W: CGFloat, _ H: CGFloat) -> [MaskCandidate] {
        let req = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
        return (req.results ?? []).map { o in
            var r = docRect(o.boundingBox, W, H)
            // the box is tight around the eyes–chin: grow it to take in the forehead, hair and ears
            r = r.insetBy(dx: -r.width * 0.22, dy: -r.height * 0.22)
            r.origin.y -= r.height * 0.08
            return MaskCandidate(rect: r.intersection(CGRect(x: 0, y: 0, width: W, height: H)), kind: .face, label: "顔", on: true)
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
