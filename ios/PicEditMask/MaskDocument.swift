import SwiftUI
import Photos
import ImageIO
import UniformTypeIdentifiers

/// The photo being masked: tap a person and they are painted over in their own outline.
@MainActor
final class MaskDocument: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var busy = false
    @Published var message: String?
    @Published private(set) var canUndo = false

    /// 「同じ色」: how far a colour may be from the one tapped (0…100), and whether only the parts
    /// joined to the tap are taken. Changing either paints the last tap again.
    @Published var colorTolerance = 25.0 { didSet { if colorTolerance != oldValue { refillColor() } } }
    @Published var colorContiguous = true { didSet { if colorContiguous != oldValue { refillColor() } } }
    /// The last 「同じ色」 tap: where, the photo before it, and the photo it gave (only while that is
    /// still the photo shown is it painted again).
    private var colorFill: (at: CGPoint, before: CGImage, after: CGImage)?
    private var refillPending = false

    private var history: [CGImage] = [] { didSet { canUndo = !history.isEmpty } }
    /// The photo as opened, for the brush that puts it back.
    private var original: CGImage?
    /// The photo at most ~4000 px, for Vision (rebuilt after each change).
    private var search: (img: CGImage, k: CGFloat)?
    private let cs = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: loading

    /// Opens a photo (any format the Photos picker gives), turned upright.
    func load(_ data: Data) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { say("この写真は開けませんでした"); return }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1),
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary), let n = normalized(img) else {
            say("この写真は開けませんでした"); return
        }
        image = n
        original = n
        history = []
        search = nil
        colorFill = nil
        Task.detached(priority: .utility) { PersonFinder.warmUp() }
    }

    private func normalized(_ img: CGImage) -> CGImage? {
        guard let ctx = context(img.width, img.height) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return ctx.makeImage()
    }

    private func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    // MARK: masking

    /// Hides the person at `p` (pixels of the photo, y-down), or the nearest one within `reach` pixels.
    func tap(at p: CGPoint, reach: CGFloat) {
        guard let image else { return }
        guard !busy else { return }
        #if targetEnvironment(simulator)
        // Vision's person models give broken masks in the Simulator (NaN or noise)
        say("シミュレータでは人を見つけられません。iPhone 実機で試してください")
        return
        #endif
        let s: (img: CGImage, k: CGFloat)
        if let c = search { s = c } else {
            let k = min(1, 4000 / CGFloat(max(image.width, image.height)))
            let w = max(1, Int(CGFloat(image.width) * k)), h = max(1, Int(CGFloat(image.height) * k))
            guard let ctx = context(w, h) else { return }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let small = ctx.makeImage() else { return }
            s = (small, k); search = s
        }
        busy = true
        let box = Box(s.img), k = s.k
        let at = CGPoint(x: p.x * k, y: p.y * k), r = reach * k
        Task.detached(priority: .userInitiated) {
            let found = PersonFinder.person(at: at, in: box.img, head: false, reach: r).map { Box2($0.0) }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                guard let m = found?.mask else { self.say("ここに人は見つかりませんでした"); return }
                self.paint(m, k: k)
            }
        }
    }

    /// Paints black where the colour is like the one at `p` (pixels of the photo, y-down).
    func fillColor(at p: CGPoint) {
        guard let image, !busy else { return }
        run(at: p, on: image, replacing: false)
    }

    /// The settings changed: the last 「同じ色」 tap is painted again with them, in place.
    private func refillColor() {
        guard let f = colorFill, f.after === image else { return }
        if busy { refillPending = true; return }
        run(at: f.at, on: f.before, replacing: true)
    }

    private func run(at p: CGPoint, on base: CGImage, replacing: Bool) {
        // a smaller copy is enough to find the colour, and much quicker
        let k = min(1, 3000 / CGFloat(max(base.width, base.height)))
        let w = max(1, Int(CGFloat(base.width) * k)), h = max(1, Int(CGFloat(base.height) * k))
        busy = true
        let box = Box(base), at = CGPoint(x: p.x * k, y: p.y * k), tol = colorTolerance, joined = colorContiguous
        Task.detached(priority: .userInitiated) {
            var shape: Box?
            if let small = Self.scaled(box.img, w, h),
               let px = ColorRegion.mask(small, at: at, tolerance: tol, contiguous: joined), px.contains(255),
               let g = PersonFinder.gray(px, w, h) { shape = Box(g) }
            let found = shape
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.busy = false
                defer { if self.refillPending { self.refillPending = false; self.refillColor() } }
                guard let found, let out = self.painted(base, found.img) else {
                    if !replacing { self.say("同じ色の所が見つかりませんでした") }
                    return
                }
                if !replacing { self.keep(base) }
                self.image = out
                self.colorFill = (p, base, out)
            }
        }
    }

    nonisolated private static func scaled(_ img: CGImage, _ w: Int, _ h: Int) -> CGImage? {
        if img.width == w && img.height == h { return img }
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// `base` painted black where `shape` (grey, any size, stretched over the photo) is white.
    private func painted(_ base: CGImage, _ shape: CGImage) -> CGImage? {
        guard let ctx = context(base.width, base.height) else { return nil }
        let r = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        ctx.draw(base, in: r)
        ctx.clip(to: r, mask: shape)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(r)
        return ctx.makeImage()
    }

    /// Paints the outline `m` (pixels of the Vision picture, which is the photo × k) black on the photo.
    private func paint(_ m: PersonMask, k: CGFloat) {
        guard let image, let ctx = context(image.width, image.height) else { return }
        let H = CGFloat(image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        // the outline's rect on the photo, y-up
        let r = CGRect(x: m.rect.minX / k, y: H - m.rect.maxY / k, width: m.rect.width / k, height: m.rect.height / k)
        ctx.clip(to: r, mask: m.img)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(r)
        guard let out = ctx.makeImage() else { return }
        keep(image)
        self.image = out
        // the search picture is kept: Vision still sees a hidden person, which does no harm
    }

    /// Paints black along the stroke (photo pixels, y-down), or with `erase` puts the photo back there.
    func brush(_ pts: [CGPoint], width: CGFloat, erase: Bool) {
        guard let image, let first = pts.first, let ctx = context(image.width, image.height) else { return }
        let H = CGFloat(image.height)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let path = CGMutablePath()
        path.move(to: CGPoint(x: first.x, y: H - first.y))     // y-up here
        for p in pts.dropFirst() { path.addLine(to: CGPoint(x: p.x, y: H - p.y)) }
        if pts.count == 1 { path.addLine(to: CGPoint(x: first.x + 0.01, y: H - first.y)) }
        let shape = path.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
        ctx.addPath(shape)
        if erase, let original {
            ctx.clip()
            ctx.draw(original, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        } else {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fillPath()
        }
        guard let out = ctx.makeImage() else { return }
        keep(image)
        self.image = out
    }

    /// Keeps `img` for "ひとつ戻す".
    private func keep(_ img: CGImage) {
        history.append(img)
        // each step keeps the whole photo: about 1 GB at most (a 48 MP photo is ~190 MB)
        let n = max(3, min(30, 1_000_000_000 / max(1, img.width * img.height * 4)))
        if history.count > n { history.removeFirst(history.count - n) }
    }

    func undo() {
        guard let last = history.popLast() else { return }
        image = last
    }

    // MARK: saving

    /// The photo as JPEG, with no metadata (no location, date or camera).
    nonisolated static func jpeg(_ img: CGImage) -> Data? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? d as Data : nil
    }

    var shareItem: MaskedPhoto? { image.map { MaskedPhoto(box: Box($0)) } }

    func saveToPhotos() {
        guard let image, let data = Self.jpeg(image) else { return }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                say("写真への保存が許可されていません（設定 › プライバシー › 写真）"); return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                say("写真に保存しました")
            } catch {
                say("保存できませんでした")
            }
        }
    }

    func say(_ s: String) {
        message = s
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if self?.message == s { self?.message = nil }
        }
    }
}

/// A CGImage handed between tasks (it is immutable).
struct Box: @unchecked Sendable {
    let img: CGImage
    init(_ img: CGImage) { self.img = img }
}

private struct Box2: @unchecked Sendable {
    let mask: PersonMask
    init(_ m: PersonMask) { mask = m }
}

/// The masked photo for the share sheet, made into a JPEG only when it is shared.
struct MaskedPhoto: Transferable {
    let box: Box
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { item in
            guard let d = MaskDocument.jpeg(item.box.img) else { throw CocoaError(.fileWriteUnknown) }
            return d
        }
        .suggestedFileName("masked.jpg")
    }
}
