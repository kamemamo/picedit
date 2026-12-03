import CoreGraphics
import CoreML
import Foundation
import Vision

// Segment Anything 2.1 (Meta, converted to Core ML by Apple; Apache-2.0): given a point on a
// person and the box around them, it outlines that one person — much better than Vision's own
// person outline where people touch, and it takes in hats, bags and shoes. Used by PicEdit (Mac)
// and PicEdit Mask (iPhone). The models are in the app (scripts/fetch-models.sh); without them,
// or on an Intel Mac, `shared` is nil and Vision's outline is used.

final class SamSegmenter: @unchecked Sendable {
    private let enc: MLModel, pro: MLModel, dec: MLModel
    private let lock = NSLock()

    /// The models from the app (or a folder in PICEDIT_SAM_DIR, for tests); nil if not there.
    /// The Mac app carries a larger model than the iPhone one: the largest one there is used.
    static let shared: SamSegmenter? = {
        #if arch(arm64)
        let dir = ProcessInfo.processInfo.environment["PICEDIT_SAM_DIR"].map { URL(fileURLWithPath: $0) }
        func url(_ name: String) -> URL? {
            let u = dir.map { $0.appendingPathComponent(name + ".mlmodelc") } ?? Bundle.main.url(forResource: name, withExtension: "mlmodelc")
            return u.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        }
        var found: [URL]?
        for size in ["Large", "BasePlus", "Small", "Tiny"] {
            let urls = ["ImageEncoder", "PromptEncoder", "MaskDecoder"].compactMap { url("SAM2_1\(size)\($0)FLOAT16") }
            if urls.count == 3 { found = urls; break }
        }
        guard let urls = found else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        guard let e = try? MLModel(contentsOf: urls[0], configuration: cfg),
              let p = try? MLModel(contentsOf: urls[1], configuration: cfg),
              let d = try? MLModel(contentsOf: urls[2], configuration: cfg) else { return nil }
        return SamSegmenter(e, p, d)
        #else
        return nil
        #endif
    }()

    private init(_ e: MLModel, _ p: MLModel, _ d: MLModel) { enc = e; pro = p; dec = d }

    /// Runs the models once on a blank picture, so the first real one is not slow.
    func warmUp() {
        guard let ctx = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let img = ctx.makeImage() else { return }
        _ = masks(img, crop: CGRect(x: 0, y: 0, width: 64, height: 64), points: [(CGPoint(x: 32, y: 32), 1)])
    }

    /// The outlines SAM gives for the points, inside `crop` of `img` (pixels, y-down; best kept
    /// square, as the models look at a 1024×1024 picture). Points are in the crop's pixels;
    /// label 1 = this, 0 = not this, 2 and 3 = the top-left and bottom-right of a box.
    /// Each outline is crop-sized, 0 or 255, row 0 = top; with SAM's score; best first.
    func masks(_ img: CGImage, crop: CGRect, points: [(CGPoint, Int)]) -> [(px: [UInt8], score: Float)] {
        #if arch(arm64)
        lock.lock(); defer { lock.unlock() }
        guard let part = img.cropping(to: crop), !points.isEmpty, points.count <= 14,
              let c = enc.modelDescription.inputDescriptionsByName["image"]?.imageConstraint,
              let fv = try? MLFeatureValue(cgImage: part, constraint: c,
                                           options: [.cropAndScale: VNImageCropAndScaleOption.scaleFill.rawValue]),
              let e = try? enc.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": fv])),
              let pts = try? MLMultiArray(shape: [1, NSNumber(value: points.count), 2], dataType: .float16),
              let lab = try? MLMultiArray(shape: [1, NSNumber(value: points.count)], dataType: .float16) else { return [] }
        let W = part.width, H = part.height
        for (i, (p, l)) in points.enumerated() {
            pts[[0, i, 0] as [NSNumber]] = NSNumber(value: Float(p.x / CGFloat(W) * 1024))
            pts[[0, i, 1] as [NSNumber]] = NSNumber(value: Float(p.y / CGFloat(H) * 1024))
            lab[[0, i] as [NSNumber]] = NSNumber(value: Float(l))
        }
        guard let pr = try? pro.prediction(from: MLDictionaryFeatureProvider(dictionary: ["points": pts, "labels": lab])),
              let ie = e.featureValue(for: "image_embedding"), let s0 = e.featureValue(for: "feats_s0"), let s1 = e.featureValue(for: "feats_s1"),
              let se = pr.featureValue(for: "sparse_embeddings"), let de = pr.featureValue(for: "dense_embeddings"),
              let d = try? dec.prediction(from: MLDictionaryFeatureProvider(dictionary: [
                  "image_embedding": ie, "sparse_embedding": se, "dense_embedding": de, "feats_s0": s0, "feats_s1": s1])),
              let m = d.featureValue(for: "low_res_masks")?.multiArrayValue, m.dataType == .float16,
              let sc = d.featureValue(for: "scores")?.multiArrayValue else { return [] }

        // 256×256 logits per outline, stretched back over the crop (positive = inside)
        let n = 256, st = m.strides.map { $0.intValue }
        var out: [(px: [UInt8], score: Float)] = []
        for k in 0..<min(3, m.shape[1].intValue) {
            var low = [Float](repeating: 0, count: n * n)
            let b = m.dataPointer.assumingMemoryBound(to: UInt16.self)   // Float16 bits
            for y in 0..<n { for x in 0..<n { low[y * n + x] = Float(Float16(bitPattern: b[k * st[1] + y * st[2] + x * st[3]])) } }
            var px = [UInt8](repeating: 0, count: W * H)
            let sx = Float(n) / Float(W), sy = Float(n) / Float(H)
            for y in 0..<H {
                let fy = max(0, min(Float(n - 1), (Float(y) + 0.5) * sy - 0.5))
                let y0 = Int(fy), y1 = min(n - 1, y0 + 1), ty = fy - Float(y0)
                for x in 0..<W {
                    let fx = max(0, min(Float(n - 1), (Float(x) + 0.5) * sx - 0.5))
                    let x0 = Int(fx), x1 = min(n - 1, x0 + 1), tx = fx - Float(x0)
                    let v = (low[y0 * n + x0] * (1 - tx) + low[y0 * n + x1] * tx) * (1 - ty)
                          + (low[y1 * n + x0] * (1 - tx) + low[y1 * n + x1] * tx) * ty
                    if v > 0 { px[y * W + x] = 255 }
                }
            }
            out.append((px, sc[[0, k] as [NSNumber]].floatValue))
        }
        return out.sorted { $0.score > $1.score }
        #else
        return []
        #endif
    }
}
