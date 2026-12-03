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
    /// corner handle: `grab0` is where it started, `anchor` the opposite corner, `c0` the centre
    case scale(id: Int, grab0: CGPoint, anchor: CGPoint, c0: CGPoint, s0: Double)
    /// edge handle: width only (axis 0) or height only (1); `anchor` is the middle of the opposite edge
    case stretch(id: Int, axis: Int, grab0: CGPoint, anchor: CGPoint, c0: CGPoint, sx0: Double, sy0: Double)
    case rot(id: Int, a0: CGFloat, r0: Double)
    case cropNew(anchor: CGPoint)
    case cropMove(p0: CGPoint, r0: CGRect)
    case selNew(anchor: CGPoint)
    case selMove(p0: CGPoint, r0: CGRect)
    case brush(last: CGPoint)
    /// mask tool: a click on a person (or on something already picked); a drag draws a box to hide
    case maskClick(anchor: CGPoint)
    case maskRect(anchor: CGPoint)
    case perspCorner(i: Int)
    case guideNew(a: CGPoint)
    case pointMove(i: Int)
    case guideEnd(i: Int, end: Int)
    case perspMove(p0: CGPoint, c0: [CGPoint])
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
    private var cache: (version: Int, k: CGFloat, hidden: Int?, img: CGImage)?

    /// The layer being distorted is drawn by the perspective tool itself, not in the composite.
    private func distortingId(_ m: EditorModel) -> Int? {
        m.tool == .perspective && m.perspMode == "corners" && m.perspCorners != nil ? m.perspLayer?.id : nil
    }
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
        let hidden = distortingId(m)
        if let c = cache, c.version == m.contentVersion, c.k == k, c.hidden == hidden { return c.img }
        let shown = hidden == nil ? m.layers : m.layers.map { var l = $0; if l.id == hidden { l.visible = false }; return l }
        guard let img = m.R.composite(layers: shown, bg: m.bg, w: m.docW, h: m.docH, scale: k) else { return nil }
        cache = (m.contentVersion, k, hidden, img)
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
        if m.tool != .crop && m.tool != .select && m.tool != .mask && m.tool != .perspective, let a = m.active {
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
            // edge handles: stretch width or height only
            for p in edgeMids(q) {
                let r = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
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

        // perspective tool: straight grid over the canvas (to judge lens distortion), the quad, its grid, handles, loupe
        if m.tool == .perspective {
            // in guides mode the straight grid goes here; in corners mode it is drawn on top of the distorted picture
            if m.showLensGrid && m.perspMode != "corners" { drawStraightGrid(ctx, docRect) }
            if m.perspMode == "points" {
                drawPoints(ctx, m)
            } else if m.perspMode == "guides" {
                drawGuides(ctx, m)
            } else if let c = m.perspCorners, c.count == 4 {
                let q = c.map(m.toView)
                ctx.saveGState()
                // the picture with its corners where the handles are (it stretches with them)
                if let (img, r) = m.distortPreview(viewQuad: q, backing: window?.backingScaleFactor ?? 2) {
                    ctx.saveGState()
                    // not clipped to the canvas: corners pulled outward show the picture spreading there too
                    if !m.perspFitCanvas { ctx.clip(to: docRect) }
                    ctx.setAlpha(m.perspLayer?.opacity ?? 1)
                    ctx.interpolationQuality = .high
                    Renderer.drawUpright(ctx, img, r)
                    ctx.restoreGState()
                }
                // straight grid over the picture: compare the building's lines with it
                if m.showLensGrid { drawStraightGrid(ctx, bounds, strong: true) }
                ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.3, alpha: 1)); ctx.setLineWidth(1.5)
                ctx.addLines(between: q); ctx.closePath(); ctx.strokePath()
                for p in q {
                    let r = CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)
                    ctx.setFillColor(CGColor(gray: 1, alpha: 0.9)); ctx.fillEllipse(in: r)
                    ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8)); ctx.setLineWidth(1.5); ctx.strokeEllipse(in: r)
                }
                ctx.restoreGState()
            }
        }

        // privacy-mask candidates: red = will be hidden, dashed = not
        if m.tool == .mask, !m.maskCandidates.isEmpty { drawCandidates(ctx, m) }
        if m.tool == .mask, let r0 = m.maskDraft {
            let r = CGRect(origin: m.toView(r0.origin), size: CGSize(width: r0.width * z, height: r0.height * z))
            ctx.saveGState()
            ctx.setFillColor(CGColor(srgbRed: 1, green: 0.27, blue: 0.27, alpha: 0.2)); ctx.fill(r)
            ctx.setLineWidth(1)
            ctx.setStrokeColor(.black); ctx.stroke(r)
            ctx.setStrokeColor(.white); ctx.setLineDash(phase: antsPhase, lengths: [5, 5]); ctx.stroke(r)
            ctx.restoreGState()
        }
        if m.tool == .mask, m.pickMode.isBrush, let mp = mouse {
            let d = CGFloat(m.brushSize)
            let r = CGRect(x: mp.x - d / 2, y: mp.y - d / 2, width: d, height: d)
            ctx.saveGState()
            ctx.setLineWidth(1)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.7)); ctx.strokeEllipse(in: r.insetBy(dx: -1, dy: -1))
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.95)); ctx.strokeEllipse(in: r)
            ctx.restoreGState()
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

    private func drawCandidates(_ ctx: CGContext, _ m: EditorModel) {
        let red = CGColor(srgbRed: 1, green: 0.27, blue: 0.27, alpha: 1)
        for c in m.maskCandidates {
            let r = CGRect(origin: m.toView(c.rect.origin), size: CGSize(width: c.rect.width * m.zoom, height: c.rect.height * m.zoom))
            ctx.saveGState()
            if c.on, let shape = c.shape {
                // the outline that will be hidden, and a thin box around it
                ctx.saveGState()
                ctx.translateBy(x: r.minX, y: r.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.clip(to: CGRect(origin: .zero, size: r.size), mask: shape)
                ctx.setFillColor(red.copy(alpha: 0.45)!); ctx.fill(CGRect(origin: .zero, size: r.size))
                ctx.restoreGState()
                ctx.setStrokeColor(red.copy(alpha: 0.8)!); ctx.setLineWidth(1); ctx.stroke(r)
            } else if c.on {
                ctx.setFillColor(red.copy(alpha: 0.28)!); ctx.fill(r)
                ctx.setStrokeColor(red); ctx.setLineWidth(2); ctx.stroke(r)
            } else {
                ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6)); ctx.setLineWidth(1); ctx.stroke(r)
                ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.9)); ctx.setLineDash(phase: 0, lengths: [4, 3]); ctx.stroke(r)
            }
            ctx.restoreGState()
            if c.on && (c.kind == .person || r.width > 60) {
                label(c.label, at: CGPoint(x: r.minX, y: r.minY > 26 ? r.minY - 24 : r.maxY + 4))
            }
        }
    }

    /// Magnified view (4× the current zoom) around a corner being dragged, so it can be placed exactly.
    private func drawLoupe(_ ctx: CGContext, _ m: EditorModel, docPoint p: CGPoint, viewPoint vp: CGPoint) {
        guard let img = composite(m) else { return }
        let size: CGFloat = 150, mag: CGFloat = 4
        let k = CGFloat(img.width) / CGFloat(max(1, m.docW))     // composite pixels per document pixel
        let half = size / 2 / (m.zoom * mag)                     // document pixels shown each side
        var loupe = CGRect(x: vp.x - size - 30, y: vp.y - size - 30, width: size, height: size)
        if loupe.minX < 8 { loupe.origin.x = vp.x + 30 }
        if loupe.minY < 8 { loupe.origin.y = vp.y + 30 }
        ctx.saveGState()
        ctx.addEllipse(in: loupe); ctx.clip()
        ctx.setFillColor(NSColor(white: 0.165, alpha: 1).cgColor); ctx.fill(loupe)
        // the part of the canvas around p, clipped to the canvas
        let want = CGRect(x: (p.x - half) * k, y: (p.y - half) * k, width: half * 2 * k, height: half * 2 * k)
        let have = want.intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)).integral
        if !have.isNull, have.width >= 1, have.height >= 1, let sub = img.cropping(to: have) {
            let s = size / want.width
            let r = CGRect(x: loupe.minX + (have.minX - want.minX) * s, y: loupe.minY + (have.minY - want.minY) * s,
                           width: have.width * s, height: have.height * s)
            ctx.interpolationQuality = .none
            Renderer.drawUpright(ctx, sub, r)
        }
        // crosshair
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 0.85, blue: 0.3, alpha: 1)); ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: loupe.midX, y: loupe.minY)); ctx.addLine(to: CGPoint(x: loupe.midX, y: loupe.maxY))
        ctx.move(to: CGPoint(x: loupe.minX, y: loupe.midY)); ctx.addLine(to: CGPoint(x: loupe.maxX, y: loupe.midY))
        ctx.strokePath()
        ctx.restoreGState()
        ctx.setStrokeColor(.white); ctx.setLineWidth(2); ctx.strokeEllipse(in: loupe)
    }

    /// Evenly spaced straight lines over `r` (about 12 across the longer side, aligned to whole pixels).
    private func drawStraightGrid(_ ctx: CGContext, _ r: CGRect, strong: Bool = false) {
        let step = max(24, max(r.width, r.height) / (strong ? 16 : 12))
        let path = CGMutablePath()
        var x = r.minX + step
        while x < r.maxX - 0.5 { path.move(to: CGPoint(x: round(x) + 0.5, y: r.minY)); path.addLine(to: CGPoint(x: round(x) + 0.5, y: r.maxY)); x += step }
        var y = r.minY + step
        while y < r.maxY - 0.5 { path.move(to: CGPoint(x: r.minX, y: round(y) + 0.5)); path.addLine(to: CGPoint(x: r.maxX, y: round(y) + 0.5)); y += step }
        ctx.saveGState()
        if strong {
            // dark line under a light one, so it shows on both sky and walls
            ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.35)); ctx.setLineWidth(2); ctx.strokePath()
            ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.55)); ctx.setLineWidth(1); ctx.strokePath()
        } else {
            ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.22)); ctx.setLineWidth(1); ctx.strokePath()
        }
        ctx.restoreGState()
    }

    private func drawGuides(_ ctx: CGContext, _ m: EditorModel) {
        let vCol = CGColor(srgbRed: 0.25, green: 0.85, blue: 1, alpha: 1), hCol = CGColor(srgbRed: 1, green: 0.4, blue: 0.75, alpha: 1)
        var all = m.guides.enumerated().map { ($0.offset, $0.element) }
        if let d = m.guideDraft { all.append((-1, d)) }
        for (_, g) in all {
            let a = m.toView(g.a), b = m.toView(g.b)
            let col = g.vertical ? vCol : hCol
            ctx.saveGState()
            // dark under-stroke so the line shows on any picture
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6)); ctx.setLineWidth(3.5)
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            ctx.setStrokeColor(col); ctx.setLineWidth(1.5)
            ctx.move(to: a); ctx.addLine(to: b); ctx.strokePath()
            for p in [a, b] {
                let r = CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)
                ctx.setFillColor(col); ctx.fillEllipse(in: r)
                ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8)); ctx.setLineWidth(1.2); ctx.strokeEllipse(in: r)
            }
            ctx.restoreGState()
            label(g.vertical ? "縦" : "横", at: CGPoint(x: (a.x + b.x) / 2 + 8, y: (a.y + b.y) / 2 - 10))
        }
        switch drag?.mode {
        case .guideNew?: if let d = m.guideDraft { drawLoupe(ctx, m, docPoint: d.b, viewPoint: m.toView(d.b)) }
        case let .guideEnd(i, end)?:
            if m.guides.indices.contains(i) {
                let p = end == 0 ? m.guides[i].a : m.guides[i].b
                drawLoupe(ctx, m, docPoint: p, viewPoint: m.toView(p))
            }
        default: break
        }
    }

    private func drawPoints(_ ctx: CGContext, _ m: EditorModel) {
        let col = CGColor(srgbRed: 1, green: 0.4, blue: 0.75, alpha: 1)
        let pts = m.perspPoints
        guard !pts.isEmpty else { return }
        // connect in rectangle order once all four are placed, otherwise in clicking order
        let ring = (pts.count == 4 ? m.orderedQuad(pts) : pts).map(m.toView)
        ctx.saveGState()
        if ring.count >= 2 {
            let path = CGMutablePath(); path.addLines(between: ring); if ring.count == 4 { path.closeSubpath() }
            ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6)); ctx.setLineWidth(3.5); ctx.strokePath()
            ctx.addPath(path); ctx.setStrokeColor(col); ctx.setLineWidth(1.5); ctx.strokePath()
        }
        for (i, p) in pts.map(m.toView).enumerated() {
            let r = CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)
            ctx.setFillColor(col); ctx.fillEllipse(in: r)
            ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.8)); ctx.setLineWidth(1.2); ctx.strokeEllipse(in: r)
            label("\(i + 1)", at: CGPoint(x: p.x + 9, y: p.y - 22))
        }
        ctx.restoreGState()
        if case let .pointMove(i)? = drag?.mode, pts.indices.contains(i) {
            drawLoupe(ctx, m, docPoint: pts[i], viewPoint: m.toView(pts[i]))
        }
    }

    private func pointAt(_ m: EditorModel, _ sp: CGPoint) -> Int? {
        m.perspPoints.map(m.toView).lastIndex { hypot($0.x - sp.x, $0.y - sp.y) < 10 }
    }

    /// (guide index, 0 = start / 1 = end) of the guide end under `sp`.
    private func guideEndAt(_ m: EditorModel, _ sp: CGPoint) -> (Int, Int)? {
        for (i, g) in m.guides.enumerated().reversed() {
            if hypot(m.toView(g.a).x - sp.x, m.toView(g.a).y - sp.y) < 10 { return (i, 0) }
            if hypot(m.toView(g.b).x - sp.x, m.toView(g.b).y - sp.y) < 10 { return (i, 1) }
        }
        return nil
    }

    private func perspHandleAt(_ m: EditorModel, _ sp: CGPoint) -> Int? {
        guard let c = m.perspCorners else { return nil }
        return c.map(m.toView).firstIndex { hypot($0.x - sp.x, $0.y - sp.y) < 12 }
    }

    private func perspContains(_ m: EditorModel, _ p: CGPoint) -> Bool {
        guard let c = m.perspCorners, c.count == 4 else { return false }
        let path = CGMutablePath(); path.addLines(between: c); path.closeSubpath()
        return path.contains(p)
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

    /// Middles of the top, right, bottom and left edges.
    private func edgeMids(_ q: [CGPoint]) -> [CGPoint] {
        (0..<4).map { CGPoint(x: (q[$0].x + q[($0 + 1) % 4].x) / 2, y: (q[$0].y + q[($0 + 1) % 4].y) / 2) }
    }

    /// -1 = rotate handle, 0...3 = corner, 4...7 = edge (top, right, bottom, left), nil = none
    private func handleAt(_ m: EditorModel, _ a: Layer, _ sp: CGPoint) -> Int? {
        let q = m.corners(a).map(m.toView)
        let rh = rotHandle(q).p
        if hypot(sp.x - rh.x, sp.y - rh.y) < 10 { return -1 }
        for (i, p) in q.enumerated() where abs(sp.x - p.x) < 9 && abs(sp.y - p.y) < 9 { return i }
        for (i, p) in edgeMids(q).enumerated() where abs(sp.x - p.x) < 8 && abs(sp.y - p.y) < 8 { return 4 + i }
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
                else if h >= 4 {
                    let axis = (h == 5 || h == 7) ? 0 : 1   // right / left edges: width; top / bottom: height
                    let mids = edgeMids(m.corners(a))
                    drag = DragState(mode: .stretch(id: a.id, axis: axis, grab0: mids[h - 4], anchor: mids[(h - 4 + 2) % 4],
                                                    c0: CGPoint(x: a.cx, y: a.cy), sx0: a.scale, sy0: a.scaleY))
                } else {
                    let q = m.corners(a)
                    drag = DragState(mode: .scale(id: a.id, grab0: q[h], anchor: q[(h + 2) % 4], c0: CGPoint(x: a.cx, y: a.cy), s0: a.scale))
                }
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
        case .mask where m.pickMode.isBrush:
            m.beginBrush(at: p)
            drag = DragState(mode: .brush(last: p))
        case .mask:
            let q = m.clampDoc(p)
            drag = DragState(mode: m.pickMode == .rect ? .maskRect(anchor: q) : .maskClick(anchor: q))
        case .select:
            if let s = m.selection, s.path.contains(p) {
                drag = DragState(mode: .selMove(p0: p, r0: s.rect))
            } else {
                m.selection = nil   // a click without dragging clears the selection
                drag = DragState(mode: .selNew(anchor: m.clampDoc(p)))
            }
        case .perspective where m.perspMode == "points":
            if m.perspLayer == nil, let hit = m.topHit(p), hit.kind == .image {
                m.setActive(hit.id)
            } else if let i = pointAt(m, sp) {
                drag = DragState(mode: .pointMove(i: i))
            } else if m.perspLayer != nil, m.perspPoints.count < 4 {
                m.perspPoints.append(p)
                drag = DragState(mode: .pointMove(i: m.perspPoints.count - 1))   // keep dragging to place it exactly
            }
        case .perspective where m.perspMode == "guides":
            if m.perspLayer == nil, let hit = m.topHit(p), hit.kind == .image {
                m.setActive(hit.id)
            } else if let (i, end) = guideEndAt(m, sp) {
                drag = DragState(mode: .guideEnd(i: i, end: end))
            } else if m.perspLayer != nil {
                m.guideDraft = GuideLine(a: p, b: p)
                drag = DragState(mode: .guideNew(a: p))
            }
        case .perspective:
            if let i = perspHandleAt(m, sp) {
                drag = DragState(mode: .perspCorner(i: i))
            } else if perspContains(m, p), let c = m.perspCorners {
                drag = DragState(mode: .perspMove(p0: p, c0: c))
            } else if let hit = m.topHit(p), hit.kind == .image, hit.id != m.activeId {
                m.setActive(hit.id)   // switch to the clicked picture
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
        case let .stretch(id, axis, grab0, anchor, c0, sx0, sy0):
            // the opposite edge stays put; with ⌥ the centre does
            let len0 = max(1, hypot(grab0.x - anchor.x, grab0.y - anchor.y))
            let u = CGPoint(x: (grab0.x - anchor.x) / len0, y: (grab0.y - anchor.y) / len0)
            let fromCentre = e.modifierFlags.contains(.option)
            let len = fromCentre ? 2 * abs((p.x - c0.x) * u.x + (p.y - c0.y) * u.y)
                                 : max(0, (p.x - anchor.x) * u.x + (p.y - anchor.y) * u.y)
            let f = max(0.005, len / len0)
            let centre = fromCentre ? c0 : CGPoint(x: anchor.x + u.x * len0 * f / 2, y: anchor.y + u.y * len0 * f / 2)
            m.mutate(id) { l in
                if axis == 0 { l.scale = max(0.005, sx0 * f); l.stretch = sy0 / l.scale }
                else { l.scale = sx0; l.stretch = max(0.005, sy0 * f) / sx0 }
                l.cx = centre.x; l.cy = centre.y
            }
            d.moved = true
        case let .scale(id, grab0, anchor, c0, s0):
            // the opposite corner stays put; with ⌥ the centre does
            let fromCentre = e.modifierFlags.contains(.option)
            let base = fromCentre ? c0 : anchor
            let f = max(0.005, hypot(p.x - base.x, p.y - base.y) / max(1, hypot(grab0.x - base.x, grab0.y - base.y)))
            let centre = fromCentre ? c0 : CGPoint(x: anchor.x + (grab0.x - anchor.x) * f / 2, y: anchor.y + (grab0.y - anchor.y) * f / 2)
            m.mutate(id) { l in l.scale = max(0.005, s0 * f); l.cx = centre.x; l.cy = centre.y }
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
        case let .perspCorner(i):
            m.perspCorners?[i] = p
        case let .pointMove(i):
            if m.perspPoints.indices.contains(i) { m.perspPoints[i] = p }
        case let .guideNew(a):
            var b = p
            if shift {   // exactly vertical / horizontal on screen is not useful here; shift snaps to 15° steps instead
                let ang = (atan2(p.y - a.y, p.x - a.x) / (.pi / 12)).rounded() * (.pi / 12), len = hypot(p.x - a.x, p.y - a.y)
                b = CGPoint(x: a.x + cos(ang) * len, y: a.y + sin(ang) * len)
            }
            m.guideDraft = GuideLine(a: a, b: b)
        case let .guideEnd(i, end):
            if m.guides.indices.contains(i) { if end == 0 { m.guides[i].a = p } else { m.guides[i].b = p } }
        case let .perspMove(p0, c0):
            m.perspCorners = c0.map { CGPoint(x: $0.x + p.x - p0.x, y: $0.y + p.y - p0.y) }
        case let .brush(last):
            m.brush(from: last, to: p)
            d.mode = .brush(last: p)
        case let .maskRect(anchor):
            let q = m.clampDoc(p)
            m.maskDraft = CGRect(x: min(anchor.x, q.x), y: min(anchor.y, q.y), width: abs(q.x - anchor.x), height: abs(q.y - anchor.y))
        case .maskClick:
            break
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
        case .selNew:
            if let s = m.selection, s.rect.width < 2 || s.rect.height < 2 { m.selection = nil }
        case .brush:
            m.endBrush()
        case let .maskClick(anchor):
            // something already picked turns on or off; anywhere else, the person there is picked.
            // The second click of a double click does nothing (it would turn off what the first one picked).
            if e.clickCount > 1 { break }
            if !m.toggleCandidate(at: anchor) {
                if m.pickMode == .color { m.pickColor(at: anchor) } else { m.pickPerson(at: anchor) }
            }
        case let .maskRect(anchor):
            let r = m.maskDraft
            m.maskDraft = nil
            if let r, r.width * m.zoom >= 4, r.height * m.zoom >= 4 { m.addArea(r) } else { _ = m.toggleCandidate(at: anchor) }
        case .selMove:
            if let s = m.selection, s.rect.width < 2 || s.rect.height < 2 { m.selection = nil }
        case .guideNew:
            if let g = m.guideDraft, hypot(g.b.x - g.a.x, g.b.y - g.a.y) * m.zoom >= 12 { m.addGuide(g) }
            m.guideDraft = nil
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
        case .perspective where m.perspMode == "points":
            if let sp, pointAt(m, sp) != nil { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
        case .perspective where m.perspMode == "guides":
            if let sp, guideEndAt(m, sp) != nil { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
        case .perspective:
            if let sp, perspHandleAt(m, sp) != nil { NSCursor.crosshair.set() }
            else if let sp, perspContains(m, m.toDoc(sp)) { NSCursor.openHand.set() }
            else { NSCursor.arrow.set() }
        case .select:
            if let sp, let s = m.selection, s.path.contains(m.toDoc(sp)) { NSCursor.openHand.set() } else { NSCursor.crosshair.set() }
        case .mask:
            if m.pickMode.isBrush { NSCursor.arrow.set() } else { NSCursor.crosshair.set() }
        case .text:
            NSCursor.iBeam.set()
        default:
            if let sp, let a = m.active, let h = handleAt(m, a, sp) {
                let c: NSCursor = h == -1 ? .pointingHand : h == 5 || h == 7 ? .resizeLeftRight : h >= 4 ? .resizeUpDown : .crosshair
                c.set()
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
            if m.tool == .perspective { m.perspMode == "corners" ? m.applyDistort() : m.applyGuides() }
            return
        case 53: // escape
            if m.tool == .perspective, m.perspMode == "points", !m.perspPoints.isEmpty { m.perspPoints = [] }
            else if m.tool == .perspective, m.perspMode == "guides", !m.guides.isEmpty { m.guides = [] }
            else if m.tool == .perspective, m.perspCorners != nil { m.resetPersp() }
            else if m.crop != nil { m.crop = nil } else if m.selection != nil { m.deselect() } else { m.setActive(nil) }
            return
        case 51, 117: // delete: the last guide line, the selected area, or the layer
            if m.tool == .perspective {
                if m.perspMode == "points", !m.perspPoints.isEmpty { m.perspPoints.removeLast() }
                if m.perspMode == "guides", !m.guides.isEmpty { m.guides.removeLast() }
                return
            }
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
