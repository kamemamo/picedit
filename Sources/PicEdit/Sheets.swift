import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct NewDocSheet: View {
    @EnvironmentObject var m: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var preset = "1920x1080"
    @State private var w = 1920.0
    @State private var h = 1080.0
    @State private var bgKind = "white"
    @State private var custom = Color(.sRGB, red: 0.3, green: 0.64, blue: 1)

    private let presets: [(String, String)] = [
        ("", "カスタム"), ("1920x1080", "フルHD 横 1920×1080"), ("1080x1920", "ストーリー 縦 1080×1920"),
        ("1080x1080", "SNS 正方形 1080×1080"), ("1080x1350", "SNS 縦 1080×1350"), ("1200x630", "OGP / ブログ 1200×630"),
        ("1280x720", "YouTube サムネ 1280×720"), ("2480x3508", "A4 縦 (300dpi)"), ("800x600", "800×600"),
    ]

    /// Size of the picture on the clipboard, when there is one.
    @State private var clip: (w: Int, h: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("新規キャンバス").font(.headline)
            Form {
                Picker("プリセット", selection: $preset) {
                    if let clip { Text("クリップボードの画像 \(String(clip.w))×\(String(clip.h))").tag("clip") }
                    ForEach(presets, id: \.0) { Text($0.1).tag($0.0) }
                }
                    .onChange(of: preset) { _, v in
                        if v == "clip", let clip { w = Double(clip.w); h = Double(clip.h); return }
                        let p = v.split(separator: "x").compactMap { Double($0) }
                        if p.count == 2 { w = p[0]; h = p[1] }
                    }
                TextField("幅 (px)", value: $w, format: .number.grouping(.never))
                TextField("高さ (px)", value: $h, format: .number.grouping(.never))
                Picker("背景", selection: $bgKind) {
                    Text("白").tag("white"); Text("黒").tag("black"); Text("透明").tag("clear"); Text("カスタム").tag("custom")
                }
                if bgKind == "custom" { ColorPicker("カスタム色", selection: $custom, supportsOpacity: false) }
            }
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("作成") { create() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { clip = m.clipboardImage().map { ($0.img.width, $0.img.height) } }
    }

    private func create() {
        guard m.confirmDiscard() else { return }
        let bg: RGBA? = switch bgKind { case "white": .white; case "black": .black; case "clear": nil; default: RGBA(custom) }
        if let bg { m.lastBg = bg }
        m.newDoc(w: Int(clampv(w, 1, 16000)), h: Int(clampv(h, 1, 16000)), bg: bg)
        dismiss()
    }
}

struct ResizeSheet: View {
    @EnvironmentObject var m: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var w = 0.0
    @State private var h = 0.0
    @State private var keep = true
    @State private var scaleContent = true

    var body: some View {
        let ratio = Double(m.docW) / Double(max(1, m.docH))
        VStack(alignment: .leading, spacing: 14) {
            Text("サイズ変更").font(.headline)
            Form {
                TextField("幅 (px)", value: Binding(get: { w }, set: { w = $0; if keep { h = ($0 / ratio).rounded() } }), format: .number.grouping(.never))
                TextField("高さ (px)", value: Binding(get: { h }, set: { h = $0; if keep { w = ($0 * ratio).rounded() } }), format: .number.grouping(.never))
                TextField("倍率 %", value: Binding(get: { (w / Double(max(1, m.docW)) * 100).rounded() },
                                                 set: { w = (Double(m.docW) * $0 / 100).rounded(); h = (Double(m.docH) * $0 / 100).rounded() }),
                          format: .number)
                Toggle("縦横比を固定", isOn: $keep)
                Toggle("内容も拡大・縮小する", isOn: $scaleContent)
            }
            Text("「内容も拡大・縮小する」をオフにすると、画像はそのままでキャンバスの余白だけが中央基準で増減します。")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("適用") {
                    m.resizeDoc(w: Int(clampv(w, 1, 16000)), h: Int(clampv(h, 1, 16000)), scaleContent: scaleContent)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { w = Double(m.docW); h = Double(m.docH) }
    }
}

struct ExportSheet: View {
    @EnvironmentObject var m: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var format = "png"
    @State private var quality = 92.0
    @State private var scale = 1.0

    private var type: UTType {
        switch format { case "jpeg": .jpeg; case "heic": .heic; case "tiff": .tiff; default: .png }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("書き出し").font(.headline)
            Form {
                TextField("ファイル名", text: $name)
                Picker("形式", selection: $format) {
                    Text("PNG (透過あり)").tag("png"); Text("JPEG").tag("jpeg"); Text("HEIC").tag("heic"); Text("TIFF").tag("tiff")
                }
                HStack {
                    Slider(value: $quality, in: 10...100) { Text("画質") }
                    Text("\(Int(quality))").monospacedDigit().frame(width: 30)
                }
                .disabled(format == "png" || format == "tiff")
                Picker("倍率", selection: $scale) {
                    Text("25%").tag(0.25); Text("50%").tag(0.5); Text("100%").tag(1.0); Text("200%").tag(2.0)
                }
            }
            Text("出力サイズ：\(Int((Double(m.docW) * scale).rounded())) × \(Int((Double(m.docH) * scale).rounded())) px")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Button("クリップボードにコピー") { m.copyToClipboard(scale: scale); dismiss() }
                Spacer()
                Button("キャンセル") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("書き出す…") {
                    let n = name.isEmpty ? "image" : name
                    let t = type, q = quality / 100, s = scale
                    dismiss()
                    DispatchQueue.main.async { m.export(type: t, quality: q, scale: s, name: n) }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { name = m.suggestedName }
    }
}
