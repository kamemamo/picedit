import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class EditorModel: ObservableObject {
    let R = Renderer.shared

    // document
    @Published var hasDoc = false
    @Published var docW = 0 { didSet { contentVersion += 1; if docW != oldValue { maskCandidates = [] } } }
    @Published var docH = 0 { didSet { contentVersion += 1; if docH != oldValue { maskCandidates = [] } } }
    @Published var bg: RGBA? = nil { didSet { contentVersion += 1 } }
    @Published var layers: [Layer] = [] { didSet { contentVersion += 1 } }
    @Published var activeId: Int? { didSet { if tool == .perspective, activeId != oldValue { resetPersp() } } }

    // editor
    @Published var tool: Tool = .move {
        didSet {
            if tool != .crop, crop != nil { crop = nil }
            if tool == .perspective, oldValue != .perspective { resetPersp() }
            if tool != .perspective { perspCorners = nil }
            if tool != .mask { maskCandidates = []; candidateUndo = []; maskDraft = nil }
            // the models take a few seconds to load: start when the mask tool is chosen, not at the first click
            if tool == .mask, oldValue != .mask { Task.detached(priority: .utility) { PersonFinder.warmUp() } }
        }
    }
    /// Perspective tool mode: "points" (four points → rectangle), "guides" (lines) or "corners" (distort).
    @Published var perspMode = "points"
    /// Guide lines drawn on the picture (document coordinates).
    @Published var guides: [GuideLine] = []
    /// true: guide pairs only become parallel (their direction is kept); false: they become vertical / horizontal.
    @Published var guidesParallelOnly = true
    /// Four-point mode: the points placed on the corners of what should become a rectangle (document coordinates).
    @Published var perspPoints: [CGPoint] = []
    /// The line being drawn.
    @Published var guideDraft: GuideLine?
    /// Perspective tool: the four corners (document coordinates: top-left, top-right, bottom-right, bottom-left).
    @Published var perspCorners: [CGPoint]?
    @Published var perspFitCanvas = true
    @Published var showLensGrid = true
    /// Cropping the canvas keeps the parts of pictures that end up outside it (normally they are cut off).
    @Published var cropKeepsOutside = false
    /// Transform panel: changing the width or height keeps the other in proportion.
    @Published var lockAspect = true

    @Published var crop: CGRect?
    /// Area chosen with the selection tool (document pixels).
    @Published var selection: Selection?
    @Published var selectShape: SelectShape = .rect {
        didSet { if selection != nil { selection?.ellipse = selectShape == .ellipse } }
    }
    /// Privacy mask: how the selection / found faces are hidden, how coarse, and the fill colour.
    @Published var maskStyle: MaskStyle = .mosaic
    @Published var textMaskStyle: MaskStyle = .fill
    @Published var maskCoarse: MaskCoarse = .normal
    @Published var maskColor = RGBA.black
    /// Faces and text found by "顔を探す" / "文字を探す" (document coordinates).
    @Published var maskCandidates: [MaskCandidate] = []
    /// The rectangle being drawn with the mask tool's "四角で囲む" (document coordinates).
    @Published var maskDraft: CGRect?
    @Published var pickShape: PickShape = .body
    @Published var pickMode: PickMode = .pick
    /// Brush diameter on screen (points).
    @Published var brushSize = 40.0
    /// 「同じ色」: how far a colour may be from the one clicked (0…100), and whether only the parts
    /// joined to the click are taken. Changing either picks the last colour again.
    @Published var colorTolerance = 25.0 { didSet { if colorTolerance != oldValue { repickColor() } } }
    @Published var colorContiguous = true { didSet { if colorContiguous != oldValue { repickColor() } } }
    /// The last 「同じ色」 pick (which candidate, and where it was clicked), and whether the
    /// settings changed while it was being worked out.
    var colorPick: (id: UUID, at: CGPoint)?
    var colorRepickPending = false
    /// Earlier states of the candidates, for "ひとつ戻す".
    var candidateUndo: [[MaskCandidate]] = []
    var brushContexts: [UUID: CGContext] = [:]
    /// The picture as shown, for finding people and text (rebuilt when the content changes).
    var searchCache: (version: Int, k: CGFloat, img: CGImage)?
    @Published var maskDetecting = false
    @Published var cropAspect = "0"
    @Published var zoom: CGFloat = 1
    @Published var offset: CGPoint = .zero
    @Published var showNew = false
    @Published var showResize = false
    @Published var showExport = false
    @Published var toast: String?
    @Published var wantsTextFocus = false
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    // document file
    @Published private(set) var fileURL: URL?
    @Published private(set) var isEdited = false
    /// Looks saved by RawLab (~/Pictures/RawLab Library/Looks)
    @Published private(set) var looks: [LookInfo] = LookLibrary.list()
    func refreshLooks() { looks = LookLibrary.list() }

    /// Name shown for an image opened as a document until it is saved.
    @Published private(set) var untitledName: String?
    /// The window showing this document.
    weak var window: NSWindow?
    private var savedSnapshotId: UUID?
    /// Set once the user has agreed to close (so quitting does not ask twice).
    var closeConfirmed = false

    /// Bumped whenever anything that affects the rendered pixels changes.
    var contentVersion = 0
    var viewSize = CGSize(width: 900, height: 700)
    var lastBg = RGBA.white

    private var history: [Snapshot] = []
    private var hIndex = -1
    private var uid = 1
    var commitTask: Task<Void, Never>?

    var activeIndex: Int? { layers.firstIndex { $0.id == activeId } }
    var active: Layer? { activeIndex.map { layers[$0] } }

    private func newId() -> Int { defer { uid += 1 }; return uid }

    // MARK: history

    private func snapshot() -> Snapshot { Snapshot(w: docW, h: docH, bg: bg, layers: layers, activeId: activeId) }

    func commit() {
        commitTask?.cancel(); commitTask = nil
        guard hasDoc else { return }
        history = Array(history.prefix(hIndex + 1))
        history.append(snapshot())
        if history.count > 80 { history.removeFirst() }
        hIndex = history.count - 1
        updateUndo()
    }

    /// Commit after edits settle (sliders, typing).
    func scheduleCommit() {
        commitTask?.cancel()
        canUndo = true
        isEdited = true
        commitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            if Task.isCancelled { return }
            self?.commit()
        }
    }

    private func updateUndo() {
        canUndo = hIndex > 0; canRedo = hIndex < history.count - 1
        let current = history.indices.contains(hIndex) ? history[hIndex].id : nil
        isEdited = hasDoc && (commitTask != nil || current != savedSnapshotId)
    }

    private func markSaved() {
        savedSnapshotId = history.indices.contains(hIndex) ? history[hIndex].id : nil
        updateUndo()
    }

    private func restore(_ s: Snapshot) {
        let sizeChanged = s.w != docW || s.h != docH
        docW = s.w; docH = s.h; bg = s.bg; layers = s.layers; activeId = s.activeId; crop = nil
        if sizeChanged { selection = nil; fit() }
        updateUndo()
    }

    func undo() {
        if commitTask != nil { commit() }
        guard hIndex > 0 else { return }
        hIndex -= 1; restore(history[hIndex]); showToast("元に戻しました")
    }

    func redo() {
        guard hIndex < history.count - 1 else { return }
        hIndex += 1; restore(history[hIndex]); showToast("やり直しました")
    }

    func showToast(_ s: String) {
        toast = s
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if self?.toast == s { self?.toast = nil }
        }
    }

    // MARK: layer bindings for the panel

    func lb<T>(_ kp: WritableKeyPath<Layer, T>) -> Binding<T> {
        Binding(
            get: { [unowned self] in self.active?[keyPath: kp] ?? Layer.placeholder[keyPath: kp] },
            set: { [unowned self] v in
                guard let i = self.activeIndex else { return }
                self.layers[i][keyPath: kp] = v
                self.scheduleCommit()
            })
    }

    var nameBinding: Binding<String> {
        Binding(get: { [unowned self] in self.active?.name ?? "" },
                set: { [unowned self] v in self.mutateActive { $0.name = v; $0.autoName = false } })
    }

    var textBinding: Binding<String> {
        Binding(get: { [unowned self] in self.active?.text ?? "" },
                set: { [unowned self] v in
                    self.mutateActive { l in
                        l.text = v
                        if l.autoName { l.name = String((v.components(separatedBy: "\n").first ?? "").prefix(20)).isEmpty ? "テキスト" : String((v.components(separatedBy: "\n").first ?? "").prefix(20)) }
                    }
                })
    }

    /// X (0) or Y (1) of the layer's top-left corner.
    func posBinding(_ axis: Int) -> Binding<Double> {
        Binding(
            get: { [unowned self] in
                guard let l = self.active else { return 0 }
                let s = self.R.size(l)
                return (axis == 0 ? l.cx - s.width * l.scale / 2 : l.cy - s.height * l.scaleY / 2).rounded()
            },
            set: { [unowned self] v in
                guard let l = self.active else { return }
                let s = self.R.size(l)
                self.mutateActive { if axis == 0 { $0.cx = v + s.width * l.scale / 2 } else { $0.cy = v + s.height * l.scaleY / 2 } }
            })
    }

    func mutateActive(now: Bool = false, _ f: (inout Layer) -> Void) {
        guard let i = activeIndex else { return }
        f(&layers[i])
        if now { commit() } else { scheduleCommit() }
    }

    func mutate(_ id: Int, _ f: (inout Layer) -> Void) {
        guard let i = layers.firstIndex(where: { $0.id == id }) else { return }
        f(&layers[i])
    }

    // MARK: document

    func newDoc(w: Int, h: Int, bg: RGBA?) {
        docW = max(1, w); docH = max(1, h); self.bg = bg
        layers = []; activeId = nil; crop = nil; selection = nil; tool = .move
        history = []; hIndex = -1
        hasDoc = true
        fileURL = nil; untitledName = nil
        fit(); commit(); markSaved()
    }

    func addLayer(_ l: Layer) {
        let idx = activeIndex.map { $0 + 1 } ?? layers.count
        layers.insert(l, at: idx)
        activeId = l.id
    }

    func setActive(_ id: Int?) {
        if commitTask != nil { commit() }
        activeId = id
    }

    func deleteLayer() {
        guard let i = activeIndex else { return }
        layers.remove(at: i)
        activeId = layers.isEmpty ? nil : layers[min(i, layers.count - 1)].id
        commit()
    }

    func duplicateLayer() {
        guard var c = active else { return }
        c.id = newId(); c.name += " のコピー"; c.autoName = false; c.cx += 20; c.cy += 20
        addLayer(c); commit()
    }

    func moveLayer(_ dir: Int) {
        guard let i = activeIndex else { return }
        let j = i + dir
        guard j >= 0, j < layers.count else { return }
        layers.swapAt(i, j); commit()
    }

    /// Reorder using indices of the displayed (top-first) list.
    func moveDisplayed(from: IndexSet, to: Int) {
        var disp = Array(layers.reversed())
        disp.move(fromOffsets: from, toOffset: to)
        layers = disp.reversed(); commit()
    }

    func toggleVisible(_ id: Int) { mutate(id) { $0.visible.toggle() }; commit() }

    func addText(at p: CGPoint) {
        var l = Layer(id: newId(), kind: .text, name: "テキスト")
        let size = clampv((Double(min(docW, docH)) / 10).rounded(), 24, 400)
        l.size = size; l.strokeW = max(1, (size * 0.05).rounded())
        l.fontFamily = Fonts.favorites.first ?? "Helvetica Neue"
        l.cx = p.x; l.cy = p.y
        addLayer(l); tool = .move; commit()
        wantsTextFocus = true
    }

    func addImage(_ img: CGImage, name: String, original: Data? = nil) {
        if !hasDoc { newDoc(w: img.width, h: img.height, bg: nil) }
        var l = Layer(id: newId(), kind: .image, name: name)
        l.image = img
        l.originalData = original
        l.cx = Double(docW) / 2; l.cy = Double(docH) / 2
        l.scale = min(1, Double(docW) / Double(img.width), Double(docH) / Double(img.height))
        addLayer(l)
        if tool == .crop { tool = .move }
        commit()
    }

    /// Turns the layer into plain pixels: text is drawn, and lens correction is baked into image layers.
    func rasterize(_ l: inout Layer) {
        if l.kind == .image {
            if l.lens != 0 { l.image = R.source(l); l.lens = 0 }
            return
        }
        l.image = R.source(l)
        l.kind = .image
    }

    func rasterizeActive() { mutateActive(now: true) { rasterize(&$0) } }

    func rotateDoc(_ dir: Int) {
        let w0 = Double(docW), h0 = Double(docH)
        layers = layers.map { l in
            var l = l
            let x = l.cx, y = l.cy
            if dir > 0 { l.cx = h0 - y; l.cy = x } else { l.cx = y; l.cy = w0 - x }
            l.rot = normDeg(l.rot + 90 * Double(dir))
            return l
        }
        (docW, docH) = (docH, docW); crop = nil; selection = nil; fit(); commit()
    }

    func flipDoc(horizontal: Bool) {
        layers = layers.map { l in
            var l = l
            if horizontal { l.cx = Double(docW) - l.cx; l.flipX.toggle() } else { l.cy = Double(docH) - l.cy; l.flipY.toggle() }
            l.rot = normDeg(-l.rot)
            return l
        }
        commit()
    }

    func resizeDoc(w W: Int, h H: Int, scaleContent: Bool) {
        let sx = Double(W) / Double(docW), sy = Double(H) / Double(docH)
        let dx = Double(W - docW) / 2, dy = Double(H - docH) / 2
        layers = layers.map { l in
            var l = l
            if scaleContent { l.cx *= sx; l.cy *= sy; l.scale *= sx; l.stretch *= sy / sx } else { l.cx += dx; l.cy += dy }
            return l
        }
        docW = W; docH = H; crop = nil; selection = nil; fit(); commit()
    }

    // MARK: geometry

    func corners(_ l: Layer) -> [CGPoint] {
        let s = R.size(l), r = l.rot * .pi / 180, c = cos(r), sn = sin(r)
        let w = s.width / 2 * l.scale, h = s.height / 2 * l.scaleY
        return [(-w, -h), (w, -h), (w, h), (-w, h)]
            .map { CGPoint(x: l.cx + $0.0 * c - $0.1 * sn, y: l.cy + $0.0 * sn + $0.1 * c) }
    }

    func hit(_ l: Layer, _ p: CGPoint) -> Bool {
        let s = R.size(l), r = -l.rot * .pi / 180
        let dx = p.x - l.cx, dy = p.y - l.cy
        let lx = (dx * cos(r) - dy * sin(r)) / l.scale, ly = (dx * sin(r) + dy * cos(r)) / l.scaleY
        return abs(lx) <= s.width / 2 && abs(ly) <= s.height / 2
    }

    func topHit(_ p: CGPoint) -> Layer? { layers.last { $0.visible && hit($0, p) } }

    func clampDoc(_ p: CGPoint) -> CGPoint { CGPoint(x: clampv(p.x, 0, CGFloat(docW)), y: clampv(p.y, 0, CGFloat(docH))) }

    // MARK: view

    func toDoc(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - offset.x) / zoom, y: (p.y - offset.y) / zoom) }
    func toView(_ p: CGPoint) -> CGPoint { CGPoint(x: offset.x + p.x * zoom, y: offset.y + p.y * zoom) }

    func fit() {
        guard hasDoc else { return }
        let W = viewSize.width, H = viewSize.height
        zoom = max(0.01, min((W - 60) / CGFloat(docW), (H - 60) / CGFloat(docH), 1))
        offset = CGPoint(x: (W - CGFloat(docW) * zoom) / 2, y: (H - CGFloat(docH) * zoom) / 2)
    }

    func zoomBy(_ f: CGFloat, at sp: CGPoint? = nil) {
        guard hasDoc else { return }
        let s = sp ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2)
        let p = toDoc(s)
        zoom = clampv(zoom * f, 0.02, 32)
        offset = CGPoint(x: s.x - p.x * zoom, y: s.y - p.y * zoom)
    }

    /// Sets the zoom (the % button, ⌘1) and puts the canvas in the middle of the view.
    func setZoom(_ z: CGFloat) {
        guard hasDoc else { return }
        zoom = clampv(z, 0.02, 32)
        offset = CGPoint(x: ((viewSize.width - CGFloat(docW) * zoom) / 2).rounded(),
                         y: ((viewSize.height - CGFloat(docH) * zoom) / 2).rounded())
    }

    // MARK: crop

    var aspectValue: CGFloat {
        if cropAspect == "orig" {
            if let a = active, a.kind == .image, let img = a.image { return CGFloat(img.width) / CGFloat(img.height) }
            return CGFloat(docW) / CGFloat(docH)
        }
        return CGFloat(Double(cropAspect) ?? 0)
    }

    var cropInt: CGRect? {
        guard let c = crop else { return nil }
        let x = c.minX.rounded(), y = c.minY.rounded()
        return CGRect(x: x, y: y, width: max(1, c.maxX.rounded() - x), height: max(1, c.maxY.rounded() - y))
    }

    func setAspect(_ v: String) {
        cropAspect = v
        let ar = aspectValue
        guard ar > 0 else { return }
        let base = crop ?? CGRect(x: 0, y: 0, width: docW, height: docH)
        var w = base.width, h = w / ar
        if h > base.height { h = base.height; w = h * ar }
        let cx = base.midX, cy = base.midY
        crop = CGRect(x: clampv(cx - w / 2, 0, CGFloat(docW) - w), y: clampv(cy - h / 2, 0, CGFloat(docH) - h), width: w, height: h)
    }

    func selectAll() {
        crop = CGRect(x: 0, y: 0, width: docW, height: docH)
        if aspectValue > 0 { setAspect(cropAspect) }
    }

    func rectFrom(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        let ar = aspectValue
        var w = b.x - a.x, h = b.y - a.y
        if ar > 0 {
            let sw: CGFloat = w < 0 ? -1 : 1, sh: CGFloat = h < 0 ? -1 : 1
            if abs(w) / ar > abs(h) { h = sh * abs(w) / ar } else { w = sw * abs(h) * ar }
            let maxW = w > 0 ? CGFloat(docW) - a.x : a.x, maxH = h > 0 ? CGFloat(docH) - a.y : a.y
            var f: CGFloat = 1
            if abs(w) > 0 { f = min(f, maxW / abs(w)) }
            if abs(h) > 0 { f = min(f, maxH / abs(h)) }
            w *= f; h *= f
        }
        return CGRect(x: min(a.x, a.x + w), y: min(a.y, a.y + h), width: abs(w), height: abs(h))
    }

    func setCropField(_ k: Int, _ v: Double) {
        guard var r = cropInt else { return }
        let ar = aspectValue
        switch k {
        case 0: r.origin.x = v
        case 1: r.origin.y = v
        case 2: r.size.width = v; if ar > 0 { r.size.height = v / ar }
        default: r.size.height = v; if ar > 0 { r.size.width = v * ar }
        }
        r.size.width = clampv(r.width, 1, CGFloat(docW)); r.size.height = clampv(r.height, 1, CGFloat(docH))
        r.origin.x = clampv(r.minX, 0, CGFloat(docW) - r.width); r.origin.y = clampv(r.minY, 0, CGFloat(docH) - r.height)
        crop = r
    }

    func cropCanvas() {
        guard let r = cropInt else { return }
        if commitTask != nil { commit() }
        if !cropKeepsOutside { discardOutside(r) }
        layers = layers.map { var l = $0; l.cx -= r.minX; l.cy -= r.minY; return l }
        docW = Int(r.width); docH = Int(r.height); crop = nil; selection = nil
        offset.x += r.minX * zoom; offset.y += r.minY * zoom   // what remains stays where it was on screen
        commit(); showToast("キャンバスをトリミングしました")
    }

    private func renderRegion(_ l: Layer, _ r: CGRect) -> CGImage {
        let ctx = R.flippedContext(Int(r.width), Int(r.height))
        ctx.translateBy(x: -r.minX, y: -r.minY)
        R.drawLayer(l, in: ctx, raw: true)
        return ctx.makeImage()!
    }

    /// Clears the pixels of `l` that fall inside the document rect `r`.
    private func erase(_ l: inout Layer, _ r: CGRect) { erase(&l, path: CGPath(rect: r, transform: nil)) }

    /// Clears the pixels of `l` that fall inside `path` (document coordinates).
    func erase(_ l: inout Layer, path: CGPath) {
        rasterize(&l)
        guard let src = l.image else { return }
        let w = CGFloat(src.width), h = CGFloat(src.height)
        let ctx = R.flippedContext(src.width, src.height)
        Renderer.drawUpright(ctx, src, CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setBlendMode(.clear)
        ctx.translateBy(x: w / 2, y: h / 2)
        ctx.scaleBy(x: 1 / (l.scale * (l.flipX ? -1 : 1)), y: 1 / (l.scaleY * (l.flipY ? -1 : 1)))
        ctx.rotate(by: -l.rot * .pi / 180)
        ctx.translateBy(x: -l.cx, y: -l.cy)
        ctx.addPath(path); ctx.fillPath()
        l.image = ctx.makeImage()
    }

    /// Crops the canvas to the area the layers actually cover (the background colour is ignored).
    func trimTransparentCanvas() {
        guard hasDoc else { return }
        if commitTask != nil { commit() }
        guard let img = R.composite(layers: layers, bg: nil, w: docW, h: docH, scale: 1),
              let r = R.opaqueBounds(img) else { showToast("見えている部分がありません"); return }
        guard r.width < CGFloat(docW) || r.height < CGFloat(docH) else { showToast("トリミングする透明部分はありません"); return }
        if !cropKeepsOutside { discardOutside(r) }
        layers = layers.map { var l = $0; l.cx -= r.minX; l.cy -= r.minY; return l }
        docW = Int(r.width); docH = Int(r.height); crop = nil; selection = nil
        offset.x += r.minX * zoom; offset.y += r.minY * zoom   // what remains stays where it was on screen
        commit(); showToast("透明部分をトリミングしました（\(docW)×\(docH)）")
    }

    /// Cuts away the pixels of picture layers that fall outside the document rect `r` (the new canvas),
    /// at the pictures' own resolution. Pictures entirely outside are removed. Rotated pictures and text
    /// layers are left as they are.
    private func discardOutside(_ r: CGRect) {
        var keep: [Layer] = []
        for var l in layers {
            guard l.kind == .image, l.image != nil, normDeg(l.rot).truncatingRemainder(dividingBy: 360) == 0 else { keep.append(l); continue }
            rasterize(&l)   // bakes lens correction, so the pixels match what is shown
            guard let img = l.image else { keep.append(l); continue }
            let w = CGFloat(img.width), h = CGFloat(img.height)
            let a = toLayerPixels(l, CGPoint(x: r.minX, y: r.minY)), b = toLayerPixels(l, CGPoint(x: r.maxX, y: r.maxY))
            let px = CGRect(x: floor(min(a.x, b.x)), y: floor(min(a.y, b.y)),
                            width: ceil(max(a.x, b.x)) - floor(min(a.x, b.x)), height: ceil(max(a.y, b.y)) - floor(min(a.y, b.y)))
                .intersection(CGRect(x: 0, y: 0, width: w, height: h))
            if px.isNull || px.width < 1 || px.height < 1 { continue }          // nothing left on the canvas
            if px.width >= w && px.height >= h { keep.append(l); continue }       // already inside
            guard let cut = img.cropping(to: px) else { keep.append(l); continue }
            l.cx += (px.midX - w / 2) * l.scale * (l.flipX ? -1 : 1)
            l.cy += (px.midY - h / 2) * l.scaleY * (l.flipY ? -1 : 1)
            l.image = R.normalize(cut)
            keep.append(l)
        }
        layers = keep
        if let id = activeId, !layers.contains(where: { $0.id == id }) { activeId = layers.last?.id }
    }

    /// Cuts the active image layer's transparent edges, keeping it where it is on the canvas.
    func trimTransparentLayer() {
        guard let i = needLayer() else { return }
        if commitTask != nil { commit() }
        var l = layers[i]
        rasterize(&l)
        guard let src = l.image else { return }
        guard let r = R.opaqueBounds(src) else { showToast("このレイヤーは全部透明です"); return }
        guard r.width < CGFloat(src.width) || r.height < CGFloat(src.height) else { showToast("トリミングする透明部分はありません"); return }
        guard let cut = src.cropping(to: r) else { return }
        // move the centre so the remaining pixels stay in place
        let dx = (r.midX - CGFloat(src.width) / 2) * l.scale * (l.flipX ? -1 : 1)
        let dy = (r.midY - CGFloat(src.height) / 2) * l.scaleY * (l.flipY ? -1 : 1)
        let a = l.rot * .pi / 180
        l.cx += dx * cos(a) - dy * sin(a)
        l.cy += dx * sin(a) + dy * cos(a)
        l.image = R.normalize(cut)
        layers[i] = l
        commit(); showToast("レイヤーの透明部分をトリミングしました（\(Int(r.width))×\(Int(r.height))）")
    }

    var activeIsImage: Bool { active?.kind == .image }

    private func needLayer() -> Int? {
        if activeIndex == nil { showToast("対象のレイヤーを選択してください") }
        return activeIndex
    }

    func cutToNewLayer(remove: Bool) {
        guard let i = needLayer(), let r = cropInt else { return }
        let a = layers[i]
        var nl = Layer(id: newId(), kind: .image, name: a.name + (remove ? " (切り取り)" : " (コピー)"))
        nl.image = renderRegion(a, r)
        nl.cx = r.midX; nl.cy = r.midY; nl.opacity = a.opacity; nl.blend = a.blend; nl.filters = a.filters; nl.grade = a.grade
        if remove { erase(&layers[i], r) }
        crop = nil; tool = .move
        addLayer(nl); commit()
        showToast(remove ? "切り取って新しいレイヤーにしました" : "コピーして新しいレイヤーにしました")
    }

    func trimLayer() {
        guard let i = needLayer(), let r = cropInt else { return }
        let img = renderRegion(layers[i], r)
        layers[i].kind = .image; layers[i].image = img
        layers[i].cx = r.midX; layers[i].cy = r.midY
        layers[i].scale = 1; layers[i].stretch = 1; layers[i].rot = 0; layers[i].flipX = false; layers[i].flipY = false
        crop = nil; tool = .move; commit(); showToast("レイヤーをトリミングしました")
    }

    func eraseInCrop() {
        guard let i = needLayer(), let r = cropInt else { return }
        erase(&layers[i], r); commit(); showToast("範囲内を消去しました")
    }

    // MARK: files

    /// Decodes image bytes (any ImageIO format), applying EXIF orientation.
    func decodeImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, // apply EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: max(w, h, 1),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return R.normalize(img)
    }

    /// Opens a file in this (empty) window: a .picedit document, or an image as a new document of its size.
    func openFile(_ url: URL) {
        if url.pathExtension.lowercased() == "picedit" { openDocument(url); return }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), let img = decodeImage(data) else {
            alert("「\(url.lastPathComponent)」を開けませんでした", "対応していない画像形式か、ファイルが壊れています。")
            return
        }
        let name = url.deletingPathExtension().lastPathComponent
        newDoc(w: img.width, h: img.height, bg: nil)
        addImage(img, name: name, original: Data(data))
        untitledName = name
        history = []; hIndex = -1; commit()   // the opened image is the first step (no undo back to a blank canvas)
        markSaved()   // nothing to save until it is edited
        AppState.shared.addRecent(url)
    }

    /// ⌥⌘N: this (empty) window becomes a document of the picture's size, with the picture in it.
    func newDoc(from c: ClipboardImage) {
        newDoc(w: c.img.width, h: c.img.height, bg: nil)
        // the picture is the first step (no undo back to a blank canvas); unsaved, as it may be nowhere else
        history = []; hIndex = -1
        addImage(c.img, name: c.name ?? "貼り付け画像", original: c.original)
        showToast("クリップボードの画像で新規を作りました（\(c.img.width)×\(c.img.height)）")
    }

    /// Dropped files: images become layers of this document (or open here when the window is empty);
    /// .picedit files open in their own window.
    func load(urls: [URL]) {
        for u in urls {
            if u.pathExtension.lowercased() == "picedit" || !hasDoc { AppState.shared.open([u], preferred: self); continue }
            if let data = try? Data(contentsOf: u, options: .mappedIfSafe), let img = decodeImage(data) {
                addImage(img, name: u.deletingPathExtension().lastPathComponent, original: Data(data))
            } else {
                showToast("\(u.lastPathComponent) を開けませんでした")
            }
        }
    }

    /// Adds images to this document as layers.
    func addImagePanel() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.image]
        p.allowsMultipleSelection = true
        p.message = hasDoc ? "レイヤーとして追加する画像を選んでください" : "画像を選んでください"
        if p.runModal() == .OK { load(urls: p.urls) }
    }

    // MARK: .picedit documents

    var displayName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? untitledName ?? "名称未設定"
    }

    var titleText: String { hasDoc ? displayName : "PicEdit" }

    func openDocument(_ url: URL) {
        if fileURL == url { return }
        guard confirmDiscard() else { return }
        do {
            let file = try PicEditFile.decode(try Data(contentsOf: url))
            let restored = try file.restoredLayers(decodeImage: decodeImage)
            docW = max(1, file.width); docH = max(1, file.height); bg = file.background
            layers = restored
            activeId = restored.contains { $0.id == file.activeId } ? file.activeId : restored.last?.id
            crop = nil; selection = nil; tool = .move
            uid = (restored.map(\.id).max() ?? 0) + 1
            history = []; hIndex = -1
            hasDoc = true
            fileURL = url; untitledName = nil
            fit(); commit(); markSaved()
            AppState.shared.addRecent(url)
        } catch {
            alert("「\(url.lastPathComponent)」を開けませんでした", error.localizedDescription)
        }
    }

    /// Saves to the current file, or asks for one. Returns false if cancelled or failed.
    @discardableResult func save() -> Bool {
        guard hasDoc else { return false }
        guard let url = fileURL else { return saveAs() }
        return write(to: url)
    }

    @discardableResult func saveAs() -> Bool {
        guard hasDoc else { return false }
        let p = NSSavePanel()
        p.allowedContentTypes = [.picEdit]
        p.canCreateDirectories = true
        p.nameFieldStringValue = fileURL?.deletingPathExtension().lastPathComponent
            ?? untitledName ?? (layers.first { $0.kind == .image }?.name ?? "名称未設定")
        if let dir = fileURL?.deletingLastPathComponent() { p.directoryURL = dir }
        guard p.runModal() == .OK, let url = p.url else { return false }
        return write(to: url)
    }

    private func write(to url: URL) -> Bool {
        if commitTask != nil { commit() }
        do {
            let file = PicEditFile(width: docW, height: docH, background: bg, activeId: activeId, layers: layers, pngData: pngData)
            try file.encoded().write(to: url, options: .atomic)
            fileURL = url; untitledName = nil
            markSaved()
            AppState.shared.addRecent(url)
            showToast("保存しました")
            return true
        } catch {
            alert("保存できませんでした", error.localizedDescription)
            return false
        }
    }

    /// Asks to save unsaved changes. Returns true when it is fine to throw the current document away.
    func confirmDiscard() -> Bool {
        if commitTask != nil { commit() }
        guard hasDoc, isEdited, !layers.isEmpty else { return true }
        let a = NSAlert()
        a.messageText = "「\(displayName)」への変更を保存しますか？"
        a.informativeText = "保存しないと、変更内容は失われます。"
        a.addButton(withTitle: "保存")
        a.addButton(withTitle: "キャンセル")
        a.addButton(withTitle: "保存しない")
        switch a.runModal() {
        case .alertFirstButtonReturn: return save()
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    /// Close button / ⌘W: ask first, then close this window (the app quits after the last one).
    func closeWindow() {
        window?.performClose(nil)   // the window's close guard asks about unsaved changes
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.alertStyle = .warning
        a.runModal()
    }

    func renderExport(scale: CGFloat, opaque: Bool) -> CGImage? {
        R.composite(layers: layers, bg: bg, w: docW, h: docH, scale: scale, opaque: opaque)
    }

    func copyToClipboard(scale: CGFloat) {
        guard let img = renderExport(scale: scale, opaque: false) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))])
        showToast("クリップボードにコピーしました")
    }

    func export(type: UTType, quality: Double, scale: CGFloat, name: String) {
        let lossy = type == .jpeg || type == .heic
        let p = NSSavePanel()
        p.allowedContentTypes = [type]
        p.nameFieldStringValue = name
        p.canCreateDirectories = true
        // JPEG / HEIC: let the user pick the quality right in the save dialog
        let box = QualityBox(quality * 100)
        if lossy {
            let v = NSHostingView(rootView: QualityAccessory(box: box))
            v.frame.size = v.fittingSize
            p.accessoryView = v
        }
        guard p.runModal() == .OK, let url = p.url else { return }
        let opaque = type != .png && type != .tiff
        guard let img = renderExport(scale: scale, opaque: opaque),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            showToast("書き出しに失敗しました"); return
        }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: box.value / 100] as CFDictionary)
        if CGImageDestinationFinalize(dest) { showToast("書き出しました") } else { showToast("書き出しに失敗しました") }
    }

    var suggestedName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? untitledName.map { $0 + "_edit" } ?? ((layers.first { $0.kind == .image }?.name ?? "image") + "_edit")
    }
}

/// Quality chosen in the save dialog (10–100).
final class QualityBox: ObservableObject {
    @Published var value: Double
    init(_ v: Double) { value = v }
}

struct QualityAccessory: View {
    @ObservedObject var box: QualityBox
    var body: some View {
        HStack(spacing: 10) {
            Text("画質")
            Slider(value: $box.value, in: 10...100).frame(width: 220)
            Text("\(Int(box.value.rounded()))").monospacedDigit().frame(width: 30, alignment: .trailing)
            Text(box.value >= 90 ? "高画質" : box.value >= 70 ? "標準" : "軽量")
                .foregroundStyle(.secondary).frame(width: 48, alignment: .leading)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }
}
