import SwiftUI
import PhotosUI

struct ContentView: View {
    @StateObject private var doc = MaskDocument()
    @State private var pick: PhotosPickerItem?
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var steadyZoom: CGFloat = 1
    @State private var steadyOffset: CGSize = .zero
    @State private var mode: Mode = .tap
    @State private var brushSize: CGFloat = 28          // points on screen
    @State private var stroke: [CGPoint] = []           // the stroke being drawn, photo pixels
    @State private var pinching = false                  // two fingers down: no painting
    @State private var dragging = false
    @State private var showAbout = false

    /// What a finger on the photo does.
    enum Mode: String, CaseIterable {
        case tap, color, add, erase
        var label: String { ["tap": "人を選ぶ", "color": "同じ色", "add": "ブラシ", "erase": "戻す"][rawValue]! }
        /// a tap does something (and one finger moves the zoomed photo); otherwise one finger paints
        var taps: Bool { self == .tap || self == .color }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.secondarySystemBackground).ignoresSafeArea()
                if let img = doc.image {
                    photo(img)
                } else {
                    empty
                }
                if doc.busy && mode != .color {   // a colour takes a moment: no spinner flashing while the slider moves
                    ProgressView("探しています…")
                        .padding(20)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .overlay(alignment: .top) {
                if let m = doc.message {
                    Text(m)
                        .font(.subheadline)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: doc.message)
            .navigationTitle("PicEdit Mask")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    PhotosPicker(selection: $pick, matching: .images) {
                        Label("写真を選ぶ", systemImage: "photo.on.rectangle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showAbout = true } label: { Label("このアプリについて", systemImage: "info.circle") }
                }
                if doc.image != nil {
                    ToolbarItemGroup(placement: .bottomBar) {
                        Button { doc.undo() } label: { Label("ひとつ戻す", systemImage: "arrow.uturn.backward") }
                            .disabled(!doc.canUndo || doc.busy)
                        Spacer()
                        if let item = doc.shareItem, let img = doc.image {
                            ShareLink(item: item, preview: SharePreview("写真", image: Image(decorative: img, scale: 1))) {
                                Label("共有", systemImage: "square.and.arrow.up")
                            }
                            .disabled(doc.busy)
                        }
                        Button { doc.saveToPhotos() } label: { Label("保存", systemImage: "square.and.arrow.down") }
                            .disabled(doc.busy)
                    }
                }
            }
            .sheet(isPresented: $showAbout) { AboutView() }
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        doc.load(data)
                        zoom = 1; offset = .zero; steadyZoom = 1; steadyOffset = .zero
                        mode = .tap
                    }
                    else { doc.say("この写真は読み込めませんでした") }
                    pick = nil
                }
            }
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("写真を選んでください", systemImage: "person.crop.rectangle")
        } description: {
            Text("隠したい人をタップすると、その人の形で黒く塗りつぶします。同じ色の所をまとめて塗ったり、ブラシで塗ったりもできます。写真を調べるのは iPhone の中だけで、写真はどこにも送られません。")
        } actions: {
            PhotosPicker(selection: $pick, matching: .images) {
                Text("写真を選ぶ")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func photo(_ img: CGImage) -> some View {
        GeometryReader { geo in
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let s = min(geo.size.width / iw, geo.size.height / ih)
            let fit = CGRect(x: (geo.size.width - iw * s) / 2, y: (geo.size.height - ih * s) / 2, width: iw * s, height: ih * s)
            let c = CGPoint(x: fit.midX, y: fit.midY)
            // view point ↔ photo pixel (undo the zoom and pan, then the fit)
            let toPhoto = { (loc: CGPoint) -> CGPoint in
                let u = CGPoint(x: (loc.x - c.x - offset.width) / zoom, y: (loc.y - c.y - offset.height) / zoom)
                return CGPoint(x: (u.x + fit.width / 2) / s, y: (u.y + fit.height / 2) / s)
            }
            let toView = { (p: CGPoint) -> CGPoint in
                CGPoint(x: c.x + offset.width + zoom * (p.x * s - fit.width / 2), y: c.y + offset.height + zoom * (p.y * s - fit.height / 2))
            }
            let tap = SpatialTapGesture().onEnded { v in
                let p = toPhoto(v.location)
                guard p.x >= 0, p.y >= 0, p.x < iw, p.y < ih else { return }
                if mode == .color { doc.fillColor(at: p); return }
                // a finger misses by a few points: take the nearest person within ~28 pt
                doc.tap(at: p, reach: 28 / (s * zoom))
            }
            // double tap: zoom in on that spot, or back to the whole photo
            let doubleTap = SpatialTapGesture(count: 2).onEnded { v in
                withAnimation(.easeInOut(duration: 0.25)) {
                    if zoom > 1.01 { zoom = 1; offset = .zero }
                    else { zoomTo(2.5, around: v.location, c: c, fit: fit.size, view: geo.size) }
                    steadyZoom = zoom; steadyOffset = offset
                }
            }
            let pinch = MagnifyGesture()
                .onChanged { v in
                    pinching = true; stroke = []           // two fingers: not a brush stroke
                    zoomTo(steadyZoom * v.magnification, around: v.startLocation, c: c, fit: fit.size, view: geo.size, from: (steadyZoom, steadyOffset))
                }
                .onEnded { _ in
                    steadyZoom = zoom; steadyOffset = offset
                    if !dragging { pinching = false }
                }
            // one finger: moves the zoomed photo, or paints with the brush
            let drag = DragGesture(minimumDistance: mode.taps ? 10 : 0)
                .onChanged { v in
                    dragging = true
                    if mode.taps {
                        guard zoom > 1.01 else { return }
                        offset = clamped(CGSize(width: steadyOffset.width + v.translation.width,
                                                height: steadyOffset.height + v.translation.height), fit.size, geo.size)
                    } else if !pinching {
                        stroke.append(toPhoto(v.location))
                    }
                }
                .onEnded { _ in
                    dragging = false
                    if mode.taps { steadyOffset = offset }
                    else if !pinching, !stroke.isEmpty { doc.brush(stroke, width: brushSize / (s * zoom), erase: mode == .erase) }
                    stroke = []; pinching = false
                }
            ZStack {
                Image(decorative: img, scale: 1)
                    .resizable()
                    .frame(width: fit.width, height: fit.height)
                    .scaleEffect(zoom)
                    .offset(offset)
                    .position(c)
                // the stroke so far (it is painted into the photo when the finger lifts)
                if !stroke.isEmpty {
                    Path { path in
                        path.addLines(stroke.map(toView))
                        if stroke.count == 1 { path.addLine(to: toView(stroke[0])) }
                    }
                    .stroke(mode == .erase ? Color.white.opacity(0.6) : Color.black,
                            style: StrokeStyle(lineWidth: brushSize, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(doubleTap.exclusively(before: tap), including: mode.taps ? .all : .none)
            .gesture(pinch.simultaneously(with: drag))
        }
        .clipped()
        .padding(8)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if mode == .color {
                    VStack(spacing: 6) {
                        HStack {
                            Text("似ている幅").font(.footnote)
                            Slider(value: $doc.colorTolerance, in: 0...100)
                        }
                        Picker("選ぶ所", selection: $doc.colorContiguous) {
                            Text("つながった所").tag(true)
                            Text("写真全体").tag(false)
                        }
                        .pickerStyle(.segmented)
                        if !doc.busy && !doc.canUndo {
                            Text("塗りたい色の所をタップ").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                } else if mode != .tap {
                    HStack {
                        Image(systemName: "circle.fill").font(.system(size: 8))
                        Slider(value: $brushSize, in: 8...80)
                        Image(systemName: "circle.fill").font(.system(size: 20))
                    }
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                } else if !doc.busy && !doc.canUndo {
                    Text("隠したい人をタップ・ピンチで拡大")
                        .font(.footnote)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
                Picker("使い方", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { m in Text(m.label).tag(m) }
                }
                .pickerStyle(.segmented)
            }
            .padding(.horizontal, 24).padding(.bottom, 10)
        }
    }

    /// Zooms to `z` (1–8×) keeping the photo point under `a` (view coordinates) in place.
    private func zoomTo(_ z: CGFloat, around a: CGPoint, c: CGPoint, fit: CGSize, view: CGSize,
                        from start: (CGFloat, CGSize)? = nil) {
        let (z0, o0) = start ?? (zoom, offset)
        let nz = min(8, max(1, z))
        let o = CGSize(width: a.x - c.x - nz * (a.x - c.x - o0.width) / z0,
                       height: a.y - c.y - nz * (a.y - c.y - o0.height) / z0)
        zoom = nz
        offset = clamped(o, fit, view)
    }

    /// Keeps the zoomed photo covering the view (no empty edges past the photo).
    private func clamped(_ o: CGSize, _ fit: CGSize, _ view: CGSize) -> CGSize {
        let mx = max(0, (fit.width * zoom - view.width) / 2), my = max(0, (fit.height * zoom - view.height) / 2)
        return CGSize(width: min(mx, max(-mx, o.width)), height: min(my, max(-my, o.height)))
    }
}


/// The app's version and the licences of what it carries (SAM 2.1, Apache 2.0).
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private func text(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
                    Text("PicEdit Mask \(v)").font(.headline)
                    Text("写真の中の人や物を、その形で黒く塗りつぶします。写真を調べるのは iPhone の中だけで、写真はどこにも送られません。")
                        .font(.subheadline)
                    Text(text("THIRD-PARTY-NOTICES")).font(.footnote)
                    Divider()
                    Text(text("Apache-2.0")).font(.system(size: 11, design: .monospaced))
                }
                .padding()
                .textSelection(.enabled)
            }
            .navigationTitle("このアプリについて")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } } }
        }
    }
}
