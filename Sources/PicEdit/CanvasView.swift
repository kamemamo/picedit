import SwiftUI
import AppKit

struct CanvasView: NSViewRepresentable {
    @ObservedObject var model: EditorModel

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        v.model = model
        return v
    }

    func updateNSView(_ v: CanvasNSView, context: Context) {
        v.needsDisplay = true
        v.updateAnts()
        if let w = v.window {
            // proxy icon, edited dot on the close button, Window-menu title
            w.representedURL = model.fileURL
            w.isDocumentEdited = model.isEdited
            w.title = model.titleText
        }
    }
}

private enum DragMode {
    case pan(start: CGPoint, offset0: CGPoint)
    case move(id: Int, p0: CGPoint, c0: CGPoint)
    case scale(id: Int, d0: CGFloat, s0: Double)
    case rot(id: Int, a0: CGFloat, r0: Double)
    case cropNew(anchor: CGPoint)
    case cropMove(p0: CGPoint, r0: CGRect)
    case selNew(anchor: CGPoint)
    case selMove(p0: CGPoint, r0: CGRect)
}

private struct DragState {
    var mode: DragMode
    var moved = false
    var snapX = false
    var snapY = false
}

final class CanvasNSView: NSView {
    weak var model: EditorModel?
    private var drag: DragState?
    private var spaceDown = false
    private var mouse: CGPoint?
    private var cache: (version: Int, k: CGFloat, img: CGImage)?
    private var didInitialFit = false
    private var nudgeTask: Task<Void, Never>?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private static let checker: NSColor = {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            NSColor(white: 0.84, alpha: 1).setFill()
            NSRect(x: 0, y: 0, width: 8, height: 8).fill()
            NSRect(x: 8, y: 8, width: 8, height: 8).fill()
            return true
        }
        return NSColor(patternImage: img)
    }()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if let window {
            model?.window = window
            window.tabbingMode = .preferred
            window.tabbingIdentifier = "PicEditDocument"
            installCloseGuard()
        }
        DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard let m = model else { return }
        m.viewSize = newSize
        if !didInitialFit, m.hasDoc, newSize.width > 0 {
            didInitialFit = true
            DispatchQueue.main.async { m.fit() }
        }
    }

    // MARK: drawing

    private func composite(_ m: EditorModel) -> CGImage? {
        let backing = window?.backingScaleFactor ?? 2
        // render at (roughly) screen resolution, never above 100%
        let k = min(1, pow(2, ceil(log2(max(m.zoom * backing, 1 / 64)))))
        if let c = cache, c.version == m.contentVersion, c.k == k { return c.img }
        guard let img = m.R.composite(layers: m.layers, bg: m.bg, w: m.docW, h: m.docH, scale: k) else { return nil }
        cache = (m.contentVersion, k, img)
        return img
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext, let m = model else { return }
        ctx.setFillColor(NSColor(white: 0.165, alpha: 1).cgColor)   // neutral dark grey around the image, like other editors
        ctx.fill(bounds)
        guard m.hasDoc else { return }

        let z = m.zoom
        let docRect = CGRect(x: m.offset.x, y: m.offset.y, width: CGFloat(m.docW) * z, height: CGFloat(m.docH) * z)
        ctx.saveGState()
        ctx.setShadow(offset: .zero, blur: 18, color: CGColor(gray: 0, alpha: 0.45))
        ctx.setFillColor(.black)
        ctx.fill(docRect)
        ctx.restoreGState()
        ctx.saveGState()
        Self.checker.setFill()
        docRect.fill()
        ctx.restoreGState()

        if let img = composite(m) {
            ctx.interpolationQuality = z >= 3 ? .none : .high
            Renderer.drawUpright(ctx, img, docRect)
        }

        let accent = CGColor(srgbRed: 0.30, green: 0.64, blue: 1, alpha: 1)

        // centre snap guides
        if let d = drag, d.snapX || d.snapY {
            ctx.saveGState()
            ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.31, blue: 0.85, alpha: 1))
            ctx.setLineWidth(1); ctx.setLineDash(phase: 0, lengths: [4, 4])
            if d.snapX { let x = round(m.toView(CGPoint(x: CGFloat(m.docW) / 2, y: 0)).x) + 0.5; ctx.move(to: CGPoint(x: x, y: docRect.minY)); ctx.addLine(to: CGPoint(x: x, y: docRect.maxY)) }
            if d.snapY { let y = round(m.toView(CGPoint(x: 0, y: CGFloat(m.docH) / 2)).y) + 0.5; ctx.move(to: CGPoint(x: docRect.minX, y: y)); ctx.addLine(to: CGPoint(x: docRect.maxX, y: y)) }
            ctx.strokePath()
            ctx.restoreGState()
        }

        // selected layer's box
        if m.tool != .crop && m.tool != .select, let a = m.active {
            let q = m.corners(a).map(m.toView)
            ctx.setStrokeColor(accent); ctx.setLineWidth(1.5)
            ctx.addLines(between: q); ctx.closePath(); ctx.strokePath()
            let rh = rotHandle(q)
            ctx.move(to: rh.top); ctx.addLine(to: rh.p); ctx.strokePath()
            ctx.setFillColor(.white)
            for p in q {
                let r = CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)
                ctx.fill(r); ctx.stroke(r)
            }
            let c = CGRect(x: rh.p.x - 6, y: rh.p.y - 6, width: 12, height: 12)
            ctx.fillEllipse(in: c); ctx.strokeEllipse(in: c)
        }

        // crop overlay
        if m.tool == .crop, let c = m.crop {
            let r = CGRect(origin: m.toView(c.origin), size: CGSize(width: c.width * z, height: c.height * z))
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.58))
            ctx.addRect(bounds); ctx.addRect(r); ctx.fillPath(using: .evenOdd)
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.35)); ctx.setLineWidth(1)
            for i in 1...2 {
                let fx = r.minX + r.width * CGFloat(i) / 3, fy = r.minY + r.height * CGFloat(i) / 3
                ctx.move(to: CGPoint(x: fx, y: r.minY)); ctx.addLine(to: CGPoint(x: fx, y: r.maxY))
                ctx.move(to: CGPoint(x: r.minX, y: fy)); ctx.addLine(to: CGPoint(x: r.maxX, y: fy))
            }
            ctx.strokePath()
            ctx.setStrokeColor(.white); ctx.setLineWidth(1.5); ctx.stroke(r)
            ctx.setLineWidth(4)
            for (i, p) in cropCornersView(m).enumerated() {
                let dx: CGFloat = (i == 0 || i == 3) ? 1 : -1, dy: CGFloat = i < 2 ? 1 : -1
                ctx.move(to: CGPoint(x: p.x + dx * 16, y: p.y)); ctx.addLine(to: p); ctx.addLine(to: CGPoint(x: p.x, y: p.y + dy * 16))
            }
            ctx.strokePath()
            if let ci = m.cropInt {
                label("\(Int(ci.width)) × \(Int(ci.height))", at: CGPoint(x: r.minX, y: r.minY > 26 ? r.minY - 24 : r.minY + 6))
            }
        }

        // selection (marching ants)
        if let s = m.selection {
            var t = CGAffineTransform(translationX: m.offset.x, y: m.offset.y).scaledBy(x: z, y: z)
            if let vp = s.path.copy(using: &t) {
                ctx.saveGState()
                ctx.setLineWidth(1)
                ctx.addPath(vp); ctx.setStrokeColor(.black); ctx.strokePath()
                ctx.addPath(vp); ctx.setStrokeColor(.white); ctx.setLineDash(phase: antsPhase, lengths: [5, 5]); ctx.strokePath()
                ctx.restoreGState()
            }
            if case .selNew = drag?.mode {
                let r = CGRect(origin: m.toView(s.rect.origin), size: CGSize(width: s.rect.width * z, height: s.rect.height * z))
                label("\(Int(s.rect.width.rounded())) × \(Int(s.rect.height.rounded()))", at: CGPoint(x: r.minX, y: r.minY > 26 ? r.minY - 24 : r.minY + 6))
            }
        }

        // status
        var status = "\(m.docW) × \(m.docH) px"
        if let mp = mouse { let p = m.toDoc(mp); status = "\(Int(p.x.rounded())), \(Int(p.y.rounded())) px  ·  " + status }
        label(status, at: CGPoint(x: 10, y: bounds.height - 28), dim: true)
    }

    private func label(_ s: String, at p: CGPoint, dim: Bool = false) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: dim ? NSColor(white: 0.7, alpha: 1) : NSColor.white]
        let str = s as NSString
        let sz = str.size(withAttributes: attrs)
        let r = NSRect(x: p.x, y: p.y, width: sz.width + 12, height: sz.height + 4)
        NSColor(white: 0.08, alpha: 0.82).setFill()
        NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        str.draw(at: NSPoint(x: p.x + 6, y: p.y + 2), withAttributes: attrs)
    }

    private func rotHandle(_ q: [CGPoint]) -> (top: CGPoint, p: CGPoint) {
        let top = CGPoint(x: (q[0].x + q[1].x) / 2, y: (q[0].y + q[1].y) / 2)
        let c = CGPoint(x: (q[0].x + q[2].x) / 2, y: (q[0].y + q[2].y) / 2)
        var dx = top.x - c.x, dy = top.y - c.y
        let L = max(hypot(dx, dy), 0.001); dx /= L; dy /= L
        return (top, CGPoint(x: top.x + dx * 26, y: top.y + dy * 26))
    }

    /// -1 = rotate handle, 0...3 = corner, nil = none
    private func handleAt(_ m: EditorModel, _ a: Layer, _ sp: CGPoint) -> Int? {
        let q = m.corners(a).map(m.toView)
        let rh = rotHandle(q).p
        if hypot(sp.x - rh.x, sp.y - rh.y) < 10 { return -1 }
        for (i, p) in q.enumerated() where abs(sp.x - p.x) < 9 && abs(sp.y - p.y) < 9 { return i }
        return nil
    }

    private func cropCorners(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
    }
    private func cropCornersView(_ m: EditorModel) -> [CGPoint] { m.crop.map { cropCorners($0).map(m.toView) } ?? [] }
    private func cropHandleAt(_ m: EditorModel, _ sp: CGPoint) -> Int? {
        for (i, p) in cropCornersView(m).enumerated() where abs(sp.x - p.x) < 12 && abs(sp.y - p.y) < 12 { return i }
        return nil
    }

    // MARK: mouse

    private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let m = model, m.hasDoc else { return }
        let sp = point(e), p = m.toDoc(sp)
        if m.tool == .hand || spaceDown {
            drag = DragState(mode: .pan(start: sp, offset0: m.offset)); NSCursor.closedHand.set(); return
        }
        if e.clickCount == 2, let hit = m.topHit(p), hit.kind == .text {
            m.setActive(hit.id); m.wantsTextFocus = true; return
        }
        switch m.tool {
        case .move:
            if let a = m.active, let h = handleAt(m, a, sp) {
                if h == -1 { drag = DragState(mode: .rot(id: a.id, a0: atan2(p.y - a.cy, p.x - a.cx), r0: a.rot)) }
                else { drag = DragState(mode: .scale(id: a.id, d0: max(1, hypot(p.x - a.cx, p.y - a.cy)), s0: a.scale)) }
                return
            }
            if let hit = m.topHit(p) {
                if hit.id != m.activeId { m.setActive(hit.id) }
                drag = DragState(mode: .move(id: hit.id, p0: p, c0: CGPoint(x: hit.cx, y: hit.cy)))
            } else {
                m.setActive(nil)
            }
        case .crop:
            if let c = m.crop, let i = cropHandleAt(m, sp) {
                drag = DragState(mode: .cropNew(anchor: cropCorners(c)[(i + 2) % 4]))
            } else if let c = m.crop, c.contains(p) {
                drag = DragState(mode: .cropMove(p0: p, r0: c))
            } else {
                let q = m.clampDoc(p)
                m.crop = CGRect(origin: q, size: .zero)
                drag = DragState(mode: .cropNew(anchor: q))
            }
        case .select:
            if let s = m.selection, s.path.contains(p) {
                drag = DragState(mode: .selMove(p0: p, r0: s.rect))
            } else {
                m.selection = nil   // a click without dragging clears the selection
                drag = DragState(mode: .selNew(anchor: m.clampDoc(p)))
            }
        case .text:
            if let hit = m.topHit(p), hit.kind == .text {
                m.setActive(hit.id)
                drag = DragState(mode: .move(id: hit.id, p0: p, c0: CGPoint(x: hit.cx, y: hit.cy)))
                m.wantsTextFocus = true
            } else {
                m.addText(at: p)
            }
        case .hand:
            break
        }
        needsDisplay = true
    }

    override func mouseDragged(with e: NSEvent) {
        guard let m = model, var d = drag else { return }
        let sp = point(e), p = m.toDoc(sp)
        mouse = sp
        let shift = e.modifierFlags.contains(.shift)
        switch d.mode {
        case let .pan(start, o0):
            m.offset = CGPoint(x: o0.x + sp.x - start.x, y: o0.y + sp.y - start.y)
        case let .move(id, p0, c0):
            var nx = c0.x + p.x - p0.x, ny = c0.y + p.y - p0.y
            let t = 6 / m.zoom
            d.snapX = false; d.snapY = false
            if !e.modifierFlags.contains(.option) {
                if abs(nx - CGFloat(m.docW) / 2) < t { nx = CGFloat(m.docW) / 2; d.snapX = true }
                if abs(ny - CGFloat(m.docH) / 2) < t { ny = CGFloat(m.docH) / 2; d.snapY = true }
            }
            if shift { if abs(p.x - p0.x) > abs(p.y - p0.y) { ny = c0.y } else { nx = c0.x } }
            m.mutate(id) { $0.cx = nx; $0.cy = ny }
            d.moved = true
        case let .scale(id, d0, s0):
            m.mutate(id) { l in l.scale = max(0.005, s0 * hypot(p.x - l.cx, p.y - l.cy) / d0) }
            d.moved = true
        case let .rot(id, a0, r0):
            m.mutate(id) { l in
                var r = r0 + (atan2(p.y - l.cy, p.x - l.cx) - a0) * 180 / .pi
                if shift { r = (r / 15).rounded() * 15 }
                l.rot = normDeg(r)
            }
            d.moved = true
        case let .cropNew(anchor):
            m.crop = m.rectFrom(anchor, m.clampDoc(p))
        case let .selNew(anchor):
            let q = m.clampDoc(p)
            var w = q.x - anchor.x, h = q.y - anchor.y
            if shift {   // square / circle
                let k = min(abs(w), abs(h))
                w = w < 0 ? -k : k; h = h < 0 ? -k : k
            }
            let r = CGRect(x: min(anchor.x, anchor.x + w), y: min(anchor.y, anchor.y + h), width: abs(w), height: abs(h))
            m.selection = Selection(rect: r, ellipse: m.selectShape == .ellipse)
        case let .selMove(p0, r0):
            m.selection?.rect.origin = CGPoint(x: r0.minX + p.x - p0.x, y: r0.minY + p.y - p0.y)
        case let .cropMove(p0, r0):
            m.crop = CGRect(x: clampv(r0.minX + p.x - p0.x, 0, CGFloat(m.docW) - r0.width),
                            y: clampv(r0.minY + p.y - p0.y, 0, CGFloat(m.docH) - r0.height),
                            width: r0.width, height: r0.height)
        }
        drag = d
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) { endDrag(e) }

    private func endDrag(_ e: NSEvent) {
        guard let m = model, let d = drag else { return }
        drag = nil
        switch d.mode {
        case .pan: break
        case .cropNew, .cropMove:
            if let c = m.crop, c.width < 3 || c.height < 3 { m.crop = nil }
        case .selNew, .selMove:
            if let s = m.selection, s.rect.width < 2 || s.rect.height < 2 { m.selection = nil }
        default:
            if d.moved { m.commit() }
        }
        needsDisplay = true
        updateCursor(point(e))
    }

    override func otherMouseDown(with e: NSEvent) {
        guard let m = model, m.hasDoc else { return }
        drag = DragState(mode: .pan(start: point(e), offset0: m.offset)); NSCursor.closedHand.set()
    }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { endDrag(e) }

    override func mouseMoved(with e: NSEvent) {
        mouse = point(e)
        updateCursor(mouse)
        needsDisplay = true
    }

    override func mouseExited(with e: NSEvent) { mouse = nil; needsDisplay = true }

    override func scrollWheel(with e: NSEvent) {
        guard let m = model, m.hasDoc else { return }
        let sp = point(e)
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.option) {
            let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 10
            m.zoomBy(exp(dy * 0.01), at: sp)
        } else {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 10
            m.offset = CGPoint(x: m.offset.x + e.scrollingDeltaX * k, y: m.offset.y + e.scrollingDeltaY * k)
        }
    }

    override func magnify(with e: NSEvent) {
        model?.zoomBy(1 + e.magnification, at: point(e))
    }

    private func updateCursor(_ sp: CGPoint?) {
        guard let m = model, m.hasDoc else { NSCursor.arrow.set(); return }
        if m.tool == .hand || spaceDown { NSCursor.openHand.set(); return }
        switch m.tool {
        case .crop:
            if let sp, cropHandleAt(m, sp) != nil { NSCursor.crosshair.set() }
            else if let sp, let c = m.crop, c.contains(m.toDoc(sp)) { NSCursor.openHand.set() }
            else { NSCursor.crosshair.set() }
        case .select:
            if let sp, let s = m.selection, s.path.contains(m.toDoc(sp)) { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
        case .text:
            NSCursor.iBeam.set()
        default:
            if let sp, let a = m.active, let h = handleAt(m, a, sp) {
                (h == -1 ? NSCursor.pointingHand : NSCursor.crosshair).set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        guard let m = model else { return super.keyDown(with: e) }
        if !e.modifierFlags.intersection([.command, .control, .option]).isEmpty { return super.keyDown(with: e) }
        switch e.keyCode {
        case 49: // space
            if !e.isARepeat { spaceDown = true; updateCursor(mouse) }
            return
        case 36, 76: // return
            if m.tool == .crop, m.crop != nil { m.cropCanvas() }
            return
        case 53: // escape
            if m.crop != nil { m.crop = nil } else if m.selection != nil { m.deselect() } else { m.setActive(nil) }
            return
        case 51, 117: // delete: the selected area if there is one, otherwise the layer
            if m.selection != nil { m.eraseSelection() } else { m.deleteLayer() }
            return
        case 123, 124, 125, 126:
            guard let i = m.activeIndex else { return }
            let s: Double = e.modifierFlags.contains(.shift) ? 10 : 1
            switch e.keyCode {
            case 123: m.layers[i].cx -= s
            case 124: m.layers[i].cx += s
            case 125: m.layers[i].cy += s
            default: m.layers[i].cy -= s
            }
            m.scheduleCommit()
            return
        default: break
        }
        if m.hasDoc, let ch = e.charactersIgnoringModifiers?.lowercased(),
           let t = Tool.allCases.first(where: { $0.key.lowercased() == ch }) {
            m.tool = t; updateCursor(mouse); return
        }
        super.keyDown(with: e)
    }

    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 { spaceDown = false; updateCursor(mouse) } else { super.keyUp(with: e) }
    }

    // Edit menu (Cut / Copy / Paste / Delete / Select All) while the canvas has focus
    @objc func paste(_ sender: Any?) { model?.pasteFromClipboard() }
    @objc func copy(_ sender: Any?) { model?.copySelection() }
    @objc func cut(_ sender: Any?) { model?.cutSelection() }
    @objc override func selectAll(_ sender: Any?) { model?.selectAllCanvas() }
    @objc func delete(_ sender: Any?) {
        guard let m = model else { return }
        if m.selection != nil { m.eraseSelection() } else { m.deleteLayer() }
    }

    // marching ants
    private var antsPhase: CGFloat = 0
    private var antsTimer: Timer?

    func updateAnts() {
        let want = model?.selection != nil
        if want, antsTimer == nil {
            antsTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.antsPhase = (self.antsPhase + 1).truncatingRemainder(dividingBy: 10)
                    self.needsDisplay = true
                }
            }
        } else if !want {
            antsTimer?.invalidate(); antsTimer = nil
        }
    }

    private var closeGuard: CloseGuard?

    /// Asks about unsaved changes whenever the window or tab is about to close
    /// (red button, the tab's ×, ⌘W, Window menu).
    func installCloseGuard() {
        guard let window, let model else { return }
        if let g = window.delegate as? CloseGuard { g.model = model; closeGuard = g; return }
        let g = CloseGuard(original: window.delegate, model: model)
        closeGuard = g
        window.delegate = g
    }

}

/// Sits in front of SwiftUI's window delegate: answers `windowShouldClose` and forwards everything else.
final class CloseGuard: NSObject, NSWindowDelegate {
    weak var original: NSWindowDelegate?
    weak var model: EditorModel?

    init(original: NSWindowDelegate?, model: EditorModel) {
        self.original = original
        self.model = model
    }

    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        MainActor.assumeIsolated {
            guard let m = model else { return true }
            if !m.closeConfirmed {
                guard m.confirmDiscard() else { return false }
                m.closeConfirmed = true
            }
            return original?.windowShouldClose?(sender) ?? true
        }
    }
}
