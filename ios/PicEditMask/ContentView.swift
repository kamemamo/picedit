import SwiftUI
import PhotosUI

struct ContentView: View {
    @StateObject private var doc = MaskDocument()
    @State private var pick: PhotosPickerItem?
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var steadyZoom: CGFloat = 1
    @State private var steadyOffset: CGSize = .zero

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.secondarySystemBackground).ignoresSafeArea()
                if let img = doc.image {
                    photo(img)
                } else {
                    empty
                }
                if doc.busy {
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
            .onChange(of: pick) { _, item in
                guard let item else { return }
                Task {
                    if let data = try? await item.loadTransferable(type: Data.self) {
                        doc.load(data)
                        zoom = 1; offset = .zero; steadyZoom = 1; steadyOffset = .zero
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
            Text("隠したい人をタップすると、その人の形で黒く塗りつぶします。人を探すのは iPhone の中だけで、写真はどこにも送られません。")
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
            Image(decorative: img, scale: 1)
                .resizable()
                .frame(width: fit.width, height: fit.height)
                .scaleEffect(zoom)
                .offset(offset)
                .position(c)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                // double tap: zoom in on that spot, or back to the whole photo
                .onTapGesture(count: 2) { loc in
                    withAnimation(.easeInOut(duration: 0.25)) {
                        if zoom > 1.01 { zoom = 1; offset = .zero }
                        else { zoomTo(2.5, around: loc, c: c, fit: fit.size, view: geo.size) }
                        steadyZoom = zoom; steadyOffset = offset
                    }
                }
                .onTapGesture { loc in
                    // undo the zoom and pan, then the fit: pixels of the photo
                    let u = CGPoint(x: (loc.x - c.x - offset.width) / zoom, y: (loc.y - c.y - offset.height) / zoom)
                    let p = CGPoint(x: (u.x + fit.width / 2) / s, y: (u.y + fit.height / 2) / s)
                    guard p.x >= 0, p.y >= 0, p.x < iw, p.y < ih else { return }
                    // a finger misses by a few points: take the nearest person within ~28 pt
                    doc.tap(at: p, reach: 28 / (s * zoom))
                }
                .gesture(
                    MagnifyGesture()
                        .onChanged { v in
                            zoomTo(steadyZoom * v.magnification, around: v.startLocation, c: c, fit: fit.size, view: geo.size, from: (steadyZoom, steadyOffset))
                        }
                        .onEnded { _ in steadyZoom = zoom; steadyOffset = offset }
                        .simultaneously(with:
                            DragGesture(minimumDistance: 10)
                                .onChanged { v in
                                    guard zoom > 1.01 else { return }
                                    offset = clamped(CGSize(width: steadyOffset.width + v.translation.width,
                                                            height: steadyOffset.height + v.translation.height), fit.size, geo.size)
                                }
                                .onEnded { _ in steadyOffset = offset }
                        )
                )
        }
        .clipped()
        .padding(8)
        .overlay(alignment: .bottom) {
            if !doc.busy && !doc.canUndo {
                Text("隠したい人をタップ・ピンチで拡大")
                    .font(.footnote)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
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

