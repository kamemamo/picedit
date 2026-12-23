import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct PicEditApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // one window per document; `token` says what a newly opened window should load
        WindowGroup(id: "doc", for: UUID.self) { $token in
            DocWindow(token: token)
        }
        .defaultSize(width: 1280, height: 820)
        .windowToolbarStyle(.unified(showsTitle: false)) // the title is drawn in the toolbar, next to the export buttons
        .commands { EditorCommands() }
    }
}

/// A document window with its own editor.
struct DocWindow: View {
    let token: UUID?
    @StateObject private var m = EditorModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .environmentObject(m)
            .focusedSceneObject(m)
            .onAppear { AppState.shared.attach(m, token: token, openWindow: openWindow) }
    }
}

/// Menu commands act on the front window's document.
struct EditorCommands: Commands {
    @FocusedObject private var m: EditorModel?
    @ObservedObject private var app = AppState.shared

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新規キャンバス…") { app.newCanvas(preferred: m) }.keyboardShortcut("n")
            Button("クリップボードから新規") { app.newFromClipboard(preferred: m) }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("開く…") { app.openPanel(preferred: m) }.keyboardShortcut("o")
            Menu("最近使った書類") {
                ForEach(app.recentFiles, id: \.self) { url in
                    Button(url.lastPathComponent) { app.open([url], preferred: m) }
                }
                if !app.recentFiles.isEmpty { Divider() }
                Button("メニューを消去") { app.clearRecent() }.disabled(app.recentFiles.isEmpty)
            }
            Divider()
            Button("画像をレイヤーとして追加…") { m?.addImagePanel() }.keyboardShortcut("o", modifiers: [.command, .shift]).disabled(m == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button("閉じる") {
                if let m { m.closeWindow() } else { NSApp.keyWindow?.performClose(nil) }
            }.keyboardShortcut("w")
            Divider()
            Button("保存") { m?.save() }.keyboardShortcut("s").disabled(m?.hasDoc != true)
            Button("別名で保存…") { m?.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(m?.hasDoc != true)
            Divider()
            Button("書き出し…") { m?.showExport = true }.keyboardShortcut("e").disabled(m?.hasDoc != true)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("元に戻す") { m?.undo() }.keyboardShortcut("z").disabled(m?.canUndo != true)
            Button("やり直し") { m?.redo() }.keyboardShortcut("z", modifiers: [.command, .shift]).disabled(m?.canRedo != true)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("結合してコピー") { m?.copySelection(merged: true) }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(m?.hasDoc != true)
            Button("選択を解除") { m?.deselect() }.keyboardShortcut("d").disabled(m?.selection == nil)
        }
        CommandMenu("レイヤー") {
            Button("レイヤーを複製") { m?.duplicateLayer() }.keyboardShortcut("j").disabled(m?.active == nil)
            Button("前面へ") { m?.moveLayer(1) }.keyboardShortcut("]").disabled(m?.active == nil)
            Button("背面へ") { m?.moveLayer(-1) }.keyboardShortcut("[").disabled(m?.active == nil)
            Divider()
            Button("レイヤーを削除") { m?.deleteLayer() }.disabled(m?.active == nil)
        }
        CommandGroup(after: .toolbar) {
            Button("拡大") { m?.zoomBy(1.25) }.keyboardShortcut("+")
            Button("縮小") { m?.zoomBy(0.8) }.keyboardShortcut("-")
            Button("全体を表示") { m?.fit() }.keyboardShortcut("0")
            Button("100%表示") { m?.setZoom(1) }.keyboardShortcut("1")
            Divider()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // start with one empty window instead of restoring last session's windows
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // images passed on the command line
        let files = CommandLine.arguments.dropFirst()
            .filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
        if !files.isEmpty { MainActor.assumeIsolated { AppState.shared.open(files) } }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { AppState.shared.open(urls) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated { AppState.shared.shouldTerminate() ? .terminateNow : .terminateCancel }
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
                LayersPanel().frame(height: 300)
            }
            .frame(width: 300)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .animation(.easeOut(duration: 0.15), value: m.toast)
        .preferredColorScheme(.dark)
        .frame(minWidth: 900, minHeight: 600)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                HStack(spacing: 4) {
                    Text(m.titleText).font(.system(size: 13, weight: .bold)).lineLimit(1)
                    if m.isEdited { Text("— 編集済み").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
                .padding(.horizontal, 6)
                .help(m.fileURL?.path ?? "まだ保存されていません")
                Button { AppState.shared.newCanvas(preferred: m) } label: { Label("新規", systemImage: "doc.badge.plus") }.help("新規キャンバス (⌘N)")
                Button { AppState.shared.openPanel(preferred: m) } label: { Label("開く", systemImage: "folder") }.help("画像や PicEdit ファイルを新しいウインドウで開く (⌘O)")
                Button { m.addImagePanel() } label: { Label("画像を追加", systemImage: "photo.badge.plus") }.help("画像をレイヤーとして追加 (⇧⌘O)")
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
                // same order as the toolbar: new, then open
                Button { m.showNew = true } label: { Label("新規キャンバス", systemImage: "doc.badge.plus") }
                    .controlSize(.large)
                Button { AppState.shared.newFromClipboard(preferred: m) } label: { Label("クリップボードから", systemImage: "doc.on.clipboard") }
                    .controlSize(.large).help("クリップボードの画像の大きさで新規 (⌥⌘N)")
                Button { AppState.shared.openPanel(preferred: m) } label: { Label("開く", systemImage: "folder") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
            Text("画像や PicEdit ファイルをドラッグ＆ドロップ、または ⌘V で画像を貼り付けもできます").font(.system(size: 11)).foregroundStyle(.secondary)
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
