import SwiftUI
import AppKit

/// App-wide state: the open document windows, recent files, and where an opened file goes.
/// Each window has its own `EditorModel`; opening a file uses an empty window or makes a new one.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    // MARK: recent files

    @Published private(set) var recentFiles: [URL] = (UserDefaults.standard.stringArray(forKey: "recentFiles") ?? [])
        .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }

    func addRecent(_ url: URL) {
        recentFiles.removeAll { $0.standardizedFileURL == url.standardizedFileURL }
        recentFiles.insert(url, at: 0)
        recentFiles = Array(recentFiles.prefix(10))
        UserDefaults.standard.set(recentFiles.map(\.path), forKey: "recentFiles")
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    func clearRecent() {
        recentFiles = []
        UserDefaults.standard.removeObject(forKey: "recentFiles")
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    // MARK: windows

    /// What a newly opened window should do first.
    enum Request { case open(URL), newCanvas }

    private var pending: [UUID: Request] = [:]
    /// Files asked for before any window was ready (launch from Finder / command line).
    private var queued: [URL] = []
    private var openWindowAction: OpenWindowAction?
    private let models = NSHashTable<EditorModel>.weakObjects()

    private var liveModels: [EditorModel] { models.allObjects.filter { !$0.closeConfirmed } }

    /// The model of the frontmost document window.
    var focused: EditorModel? {
        let live = liveModels
        return live.first { $0.window?.isKeyWindow == true } ?? live.first { $0.window?.isMainWindow == true }
    }

    /// Called when a window appears. `token` names the request it was opened for.
    func attach(_ m: EditorModel, token: UUID?, openWindow: OpenWindowAction) {
        openWindowAction = openWindow
        guard !models.contains(m) else { return }
        // SwiftUI's own default window (no token) is not needed when files already opened other windows
        if token == nil, queued.isEmpty, liveModels.contains(where: { $0.hasDoc }) {
            DispatchQueue.main.async { m.closeConfirmed = true; m.window?.close() }
            return
        }
        let previous = focused ?? liveModels.last
        models.add(m)
        if token != nil, let prev = previous?.window {
            // offset new windows from the one they were opened from, like other Mac apps
            DispatchQueue.main.async {
                guard let w = m.window else { return }
                let p = prev.frame
                w.setFrameTopLeftPoint(NSPoint(x: p.minX + 24, y: p.maxY - 24))
            }
        }
        if let token, let r = pending.removeValue(forKey: token) {
            switch r {
            case .open(let url): m.openFile(url)
            case .newCanvas: m.showNew = true
            }
        }
        if !queued.isEmpty {
            let urls = queued; queued = []
            open(urls, preferred: m)
        }
    }

    /// Opens files: a .picedit that is already open comes to the front; everything else
    /// goes into `preferred` (or the front window) while it is empty, otherwise into a new window.
    func open(_ urls: [URL], preferred: EditorModel? = nil) {
        guard openWindowAction != nil else { queued += urls; return }
        for url in urls {
            if let m = liveModels.first(where: { $0.fileURL?.standardizedFileURL == url.standardizedFileURL }) {
                m.window?.makeKeyAndOrderFront(nil)
                continue
            }
            if let m = ([preferred, focused].compactMap({ $0 }) + liveModels).first(where: { !$0.hasDoc && !$0.closeConfirmed }) {
                m.openFile(url)
            } else {
                newWindow(.open(url))
            }
        }
    }

    func openPanel(preferred: EditorModel? = nil) {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.picEdit, .image]
        p.allowsMultipleSelection = true
        p.message = "PicEdit ファイルか画像を選んでください（それぞれ新しいウインドウで開きます）"
        if p.runModal() == .OK { open(p.urls, preferred: preferred) }
    }

    /// New canvas: in this window while it is empty, otherwise in a new window.
    func newCanvas(preferred: EditorModel? = nil) {
        if let m = preferred ?? focused, !m.hasDoc { m.showNew = true } else { newWindow(.newCanvas) }
    }

    private func newWindow(_ r: Request) {
        let id = UUID()
        pending[id] = r
        openWindowAction?(id: "doc", value: id)
    }

    /// Before quitting: ask about every window with unsaved changes.
    func shouldTerminate() -> Bool {
        for m in liveModels where m.hasDoc && m.isEdited {
            m.window?.makeKeyAndOrderFront(nil)
            guard m.confirmDiscard() else { return false }
            m.closeConfirmed = true
        }
        return true
    }
}
