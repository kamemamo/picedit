import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct PicEditApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = EditorModel.shared

    var body: some Scene {
        Window("PicEdit", id: "main") {
            ContentView().environmentObject(model)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false)) // the title is drawn in the toolbar, next to the export buttons
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新規キャンバス…") { model.showNew = true }.keyboardShortcut("n")
                Button("画像を開く / 追加…") { model.openPanel() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("書き出し…") { model.showExport = true }.keyboardShortcut("e").disabled(!model.hasDoc)
            }
            CommandGroup(replacing: .undoRedo) {
                Button("元に戻す") { model.undo() }.keyboardShortcut("z").disabled(!model.canUndo)
                Button("やり直し") { model.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!model.canRedo)
            }
            CommandMenu("レイヤー") {
                Button("レイヤーを複製") { model.duplicateLayer() }.keyboardShortcut("j").disabled(model.active == nil)
                Button("前面へ") { model.moveLayer(1) }.keyboardShortcut("]").disabled(model.active == nil)
                Button("背面へ") { model.moveLayer(-1) }.keyboardShortcut("[").disabled(model.active == nil)
                Divider()
                Button("レイヤーを削除") { model.deleteLayer() }.disabled(model.active == nil)
            }
            CommandGroup(after: .toolbar) {
                Button("拡大") { model.zoomBy(1.25) }.keyboardShortcut("+")
                Button("縮小") { model.zoomBy(0.8) }.keyboardShortcut("-")
                Button("全体を表示") { model.fit() }.keyboardShortcut("0")
                Button("100%表示") { model.setZoom(1) }.keyboardShortcut("1")
                Divider()
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // images passed on the command line
        let files = CommandLine.arguments.dropFirst()
            .filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !files.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { MainActor.assumeIsolated { EditorModel.shared.load(urls: files) } }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { EditorModel.shared.load(urls: urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let dirty = MainActor.assumeIsolated { EditorModel.shared.isDirty && !EditorModel.shared.layers.isEmpty }
        guard dirty else { return .terminateNow }
        let a = NSAlert()
        a.messageText = "編集内容は保存されていません。終了しますか？"
        a.informativeText = "書き出していない変更は失われます。"
        a.addButton(withTitle: "終了"); a.addButton(withTitle: "キャンセル")
        return a.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}

struct ContentView: View {
    @EnvironmentObject var m: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            ToolColumn()
            Divider()
            ZStack {
                CanvasView(model: m)
                if !m.hasDoc { EmptyState() }
                if let t = m.toast {
                    VStack {
                        Spacer()
                        Text(t).font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 8)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .padding(.bottom, 24)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in m.load(urls: urls); return true }
            Divider()
            VStack(spacing: 0) {
                PropsPanel()
                Divider()
                LayersPanel().frame(height: 270)
            }
            .frame(width: 300)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .animation(.easeOut(duration: 0.15), value: m.toast)
        .preferredColorScheme(.dark)
        .frame(minWidth: 900, minHeight: 600)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Text("PicEdit").font(.system(size: 13, weight: .bold)).padding(.horizontal, 6)
                Button { m.showNew = true } label: { Label("新規", systemImage: "doc.badge.plus") }.help("新規キャンバス (⌘N)")
                Button { m.openPanel() } label: { Label("画像を追加", systemImage: "photo.badge.plus") }.help("画像を開く / 追加 (⌘O)")
                Button { m.undo() } label: { Label("元に戻す", systemImage: "arrow.uturn.backward") }.disabled(!m.canUndo).help("元に戻す (⌘Z)")
                Button { m.redo() } label: { Label("やり直し", systemImage: "arrow.uturn.forward") }.disabled(!m.canRedo).help("やり直し (⇧⌘Z)")
                QuickExportButtons()
            }
            ToolbarItemGroup {
                Button { m.zoomBy(0.8) } label: { Label("縮小", systemImage: "minus.magnifyingglass") }.help("縮小 (⌘-)")
                Button { m.setZoom(1) } label: { Text("\(Int((m.zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 44) }.help("100%表示 (⌘1)")
                Button { m.zoomBy(1.25) } label: { Label("拡大", systemImage: "plus.magnifyingglass") }.help("拡大 (⌘+)")
                Button { m.fit() } label: { Label("全体", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }.help("全体を表示 (⌘0)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { m.showExport = true } label: { Label("詳細書き出し", systemImage: "square.and.arrow.up") }
                    .disabled(!m.hasDoc).help("画質・倍率を選んで書き出し (⌘E)")
            }
        }
        .navigationTitle("PicEdit")
        .sheet(isPresented: $m.showNew) { NewDocSheet().environmentObject(m) }
        .sheet(isPresented: $m.showResize) { ResizeSheet().environmentObject(m) }
        .sheet(isPresented: $m.showExport) { ExportSheet().environmentObject(m) }
    }
}

struct ToolColumn: View {
    @EnvironmentObject var m: EditorModel
    var body: some View {
        VStack(spacing: 4) {
            ForEach(Tool.allCases) { t in
                Button { m.tool = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol).font(.system(size: 17))
                        Text(t.label).font(.system(size: 10))
                    }
                    .frame(width: 50, height: 46)
                    .foregroundStyle(m.tool == t ? Color.white : Color.secondary)
                    .background(RoundedRectangle(cornerRadius: 7).fill(m.tool == t ? Color.accentColor.opacity(0.85) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(t.label) (\(t.key))")
                .disabled(!m.hasDoc && t != .move)
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .frame(width: 62)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct EmptyState: View {
    @EnvironmentObject var m: EditorModel
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("PicEdit").font(.system(size: 22, weight: .bold))
            Text("画像の切り抜き・トリミング・レイヤー・文字入れができるシンプルな画像エディタ").foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("画像を開く") { m.openPanel() }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("新規キャンバス") { m.showNew = true }.controlSize(.large)
            }
            Text("画像をドラッグ＆ドロップ、または ⌘V で貼り付けもできます").font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .padding(30)
    }
}

/// One-click export buttons shown next to the app name.
struct QuickExportButtons: View {
    @EnvironmentObject var m: EditorModel
    private let formats: [(String, UTType)] = [("JPEG", .jpeg), ("PNG", .png), ("TIFF", .tiff), ("HEIC", .heic)]

    var body: some View {
        ControlGroup {
            ForEach(formats, id: \.0) { name, type in
                Button(name) { m.export(type: type, quality: 0.92, scale: 1, name: m.suggestedName) }
                    .help("\(name) で書き出し（等倍）")
            }
        }
        .disabled(!m.hasDoc)
    }
}
