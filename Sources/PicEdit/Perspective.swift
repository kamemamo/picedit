import CoreGraphics
import Foundation

/// Perspective correction: four corners dragged onto a flat surface (a building wall, a floor…)
/// are mapped onto a rectangle, so its corners become right angles — handy for texture / material sources.
extension EditorModel {
    /// The layer the perspective tool works on (image layers only).
    var perspLayer: Layer? { active.flatMap { $0.kind == .image ? $0 : nil } }

    /// Puts the four handles a little inside the selected layer's corners.
    func resetPersp() {
        guard let a = perspLayer else { perspCorners = nil; return }
        let c = CGPoint(x: a.cx, y: a.cy)
        perspCorners = corners(a).map { CGPoint(x: c.x + ($0.x - c.x) * 0.8, y: c.y + ($0.y - c.y) * 0.8) }
    }

    /// Document point → pixel of the layer's (lens-corrected) source image, y-down.
    func toLayerPixels(_ l: Layer, _ p: CGPoint) -> CGPoint {
        let s = R.size(l)
        let a = -l.rot * .pi / 180
        let dx = p.x - l.cx, dy = p.y - l.cy
        let rx = dx * cos(a) - dy * sin(a), ry = dx * sin(a) + dy * cos(a)
        return CGPoint(x: rx / (l.scale * (l.flipX ? -1 : 1)) + s.width / 2,
                       y: ry / (l.scale * (l.flipY ? -1 : 1)) + s.height / 2)
    }

    private var perspQuadPixels: [CGPoint]? {
        guard let l = perspLayer, let c = perspCorners, c.count == 4 else { return nil }
        return c.map { toLayerPixels(l, $0) }
    }

    /// Size estimated from the lengths of the quad's sides, in source pixels.
    var perspAutoSize: CGSize {
        guard let q = perspQuadPixels else { return CGSize(width: 1024, height: 1024) }
        func d(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
        return CGSize(width: ((d(q[0], q[1]) + d(q[3], q[2])) / 2).rounded(),
                      height: ((d(q[0], q[3]) + d(q[1], q[2])) / 2).rounded())
    }

    var perspOutputSize: CGSize {
        switch perspSize {
        case "auto": return perspAutoSize
        case "custom": return CGSize(width: perspW.rounded(), height: perspH.rounded())
        default: let n = Double(perspSize) ?? 1024; return CGSize(width: n, height: n)
        }
    }

    /// Live preview of the corrected picture (with the layer's colour settings), fitted in `box` pixels.
    func perspPreview(box: CGSize) -> CGImage? {
        guard let l = perspLayer, let q = perspQuadPixels else { return nil }
        let out = perspOutputSize
        guard out.width >= 1, out.height >= 1 else { return nil }
        let full = R.filtered(l)
        let small = R.proxy(full, id: l.id)
        let f = CGFloat(small.width) / CGFloat(full.width)
        let k = min(box.width / out.width, box.height / out.height)
        let size = CGSize(width: max(1, (out.width * k).rounded()), height: max(1, (out.height * k).rounded()))
        let slot = "\(box)"
        let key = "\(ObjectIdentifier(small).hashValue)|\(q)|\(size)"
        if let c = R.perspPreviewCache[slot], c.key == key { return c.img }
        guard let img = R.rectify(small, quad: q.map { CGPoint(x: $0.x * f, y: $0.y * f) }, size: size) else { return nil }
        if R.perspPreviewCache.count > 4 { R.perspPreviewCache.removeAll() }
        R.perspPreviewCache[slot] = (key, img)
        return img
    }

    /// Replaces the selected image layer with the corrected picture.
    func applyPerspective() {
        guard let i = activeIndex, layers[i].kind == .image, let q = perspQuadPixels, let corners = perspCorners else {
            showToast("画像レイヤーを選択してください"); return
        }
        let size = perspOutputSize
        guard size.width >= 1, size.height >= 1, size.width <= 16000, size.height <= 16000 else {
            showToast("仕上がりのサイズは 1〜16000 px にしてください"); return
        }
        if commitTask != nil { commit() }
        guard let out = R.rectify(R.source(layers[i]), quad: q, size: size) else {
            showToast("補正できませんでした（四隅の位置を確かめてください）"); return
        }
        var l = layers[i]
        let centre = CGPoint(x: corners.map(\.x).reduce(0, +) / 4, y: corners.map(\.y).reduce(0, +) / 4)
        l.image = R.normalize(out)
        l.lens = 0; l.rot = 0; l.flipX = false; l.flipY = false
        if perspFitCanvas {
            // canvas becomes the corrected picture; other layers keep their place relative to it
            let w = out.width, h = out.height
            let dx = Double(w) / 2 - centre.x, dy = Double(h) / 2 - centre.y
            layers = layers.map { var o = $0; o.cx += dx; o.cy += dy; return o }
            l.cx = Double(w) / 2; l.cy = Double(h) / 2; l.scale = 1
            layers[i] = l
            docW = w; docH = h; crop = nil; selection = nil
            fit()
        } else {
            l.cx = centre.x; l.cy = centre.y
            layers[i] = l
        }
        commit()
        resetPersp()
        showToast("パースを補正しました（\(out.width)×\(out.height)）")
    }
}
