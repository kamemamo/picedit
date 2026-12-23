import AppKit
import CoreGraphics

/// Shape the selection tool draws.
enum SelectShape: String, CaseIterable, Identifiable {
    case rect, ellipse
    var id: String { rawValue }
    var label: String { self == .rect ? "長方形" : "楕円" }
}

/// A selected area of the canvas, in document pixels (y-down).
struct Selection: Equatable {
    var rect: CGRect
    var ellipse: Bool

    var path: CGPath { ellipse ? CGPath(ellipseIn: rect, transform: nil) : CGPath(rect: rect, transform: nil) }
}

/// Where the last copy came from, so pasting it back lands in the same place.
@MainActor
enum ClipOrigin {
    static var changeCount = -1
    static var origin = CGPoint.zero
    /// The clipboard used (tests swap in a private one).
    static var pasteboard = NSPasteboard.general
}

extension EditorModel {
    private var docRect: CGRect { CGRect(x: 0, y: 0, width: docW, height: docH) }

    func selectAllCanvas() {
        guard hasDoc else { return }
        selection = Selection(rect: docRect, ellipse: false)
    }

    func deselect() { selection = nil }

    /// The pixels as shown: the selected layer alone (at full opacity, normal blend) or all visible layers.
    private func shownPixels(merged: Bool) -> CGImage? {
        if merged { return R.composite(layers: layers, bg: bg, w: docW, h: docH, scale: 1) }
        guard var l = active else { return nil }
        l.visible = true; l.opacity = 1; l.blend = .normal
        let ctx = R.flippedContext(docW, docH)
        R.drawLayer(l, in: ctx)
        return ctx.makeImage()
    }

    /// ⌘C: the selected area of the selected layer (or of all visible layers when `merged`).
    /// Without a selection, the whole layer / picture. Transparency is kept.
    @discardableResult func copySelection(merged: Bool = false, quiet: Bool = false) -> Bool {
        guard hasDoc else { return false }
        if commitTask != nil { commit() }
        if !merged && active == nil { showToast("コピーするレイヤーを選択してください"); return false }
        guard let full = shownPixels(merged: merged) else { return false }
        let region: CGRect
        let img: CGImage
        if let s = selection {
            region = s.rect.integral.intersection(docRect)
            guard !region.isNull, region.width >= 1, region.height >= 1 else { showToast("選択範囲がキャンバスの外です"); return false }
            let ctx = R.flippedContext(Int(region.width), Int(region.height))
            ctx.translateBy(x: -region.minX, y: -region.minY)
            ctx.addPath(s.path); ctx.clip()
            Renderer.drawUpright(ctx, full, docRect)
            img = ctx.makeImage()!
        } else {
            guard let b = R.opaqueBounds(full), let cut = full.cropping(to: b) else { showToast("コピーできるものがありません"); return false }
            region = b; img = R.normalize(cut)
        }
        guard let png = pngData(img) else { return false }
        let pb = ClipOrigin.pasteboard
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height)).tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pb.writeObjects([item])
        ClipOrigin.changeCount = pb.changeCount
        ClipOrigin.origin = region.origin
        if !quiet { showToast("\(merged ? "結合して" : "")コピーしました（\(img.width)×\(img.height)）") }
        return true
    }

    /// ⌘X: copy, then clear the selected area of the layer (or remove the layer when nothing is selected).
    func cutSelection() {
        guard copySelection(quiet: true) else { return }
        if selection != nil { eraseSelection(toast: false) } else { deleteLayer() }
        showToast("切り取りました")
    }

    /// Delete: clears the selected area of the selected layer.
    func eraseSelection(toast: Bool = true) {
        guard let s = selection else { return }
        guard let i = activeIndex else { showToast("対象のレイヤーを選択してください"); return }
        if commitTask != nil { commit() }
        erase(&layers[i], path: s.path)
        commit()
        if toast { showToast("選択範囲を消去しました") }
    }

    /// The picture data on the pasteboard (not files), at its full pixel size.
    private func imageData(on pb: NSPasteboard) -> CGImage? {
        for t in [NSPasteboard.PasteboardType.png, .tiff] {
            if let d = pb.data(forType: t), let img = decodeImage(d) { return img }
        }
        guard let ns = NSImage(pasteboard: pb), let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return R.normalize(cg)
    }

    /// The picture on the clipboard: copied image data, or the first image file copied in the Finder.
    func clipboardImage() -> ClipboardImage? {
        let pb = ClipOrigin.pasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            // files: never fall through to the data, which would be the file's icon
            for u in urls {
                if let data = try? Data(contentsOf: u, options: .mappedIfSafe), let img = decodeImage(data) {
                    return ClipboardImage(img: img, name: u.deletingPathExtension().lastPathComponent, original: Data(data))
                }
            }
            return nil
        }
        return imageData(on: pb).map { ClipboardImage(img: $0, name: nil, original: nil) }
    }

    /// ⌘V: pastes an image as a new layer — at the place it was copied from when it came from PicEdit.
    func pasteFromClipboard() {
        let pb = ClipOrigin.pasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            load(urls: urls); return
        }
        guard let img = imageData(on: pb) else { showToast("クリップボードに画像がありません"); return }
        let ours = pb.changeCount == ClipOrigin.changeCount && hasDoc
        addImage(img, name: "貼り付け画像")
        if ours, let i = activeIndex {
            layers[i].scale = 1
            layers[i].cx = ClipOrigin.origin.x + CGFloat(img.width) / 2
            layers[i].cy = ClipOrigin.origin.y + CGFloat(img.height) / 2
            commit()
        }
        if tool == .select { tool = .move }   // ready to move what was pasted
        showToast("新しいレイヤーに貼り付けました")
    }
}

/// A picture taken from the clipboard, for a new document.
struct ClipboardImage {
    let img: CGImage
    /// The file's name and data, when a file was copied.
    let name: String?
    let original: Data?
}
