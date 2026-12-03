import SwiftUI
import AppKit

// MARK: building blocks

struct PanelSection<C: View>: View {
    let title: String
    @State private var open: Bool
    let content: C

    init(_ title: String, open: Bool = true, @ViewBuilder content: () -> C) {
        self.title = title
        _open = State(initialValue: open)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.12)) { open.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(title).font(.system(size: 12, weight: .semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open { content }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        Divider()
    }
}

struct Row<C: View>: View {
    let label: String
    let content: C
    init(_ label: String, @ViewBuilder content: () -> C) { self.label = label; self.content = content() }
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            content
        }
    }
}

struct SliderRow: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1

    init(_ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, step: Double = 1) {
        self.label = label; _value = value; self.range = range; self.step = step
    }

    var body: some View {
        let stepped = Binding<Double>(get: { value }, set: { value = clampv(($0 / step).rounded() * step, range.lowerBound, range.upperBound) })
        Row(label) {
            Slider(value: stepped, in: range).controlSize(.small)
            TextField("", value: stepped, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 52)
        }
    }
}

struct NumField: View {
    let label: String
    @Binding var value: Double
    init(_ label: String, _ value: Binding<Double>) { self.label = label; _value = value }
    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
            TextField("", value: $value, format: .number.precision(.fractionLength(0...1)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
        }
    }
}

struct ButtonGrid: View {
    let items: [(String, () -> Void)]
    var disabled = false
    var columns = 2
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                Button { items[i].1() } label: { Text(items[i].0).frame(maxWidth: .infinity) }
                    .controlSize(.small)
            }
        }
        .disabled(disabled)
    }
}

struct WideButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    init(_ title: String, prominent: Bool = false, action: @escaping () -> Void) { self.title = title; self.prominent = prominent; self.action = action }
    var body: some View {
        if prominent {
            Button(action: action) { Text(title).frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent)
        } else {
            Button(action: action) { Text(title).frame(maxWidth: .infinity) }
        }
    }
}

struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
    }
}

// MARK: properties panel

struct PropsPanel: View {
    @EnvironmentObject var m: EditorModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !m.hasDoc {
                    Hint("画像を開くか、新規キャンバスを作成してください。")
                } else if m.tool == .crop {
                    CropSection()
                } else if m.tool == .select {
                    SelectSection()
                } else if m.tool == .mask {
                    MaskSection()
                } else if m.tool == .perspective {
                    PerspectiveSection()
                } else if let a = m.active {
                    LayerSections(kind: a.kind).id(a.id)
                } else {
                    Hint("キャンバス上のレイヤーをクリックすると、位置・サイズ・色調などを編集できます。")
                }
                if m.hasDoc {
                    let open = m.active == nil && m.tool != .crop && m.tool != .select && m.tool != .mask && m.tool != .perspective
                    CanvasSection(open: open).id(open)
                }
            }
        }
    }
}

struct PerspectiveSection: View {
    @EnvironmentObject var m: EditorModel
    private let sizes: [(String, String)] = [
        ("auto", "自動（四隅の形から）"), ("1024", "正方形 1024"), ("2048", "正方形 2048"), ("4096", "正方形 4096"), ("custom", "幅と高さを指定"),
    ]

    var body: some View {
        if let a = m.perspLayer {
            PanelSection("1. レンズのゆがみ") {
                SliderRow("ゆがみ", m.lb(\.lens), -100...100)
                HStack {
                    Text("＋ たる型を直す ／ − 糸巻き型を直す").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("リセット") { m.lb(\.lens).wrappedValue = 0 }.controlSize(.small).disabled(a.lens == 0)
                }
                Toggle("まっすぐなグリッドを表示", isOn: $m.showLensGrid).controlSize(.small)
                Text("建物の縦線・横線がグリッドと平行になるように合わせます。").font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PanelSection("2. パース補正") {
                Picker("", selection: $m.perspMode) {
                    Text("4点").tag("points"); Text("ガイド線").tag("guides"); Text("四隅").tag("corners")
                }
                .pickerStyle(.segmented).labelsHidden()
                switch m.perspMode {
                case "points": pointControls
                case "guides": guideControls
                default: cornerControls
                }
            }
        } else {
            Hint("パース補正する画像レイヤーを選択してください（キャンバス上の画像をクリック）。")
        }
    }

    @ViewBuilder private var pointControls: some View {
        Text("壁や窓など、正面から見ると長方形の所の四隅を 1 つずつクリックします。その四角が直角の長方形になるように、写真全体を補正します。点はドラッグで動かせ、ドラッグ中は拡大鏡が出ます。")
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Text(m.pointsSummary).font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        if m.perspPoints.count == 4 { warpPreview }
        Toggle("キャンバスを結果に合わせる", isOn: $m.perspFitCanvas).controlSize(.small)
        HStack {
            Button("最後の点を消す (Delete)") { if !m.perspPoints.isEmpty { m.perspPoints.removeLast() } }.controlSize(.small).disabled(m.perspPoints.isEmpty)
            Button("全部消す (Esc)") { m.perspPoints = [] }.controlSize(.small).disabled(m.perspPoints.isEmpty)
            Spacer()
        }
        WideButton("補正を適用 (Return)", prominent: true) { m.applyGuides() }.disabled(m.perspPoints.count < 4)
    }

    /// Preview of the correction for the guide-line and four-point modes.
    @ViewBuilder private var warpPreview: some View {
        if let p = m.guidePreview(box: CGSize(width: 536, height: 440)) {
            preview(p)
            if let w = m.guideWarp() {
                Text("仕上がりサイズ：\(Int(w.size.width)) × \(Int(w.size.height)) px（外側の透明な部分はあとで切り抜けます）")
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if w.crop != nil {
                    Text("補正すると引き伸ばされすぎる部分（遠くの空など）は切り落とします。")
                        .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else {
            Text("この形では補正できません。点や線の位置を見直してください。").font(.system(size: 11)).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var guideControls: some View {
        Text("建物の柱や壁の端など、本当は平行な所をなぞるように線を引きます。同じ向きの線を 2 本引くと、その 2 本が平行になります（縦 2 本・横 2 本まで）。「垂直・水平にする」では、平行にしたうえで縦線を垂直、横線を水平にそろえます。線の端はドラッグで調整できます。")
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Picker("", selection: $m.guidesParallelOnly) {
            Text("平行にする").tag(true); Text("垂直・水平にする").tag(false)
        }
        .pickerStyle(.segmented).labelsHidden()
        Text(m.guideSummary).font(.system(size: 11, weight: .medium)).fixedSize(horizontal: false, vertical: true)
        if !m.guides.isEmpty {
            if let p = m.guidePreview(box: CGSize(width: 536, height: 440)) {
                preview(p)
                if let w = m.guideWarp() {
                    Text("仕上がりサイズ：\(Int(w.size.width)) × \(Int(w.size.height)) px（外側の透明な部分はあとで切り抜けます）")
                        .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    if w.crop != nil {
                        Text("線が写真の近くで交わるので、交わる点に近い部分（引き伸ばされすぎる所）は切り落とします。")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("この線では補正できません。線どうしが写真の中で交わるほど傾いているか、縦と横の線がほぼ同じ向きです。線の位置や向きを見直してください。").font(.system(size: 11)).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Toggle("キャンバスを結果に合わせる", isOn: $m.perspFitCanvas).controlSize(.small)
        HStack {
            Button("最後の線を消す (Delete)") { if !m.guides.isEmpty { m.guides.removeLast() } }.controlSize(.small).disabled(m.guides.isEmpty)
            Button("全部消す (Esc)") { m.guides = [] }.controlSize(.small).disabled(m.guides.isEmpty)
            Spacer()
        }
        WideButton("補正を適用 (Return)", prominent: true) { m.applyGuides() }.disabled(m.guides.isEmpty)
    }

    private func preview(_ p: CGImage) -> some View {
        Image(decorative: p, scale: 2)
            .resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            .background(CheckerBackground())
            .overlay(Rectangle().stroke(Color.white.opacity(0.25), lineWidth: 0.5))
            .frame(maxWidth: .infinity, maxHeight: 220)
            .help("補正後のプレビュー")
    }

    @ViewBuilder private var cornerControls: some View {
        Text("写真の四隅の丸いハンドルをドラッグすると、その角が引っ張られて写真も一緒に変形します（外へ引けば広がります）。建物の縦の線がまっすぐになるように、上の角を外へ広げるなどして合わせます。囲みの中をドラッグすると全体が動きます。")
            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Toggle("キャンバスを結果に合わせる", isOn: $m.perspFitCanvas).controlSize(.small)
        HStack {
            Button("元の形に戻す (Esc)") { m.resetPersp() }.controlSize(.small)
            Spacer()
        }
        WideButton("変形を適用 (Return)", prominent: true) { m.applyDistort() }
    }
}

struct SelectSection: View {
    @EnvironmentObject var m: EditorModel

    var body: some View {
        PanelSection("範囲選択") {
            Picker("", selection: $m.selectShape) {
                ForEach(SelectShape.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if let s = m.selection {
                Text("選択範囲：\(Int(s.rect.minX.rounded())), \(Int(s.rect.minY.rounded()))  ·  \(Int(s.rect.width.rounded())) × \(Int(s.rect.height.rounded())) px")
                    .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            } else {
                Text("キャンバス上をドラッグして範囲を選びます（⇧ で正方形・正円）。範囲の中をドラッグすると動かせます。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ButtonGrid(items: [("すべてを選択 ⌘A", { m.selectAllCanvas() }), ("選択を解除 ⌘D", { m.deselect() })])
            Text("選択中のレイヤー：\(m.active?.name ?? "なし")").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
            ButtonGrid(items: [
                ("コピー ⌘C", { m.copySelection() }),
                ("切り取り ⌘X", { m.cutSelection() }),
            ]).disabled(m.active == nil)
            ButtonGrid(items: [
                ("結合してコピー ⇧⌘C", { m.copySelection(merged: true) }),
                ("貼り付け ⌘V", { m.pasteFromClipboard() }),
            ])
            WideButton("範囲内を消去（Delete）") { m.eraseSelection() }.disabled(m.selection == nil || m.active == nil)
            Text("範囲がないときは、コピー・切り取りはレイヤー全体が対象です。貼り付けは新しいレイヤーになり、PicEdit でコピーしたものは元の位置に置かれます。")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MaskSection: View {
    @EnvironmentObject var m: EditorModel

    private func note(_ s: String) -> some View {
        Text(s).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var modeNote: String {
        switch m.pickMode {
        case .pick: "写真の中の人をクリックすると、その人の形で選びます。何人でも続けて選べます。"
        case .rect: "ドラッグで囲んだ四角を選びます。看板や表札、画面などに。"
        case .color: "クリックした所と同じ色の所を選びます。空や壁、服など。選びすぎたり足りなかったりしたら「似ている幅」を動かすと、最後に選んだ所が選び直されます。"
        case .add: "なぞった所を足します。選びもれた髪や手、持ち物などに。"
        case .erase: "なぞった所を外します。人と一緒に選ばれた机や隣の人などに。"
        }
    }

    var body: some View {
        let cands = m.maskCandidates
        let on = cands.filter(\.on).count
        let hasText = cands.contains { $0.kind == .text }
        let usesFill = m.maskStyle == .fill || (hasText && m.textMaskStyle == .fill)
        let usesCoarse = m.maskStyle != .fill || (hasText && m.textMaskStyle != .fill)

        PanelSection("① 隠すものを選ぶ") {
            Picker("", selection: $m.pickMode) {
                ForEach(PickMode.allCases) { Label($0.label, systemImage: $0.symbol).help($0.help).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            Text(m.pickMode.help).font(.system(size: 12, weight: .medium))
            if m.pickMode == .pick {
                Row("選ぶ形") {
                    Picker("", selection: $m.pickShape) { ForEach(PickShape.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                }
            } else if m.pickMode == .color {
                SliderRow("似ている幅", $m.colorTolerance, 0...100)
                Row("選ぶ所") {
                    Picker("", selection: $m.colorContiguous) {
                        Text("つながった所").tag(true)
                        Text("写真全体").tag(false)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            } else if m.pickMode.isBrush {
                SliderRow("ブラシ", $m.brushSize, 4...300)
            }
            note(modeNote)
            WideButton("写真の中の文字を探す") { m.findText() }.disabled(m.maskDetecting)
            if m.maskDetecting {
                HStack(spacing: 6) { ProgressView().controlSize(.small); note("探しています…") }
            }
        }

        PanelSection("② 選んだもの") {
            if cands.isEmpty {
                note("まだ何も選んでいません。①の方法で、隠したい人や場所を選んでください。")
            } else {
                let kinds: [(MaskCandidate.Kind, String)] = [(.person, "人"), (.area, "四角"), (.color, "色"), (.text, "文字")]
                let parts = kinds.compactMap { k, name -> String? in
                    let n = cands.filter { $0.kind == k && !$0.brush }.count
                    return n > 0 ? "\(name) \(n)" : nil
                }
                Text(parts.isEmpty ? "ブラシで塗った所" : parts.joined(separator: "・") + " か所")
                    .font(.system(size: 12, weight: .medium))
                note("赤い所を隠します。選んだものをもう一度クリックすると、隠す・隠さないが切り替わります（点線は隠さない）。")
                ButtonGrid(items: [("すべて選ぶ", { m.setAllCandidates(true) }), ("すべて外す", { m.setAllCandidates(false) })])
            }
            HStack(spacing: 6) {
                Button("ひとつ戻す") { m.undoCandidates() }.disabled(m.candidateUndo.isEmpty)
                Button("選び直す（全部消す）") { m.clearCandidates() }.disabled(cands.isEmpty)
            }
            .controlSize(.small)
        }

        PanelSection("③ 隠し方") {
            Row(hasText ? "文字以外" : "隠し方") {
                Picker("", selection: $m.maskStyle) { ForEach(MaskStyle.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden()
            }
            if hasText {
                Row("文字") {
                    Picker("", selection: $m.textMaskStyle) { ForEach(MaskStyle.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                }
            }
            if usesFill {
                Row("塗りの色") { ColorPicker("", selection: Binding(get: { m.maskColor.color }, set: { m.maskColor = RGBA($0) }), supportsOpacity: false).labelsHidden(); Spacer() }
            }
            if usesCoarse {
                Row("粗さ") {
                    Picker("", selection: $m.maskCoarse) { ForEach(MaskCoarse.allCases) { Text($0.label).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden()
                }
            }
            if hasText { note("文字はモザイクやぼかしだと読み取られることがあるので、塗りつぶしがおすすめです。") }
        }

        PanelSection("④ 隠す") {
            WideButton(on > 0 ? "選んだ \(on) か所を隠す" : "選んだ所を隠す", prominent: true) { m.maskCandidatesNow() }
                .disabled(on == 0)
            if m.selection != nil {
                WideButton("範囲選択の中を隠す") { m.maskSelection() }
            }
            note("隠した所は画像そのものが書き換わり、書き出した画像や保存したファイルから元に戻すことはできません（⌘Z で取り消すことはできます）。下に重なった画像レイヤーも一緒に隠します。")
            note("人や文字はこの Mac の中で探します。画像がどこかに送られることはありません。見落としもあるので、最後は目で確かめてください。")
        }
    }
}

struct CropSection: View {
    @EnvironmentObject var m: EditorModel
    private let aspects: [(String, String)] = [
        ("0", "自由"), ("1", "1:1 (正方形)"), ("1.333333", "4:3"), ("0.75", "3:4"), ("1.5", "3:2"), ("0.666667", "2:3"),
        ("1.777778", "16:9"), ("0.5625", "9:16"), ("1.91", "1.91:1 (OGP)"), ("orig", "元の比率"),
    ]

    func field(_ k: Int) -> Binding<Double> {
        Binding(get: {
            guard let r = m.cropInt else { return 0 }
            return [r.minX, r.minY, r.width, r.height][k]
        }, set: { m.setCropField(k, $0) })
    }

    var body: some View {
        PanelSection("切り抜き・トリミング") {
            Row("縦横比") {
                Picker("", selection: Binding(get: { m.cropAspect }, set: { m.setAspect($0) })) {
                    ForEach(aspects, id: \.0) { Text($0.1).tag($0.0) }
                }.labelsHidden()
            }
            if m.crop != nil {
                Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow { NumField("X", field(0)); NumField("Y", field(1)) }
                    GridRow { NumField("幅", field(2)); NumField("高", field(3)) }
                }
            } else {
                Text("キャンバス上をドラッグして範囲を選択してください。").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack {
                Button("全体を選択") { m.selectAll() }.controlSize(.small)
                Button("選択を解除") { m.crop = nil }.controlSize(.small).disabled(m.crop == nil)
            }
            Text("キャンバス全体").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
            WideButton("✂︎ キャンバスをトリミング (Return)", prominent: true) { m.cropCanvas() }.disabled(m.crop == nil)
            Toggle("はみ出した画像を残す", isOn: $m.cropKeepsOutside).controlSize(.small)
                .help("オフ：トリミングすると、キャンバスの外に出た画像の部分は捨てます。オン：あとで動かせるように残します。")
            WideButton("透明部分をトリミング") { m.trimTransparentCanvas() }.disabled(!m.hasDoc)
                .help("レイヤーが何もない周りの部分を切り落とします（背景色は無視）")
            Text("選択中のレイヤー：\(m.active?.name ?? "なし")").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
            VStack(spacing: 6) {
                WideButton("レイヤーを範囲でトリミング") { m.trimLayer() }
                WideButton("範囲をコピー → 新規レイヤー") { m.cutToNewLayer(remove: false) }
                WideButton("範囲を切り取り → 新規レイヤー") { m.cutToNewLayer(remove: true) }
                WideButton("範囲内を消去") { m.eraseInCrop() }
            }
            .disabled(m.crop == nil || m.active == nil)
            WideButton("レイヤーの透明部分をトリミング") { m.trimTransparentLayer() }.disabled(!m.activeIsImage)
                .help("選択中のレイヤーの周りの透明な部分を切り落とします（位置はそのまま）")
        }
    }
}

struct LayerSections: View {
    @EnvironmentObject var m: EditorModel
    let kind: LayerKind

    var body: some View {
        PanelSection("レイヤー") {
            Row("名前") { TextField("", text: m.nameBinding).textFieldStyle(.roundedBorder) }
            SliderRow("不透明度", m.lb(\.opacity).scaled(100), 0...100)
            Row("描画モード") {
                Picker("", selection: m.lb(\.blend)) { ForEach(Blend.allCases) { Text($0.label).tag($0) } }.labelsHidden()
            }
        }
        if kind == .text { TextSection() }
        TransformSection()
        if kind == .image { GradeSection(); ToneSection() }
    }
}

struct TextSection: View {
    @EnvironmentObject var m: EditorModel
    @FocusState private var focused: Bool

    var body: some View {
        PanelSection("テキスト") {
            TextEditor(text: m.textBinding)
                .font(.system(size: 13))
                .focused($focused)
                .scrollContentBackground(.hidden)
                .padding(4)
                .frame(height: 72)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(focused ? Color.accentColor : Color(nsColor: .separatorColor)))
            Row("フォント") {
                Picker("", selection: m.lb(\.fontFamily)) {
                    ForEach(Fonts.favorites, id: \.self) { Text($0).tag($0) }
                    Divider()
                    ForEach(Fonts.others, id: \.self) { Text($0).tag($0) }
                }.labelsHidden()
            }
            SliderRow("サイズ", m.lb(\.size), 6...600)
            Row("文字色") { ColorPicker("", selection: m.lb(\.color).color, supportsOpacity: false).labelsHidden(); Spacer() }
            Row("スタイル") {
                Toggle(isOn: m.lb(\.bold)) { Text("B").bold() }.toggleStyle(.button)
                Toggle(isOn: m.lb(\.italic)) { Text("I").italic() }.toggleStyle(.button)
                Picker("", selection: m.lb(\.align)) {
                    if m.active?.vertical == true {
                        Image(systemName: "align.vertical.top").tag(TextAlign.left).help("上揃え")
                        Image(systemName: "align.vertical.center").tag(TextAlign.center).help("中央揃え")
                        Image(systemName: "align.vertical.bottom").tag(TextAlign.right).help("下揃え")
                    } else {
                        Image(systemName: "text.alignleft").tag(TextAlign.left).help("左揃え")
                        Image(systemName: "text.aligncenter").tag(TextAlign.center).help("中央揃え")
                        Image(systemName: "text.alignright").tag(TextAlign.right).help("右揃え")
                    }
                }.pickerStyle(.segmented).labelsHidden()
            }
            Row("方向") {
                Picker("", selection: m.lb(\.vertical)) {
                    Text("横書き").tag(false)
                    Text("縦書き").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            SliderRow(m.active?.vertical == true ? "列の間隔" : "行間", m.lb(\.lineHeight), 0.7...3, step: 0.05)
            SliderRow("字間", m.lb(\.letter), -20...100)
            Row("フチ色") { ColorPicker("", selection: m.lb(\.strokeColor).color, supportsOpacity: false).labelsHidden(); Spacer() }
            SliderRow("フチ太さ", m.lb(\.strokeW), 0...60)
            Row("影") { Toggle("", isOn: m.lb(\.shadow)).labelsHidden(); Spacer() }
            Row("背景") {
                Toggle("", isOn: m.lb(\.bgOn)).labelsHidden()
                ColorPicker("", selection: m.lb(\.bgColor).color, supportsOpacity: true).labelsHidden()
                Spacer()
            }
            Button("画像化 (ラスタライズ)") { m.rasterizeActive() }.controlSize(.small)
        }
        .onAppear { if m.wantsTextFocus { focus() } }
        .onChange(of: m.wantsTextFocus) { _, v in if v { focus() } }
    }

    private func focus() {
        m.wantsTextFocus = false
        DispatchQueue.main.async {
            focused = true
            DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
        }
    }
}

struct TransformSection: View {
    @EnvironmentObject var m: EditorModel

    private func fitLayer(cover: Bool) {
        m.mutateActive(now: true) { l in
            let s = m.R.size(l)
            l.rot = 0
            let sx = Double(m.docW) / s.width, sy = Double(m.docH) / s.height
            l.scale = cover ? max(sx, sy) : min(sx, sy); l.stretch = 1
            l.cx = Double(m.docW) / 2; l.cy = Double(m.docH) / 2
        }
    }

    var body: some View {
        PanelSection("変形") {
            Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow { NumField("X", m.posBinding(0)); NumField("Y", m.posBinding(1)) }
                GridRow {
                    NumField("拡大 %", Binding(get: { (m.active?.scale ?? 1) * 100 }, set: { v in m.mutateActive { $0.scale = max(0.005, v / 100) } }))
                    NumField("回転 °", Binding(get: { m.active?.rot ?? 0 }, set: { v in m.mutateActive { $0.rot = normDeg(v) } }))
                }
            }
            if m.active != nil {
                Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow { NumField("幅 px", sizeBinding(0)); NumField("高さ px", sizeBinding(1)) }
                }
                HStack {
                    Toggle("縦横比を固定", isOn: $m.lockAspect).controlSize(.small)
                    Spacer()
                    Button("比率を元に戻す") { m.mutateActive(now: true) { $0.scale *= ($0.stretch).squareRoot(); $0.stretch = 1 } }
                        .controlSize(.small).disabled((m.active?.stretch ?? 1) == 1)
                }
                Text("辺の真ん中の四角をドラッグすると、幅だけ・高さだけを変えられます。").font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ButtonGrid(items: [
                ("⟲ 90°", { m.mutateActive(now: true) { $0.rot = normDeg($0.rot - 90) } }),
                ("⟳ 90°", { m.mutateActive(now: true) { $0.rot = normDeg($0.rot + 90) } }),
                ("⇋ 左右反転", { m.mutateActive(now: true) { $0.flipX.toggle() } }),
                ("⇵ 上下反転", { m.mutateActive(now: true) { $0.flipY.toggle() } }),
                ("中央に配置", { m.mutateActive(now: true) { $0.cx = Double(m.docW) / 2; $0.cy = Double(m.docH) / 2 } }),
                ("全体に収める", { fitLayer(cover: false) }),
                ("全面を覆う", { fitLayer(cover: true) }),
                ("リセット", { m.mutateActive(now: true) { $0.scale = 1; $0.stretch = 1; $0.rot = 0; $0.flipX = false; $0.flipY = false } }),
            ])
        }
    }

    /// Displayed width (0) or height (1) in pixels; with the ratio unlocked only that side changes.
    private func sizeBinding(_ axis: Int) -> Binding<Double> {
        Binding(get: {
            guard let a = m.active else { return 0 }
            let s = m.R.size(a)
            return (axis == 0 ? s.width * a.scale : s.height * a.scaleY).rounded()
        }, set: { v in
            guard v >= 1 else { return }
            m.mutateActive { l in
                let s = m.R.size(l)
                if axis == 0 {
                    let h = s.height * l.scaleY
                    l.scale = v / s.width
                    if !m.lockAspect { l.stretch = h / (s.height * l.scale) }
                } else if m.lockAspect {
                    l.scale = v / (s.height * l.stretch)
                } else {
                    l.stretch = v / (s.height * l.scale)
                }
            }
        })
    }
}

struct CanvasSection: View {
    @EnvironmentObject var m: EditorModel
    let open: Bool

    var body: some View {
        PanelSection("キャンバス", open: open) {
            Text("サイズ：\(m.docW) × \(m.docH) px").font(.system(size: 11)).foregroundStyle(.secondary)
            Row("背景透明") {
                Toggle("", isOn: Binding(get: { m.bg == nil }, set: { m.bg = $0 ? nil : m.lastBg; m.commit() })).labelsHidden()
                Spacer()
            }
            Row("背景色") {
                ColorPicker("", selection: Binding(get: { (m.bg ?? m.lastBg).color },
                                                   set: { m.bg = RGBA($0); m.lastBg = RGBA($0); m.scheduleCommit() }),
                            supportsOpacity: false).labelsHidden()
                Spacer()
            }
            ButtonGrid(items: [
                ("サイズ変更…", { m.showResize = true }),
                ("⟲ 90° 回転", { m.rotateDoc(-1) }),
                ("⟳ 90° 回転", { m.rotateDoc(1) }),
                ("⇋ 左右反転", { m.flipDoc(horizontal: true) }),
                ("⇵ 上下反転", { m.flipDoc(horizontal: false) }),
            ])
        }
    }
}

// MARK: layers

struct LayersPanel: View {
    @EnvironmentObject var m: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("レイヤー").font(.system(size: 12, weight: .semibold))
                Spacer()
                if m.hasDoc { Text("\(m.layers.count) 枚").font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)

            // opacity of the selected layer, always at hand whatever tool is chosen
            if m.active != nil {
                SliderRow("不透明度", m.lb(\.opacity).scaled(100), 0...100)
                    .padding(.horizontal, 12).padding(.bottom, 6)
            }

            if m.hasDoc && m.layers.isEmpty {
                Text("レイヤーはまだありません。画像を追加するか、文字ツールで作成できます。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 12)
                Spacer()
            } else {
                List(selection: Binding<Int?>(get: { m.activeId }, set: { m.setActive($0) })) {
                    ForEach(m.layers.reversed()) { l in
                        LayerRow(layer: l).tag(l.id as Int?)
                    }
                    .onMove { m.moveDisplayed(from: $0, to: $1) }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            Divider()
            HStack(spacing: 6) {
                let i = m.activeIndex
                Button { m.moveLayer(1) } label: { Image(systemName: "chevron.up").frame(maxWidth: .infinity) }
                    .disabled(i == nil || i == m.layers.count - 1).help("上へ")
                Button { m.moveLayer(-1) } label: { Image(systemName: "chevron.down").frame(maxWidth: .infinity) }
                    .disabled(i == nil || i == 0).help("下へ")
                Button { m.duplicateLayer() } label: { Image(systemName: "plus.square.on.square").frame(maxWidth: .infinity) }
                    .disabled(i == nil).help("複製 (⌘J)")
                Button { m.deleteLayer() } label: { Image(systemName: "trash").frame(maxWidth: .infinity) }
                    .disabled(i == nil).help("削除 (Delete)")
            }
            .controlSize(.regular)
            .padding(8)
        }
    }
}

struct LayerRow: View {
    @EnvironmentObject var m: EditorModel
    let layer: Layer
    /// Opacity when a horizontal drag on the thumbnail began.
    @State private var dragStart: Double?

    var body: some View {
        HStack(spacing: 8) {
            Button { m.toggleVisible(layer.id) } label: {
                Image(systemName: layer.visible ? "eye" : "eye.slash")
                    .foregroundStyle(layer.visible ? .primary : .secondary)
                    .frame(width: 20)
            }
            .buttonStyle(.plain)
            .help("表示 / 非表示")
            Image(decorative: m.R.thumb(layer, docW: m.docW, docH: m.docH), scale: 2)
                .resizable().aspectRatio(contentMode: .fit)
                .opacity(layer.opacity)   // a faint layer looks faint over the checkerboard
                .background(CheckerBackground())
                .overlay(Rectangle().stroke(Color.white.opacity(0.18), lineWidth: 0.5))
                .frame(width: 44, height: 32)
                .opacity(layer.visible ? 1 : 0.45)
                .overlay {
                    if dragStart != nil {
                        Text("\(Int((layer.opacity * 100).rounded()))%")
                            .font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                .contentShape(Rectangle())
                .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
                // drag left / right on the thumbnail to change the layer's opacity (150 pt = 100 %)
                .gesture(DragGesture(minimumDistance: 2)
                    .onChanged { g in
                        if dragStart == nil { dragStart = layer.opacity; m.setActive(layer.id) }
                        let v = clampv((dragStart ?? 1) + Double(g.translation.width) / 150, 0, 1)
                        m.mutate(layer.id) { $0.opacity = (v * 100).rounded() / 100 }
                        m.scheduleCommit()
                    }
                    .onEnded { _ in dragStart = nil })
                .help("左右にドラッグで不透明度を変更")
            VStack(alignment: .leading, spacing: 1) {
                Text(layer.name).lineLimit(1).truncationMode(.tail)
                Text(layer.opacity < 1 ? "\(layer.kindLabel)・不透明度 \(Int((layer.opacity * 100).rounded()))%" : layer.kindLabel)
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            .opacity(layer.visible ? 1 : 0.45)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        // band behind the row: lighter up to the layer's opacity, darker after it
        .background(alignment: .leading) {
            GeometryReader { g in
                HStack(spacing: 0) {
                    Rectangle().fill(Color.white.opacity(0.10)).frame(width: g.size.width * layer.opacity)
                    Rectangle().fill(Color.black.opacity(0.18))
                }
            }
            .padding(.horizontal, -10).padding(.vertical, -3)
            .allowsHitTesting(false)
        }
    }
}

/// Light/grey checkerboard used to show transparent pixels.
struct CheckerBackground: View {
    var cell: CGFloat = 4
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var y: CGFloat = 0, row = 0
            while y < size.height {
                var x: CGFloat = row % 2 == 0 ? 0 : cell
                while x < size.width {
                    ctx.fill(Path(CGRect(x: x, y: y, width: cell, height: cell)), with: .color(Color(white: 0.8)))
                    x += cell * 2
                }
                y += cell; row += 1
            }
        }
    }
}

// MARK: RawLab color

struct GradeSection: View {
    @EnvironmentObject var m: EditorModel
    @State private var range: ColorRange = .red

    private var lookBinding: Binding<String?> {
        Binding(get: { m.active?.grade.lookID }, set: { id in
            let name = m.looks.first { $0.id == id }?.name
            m.mutateActive(now: true) { $0.grade.lookID = id; $0.grade.lookName = name }
        })
    }

    private func hsl(_ kp: WritableKeyPath<HSLValue, Double>) -> Binding<Double> {
        let r = range
        return Binding(get: { m.active?.grade.hsl[r][keyPath: kp] ?? 0 },
                       set: { v in m.mutateActive { $0.grade.hsl[r][keyPath: kp] = v } })
    }

    private func swatch(_ r: ColorRange) -> Color { Color(.sRGB, red: r.swatch.r, green: r.swatch.g, blue: r.swatch.b) }

    var body: some View {
        PanelSection("カラー（RawLab）") {
            if let f = m.active?.filters, !f.isIdentity {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text("以前の「色調補正・フィルター」の設定がかかっています").font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                    Button("外す") { m.mutateActive(now: true) { $0.filters = Filters() } }.controlSize(.small)
                }
            }
            Row("ルック") {
                Picker("", selection: lookBinding) {
                    Text("なし").tag(String?.none)
                    if let id = m.active?.grade.lookID, !m.looks.contains(where: { $0.id == id }) {
                        Text(m.active?.grade.lookName ?? "見つからないルック").tag(String?.some(id))
                    }
                    ForEach(m.looks) { Text($0.name).tag(String?.some($0.id)) }
                }
                .labelsHidden()
                Button { m.refreshLooks() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("RawLab のルックを読み直す")
            }
            if let id = m.active?.grade.lookID {
                HStack(spacing: 8) {
                    if let t = LookLibrary.thumbnail(id) {
                        Image(decorative: t, scale: 2).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: 48, height: 32).clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("見本：\(m.active?.grade.lookName ?? "")").font(.system(size: 11)).lineLimit(1)
                        if !LookLibrary.exists(id) {
                            Text("このルックが RawLab のライブラリに見つかりません").font(.system(size: 10.5)).foregroundStyle(.orange)
                        }
                    }
                }
                SliderRow("強さ %", m.lb(\.grade.lookStrength), 0...100)
            } else if m.looks.isEmpty {
                Text("RawLab で作ったルック（見本に合わせた色味）がここに出ます。").font(.system(size: 11)).foregroundStyle(.secondary)
            }

            SliderRow("露出 EV", m.lb(\.grade.exposure), -2.5...2.5, step: 0.05)
            SliderRow("色温度 K", m.lb(\.grade.temperature), -5000...5000, step: 50)
            SliderRow("色かぶり", m.lb(\.grade.tint), -60...60)
            SliderRow("コントラスト", m.lb(\.grade.contrast).scaled(100), -100...100)
            SliderRow("ハイライト", m.lb(\.grade.highlights).scaled(100), 0...100)
            SliderRow("シャドウ", m.lb(\.grade.shadows).scaled(100), -100...100)
            SliderRow("自然な彩度", m.lb(\.grade.vibrance).scaled(100), -100...100)
            SliderRow("彩度", m.lb(\.grade.saturation).scaled(100), -100...100)

            Text("色ごとの調整：\(range.title)").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 4)
            HStack(spacing: 7) {
                ForEach(ColorRange.allCases) { r in
                    Button { range = r } label: {
                        Circle().fill(swatch(r)).frame(width: 20, height: 20)
                            .overlay(Circle().stroke(Color.white, lineWidth: range == r ? 2 : 0))
                            .overlay(alignment: .topTrailing) {
                                if m.active?.grade.hsl[r].isZero == false {
                                    Circle().fill(Color.white).frame(width: 6, height: 6).offset(x: 2, y: -2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(r.title)
                }
            }
            SliderRow("色相 °", hsl(\.hue), -60...60)
            SliderRow("彩度", hsl(\.saturation).scaled(100), -100...100)
            SliderRow("明るさ", hsl(\.luminance).scaled(100), -100...100)
            ButtonGrid(items: [
                ("\(range.title)をリセット", { let r = range; m.mutateActive(now: true) { $0.grade.hsl[r] = HSLValue() } }),
                ("カラーをすべてリセット", { m.mutateActive(now: true) { $0.grade = ColorSettings() } }),
            ])
        }
        .onAppear { m.refreshLooks() }
    }
}

// MARK: levels + tone curve (ported from RawLab's ToneEditors)

struct ToneSection: View {
    @EnvironmentObject var m: EditorModel
    @State private var dragIndex: Int?
    private let graphHeight: CGFloat = 180

    private var g: ColorSettings { m.active?.grade ?? ColorSettings() }
    private var points: [CurvePoint] { ToneCurve.normalized(g.curve) }

    private func setCurve(_ pts: [CurvePoint]) {
        // store only the inner points plus moved ends, like RawLab
        let straightEnds = pts.first.map { $0.x == 0 && $0.y == 0 } == true && pts.last.map { $0.x == 1 && $0.y == 1 } == true
        let stored = (straightEnds && pts.count == 2) ? [] : pts
        m.mutateActive { $0.grade.curve = stored }
    }

    var body: some View {
        PanelSection("レベル補正・トーンカーブ") {
            GeometryReader { geo in
                let w = geo.size.width
                VStack(spacing: 2) {
                    graph(width: w)
                    LevelsTrack(width: w)
                }
            }
            .frame(height: graphHeight + 26)

            ButtonGrid(items: [
                ("直線", { setCurve([]) }),
                ("弱い S 字", { setCurve([CurvePoint(x: 0.25, y: 0.21), CurvePoint(x: 0.75, y: 0.79)]) }),
                ("強い S 字", { setCurve([CurvePoint(x: 0.25, y: 0.16), CurvePoint(x: 0.75, y: 0.84)]) }),
                ("明るく", { setCurve([CurvePoint(x: 0.5, y: 0.6)]) }),
                ("暗く", { setCurve([CurvePoint(x: 0.5, y: 0.4)]) }),
                ("黒を締める", { setCurve([CurvePoint(x: 0.08, y: 0.02)]) }),
            ], columns: 3)
            Button("レベル補正とカーブをリセット") {
                m.mutateActive(now: true) { $0.grade.levelsBlack = 0; $0.grade.levelsGamma = 1; $0.grade.levelsWhite = 1; $0.grade.curve = [] }
            }
            .controlSize(.small)
            if let i = dragIndex, i < points.count {
                Text("元の明るさ \(Int(g.inverseLevels(points[i].x) * 255)) → 仕上がり \(Int(points[i].y * 255))")
                    .font(.system(size: 11).monospacedDigit())
            }
            Text("グラフ：何もない所をクリックで点を追加、点をダブルクリックで削除。下の三角：レベル補正（左から 黒・中間・白）。灰色の山は補正前、水色の線は補正後のヒストグラム。")
                .font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func graph(width w: CGFloat) -> some View {
        let side = CGSize(width: w, height: graphHeight)
        let hist = m.active.map { m.R.toneHistograms($0) }
        let s = g
        return Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.1)))
            func area(_ values: [Float]) -> Path {
                Path { p in
                    p.move(to: CGPoint(x: 0, y: size.height))
                    for (i, v) in values.enumerated() {
                        p.addLine(to: CGPoint(x: size.width * CGFloat(i) / 255, y: size.height * (1 - CGFloat(v))))
                    }
                    p.addLine(to: CGPoint(x: size.width, y: size.height)); p.closeSubpath()
                }
            }
            if let h = hist {
                ctx.fill(area(h.before), with: .color(.white.opacity(0.22)))
                var line = Path()
                for (i, v) in h.after.enumerated() {
                    let pt = CGPoint(x: size.width * CGFloat(i) / 255, y: size.height * (1 - CGFloat(v)))
                    if i == 0 { line.move(to: pt) } else { line.addLine(to: pt) }
                }
                ctx.stroke(line, with: .color(Color(red: 0.35, green: 0.8, blue: 1).opacity(0.85)), lineWidth: 1.2)
            }
            // ranges that levels turn pure black / white
            ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width * s.levelsBlack, height: size.height)), with: .color(.black.opacity(0.45)))
            ctx.fill(Path(CGRect(x: size.width * s.levelsWhite, y: 0, width: size.width * (1 - s.levelsWhite), height: size.height)),
                     with: .color(.black.opacity(0.45)))
            for i in 1..<4 {
                let v = CGFloat(i) / 4
                var grid = Path()
                grid.move(to: CGPoint(x: size.width * v, y: 0)); grid.addLine(to: CGPoint(x: size.width * v, y: size.height))
                grid.move(to: CGPoint(x: 0, y: size.height * v)); grid.addLine(to: CGPoint(x: size.width, y: size.height * v))
                ctx.stroke(grid, with: .color(.white.opacity(0.08)), lineWidth: 1)
            }
            var diagonal = Path()
            diagonal.move(to: CGPoint(x: 0, y: size.height)); diagonal.addLine(to: CGPoint(x: size.width, y: 0))
            ctx.stroke(diagonal, with: .color(.white.opacity(0.15)), lineWidth: 1)
            // final response (levels → curve)
            let pts = ToneCurve.normalized(s.curve)
            var curve = Path()
            for i in 0...256 {
                let x = Double(i) / 256
                let y = min(max(ToneCurve.evaluate(pts, at: s.applyLevels(x)), 0), 1)
                let pt = CGPoint(x: size.width * x, y: size.height * (1 - y))
                if i == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
            }
            ctx.stroke(curve, with: .color(.white), lineWidth: 1.5)
            for (i, p) in pts.enumerated() {
                let c = CGPoint(x: size.width * s.inverseLevels(p.x), y: size.height * (1 - p.y))
                let r: CGFloat = i == dragIndex ? 5 : 4
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                         with: .color(i == dragIndex ? Color.accentColor : .white))
            }
        }
        .frame(width: side.width, height: side.height)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .contentShape(Rectangle())
        .gesture(drag(side: side))
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { removePoint(near: $0.location, side: side) })
    }

    private func drag(side: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let s = g
                var pts = points
                let xIn = min(max(v.location.x / side.width, 0), 1)   // input brightness
                let x = s.applyLevels(xIn)                              // position on the curve
                let y = min(max(1 - v.location.y / side.height, 0), 1)
                if dragIndex == nil {
                    let start = v.startLocation
                    if let near = pts.indices.min(by: { distance(pts[$0], start, side) < distance(pts[$1], start, side) }),
                       distance(pts[near], start, side) < 10 {
                        dragIndex = near
                    } else {
                        guard xIn > s.levelsBlack + 0.005, xIn < s.levelsWhite - 0.005 else { return }
                        pts.append(CurvePoint(x: x, y: y))
                        pts.sort { $0.x < $1.x }
                        dragIndex = pts.firstIndex { $0.x == x && $0.y == y }
                    }
                }
                guard let i = dragIndex, i < pts.count else { return }
                // ends move only vertically; inner points stay between their neighbours
                if i == 0 || i == pts.count - 1 {
                    pts[i].y = y
                } else {
                    pts[i].x = min(max(x, pts[i - 1].x + 0.01), pts[i + 1].x - 0.01)
                    pts[i].y = y
                }
                setCurve(pts)
            }
            .onEnded { _ in dragIndex = nil; m.commit() }
    }

    private func removePoint(near location: CGPoint, side: CGSize) {
        var pts = points
        guard let i = pts.indices.dropFirst().dropLast().min(by: {
            distance(pts[$0], location, side) < distance(pts[$1], location, side)
        }), distance(pts[i], location, side) < 12 else { return }
        pts.remove(at: i)
        setCurve(pts)
        m.commit()
    }

    private func distance(_ p: CurvePoint, _ loc: CGPoint, _ side: CGSize) -> CGFloat {
        hypot(g.inverseLevels(p.x) * side.width - loc.x, (1 - p.y) * side.height - loc.y)
    }
}

/// Black / mid / white triangles under the curve graph (RawLab's LevelsTrack).
struct LevelsTrack: View {
    @EnvironmentObject var m: EditorModel
    let width: CGFloat

    var body: some View {
        let w = width
        let s = m.active?.grade ?? ColorSettings()
        let grayX = s.levelsBlack + (s.levelsWhite - s.levelsBlack) * pow(0.5, s.levelsGamma)
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [.black, .white], startPoint: .leading, endPoint: .trailing).frame(width: w, height: 5)
            handle(x: s.levelsBlack * w, fill: .black) { x in
                m.mutateActive { $0.grade.levelsBlack = min(max(x / w, 0), $0.grade.levelsWhite - 0.02) }
            }
            handle(x: grayX * w, fill: Color(white: 0.5)) { x in
                m.mutateActive { l in
                    let b = l.grade.levelsBlack, wh = l.grade.levelsWhite
                    let t = min(max((x / w - b) / max(wh - b, 0.001), 0.02), 0.98)
                    l.grade.levelsGamma = log(t) / log(0.5)
                }
            }
            handle(x: s.levelsWhite * w, fill: .white) { x in
                m.mutateActive { $0.grade.levelsWhite = max(min(x / w, 1), $0.grade.levelsBlack + 0.02) }
            }
        }
        .frame(width: w, height: 22)
        .coordinateSpace(name: "levels")
    }

    private func handle(x: CGFloat, fill: Color, onDrag: @escaping (CGFloat) -> Void) -> some View {
        LevelsTriangle()
            .fill(fill)
            .overlay(LevelsTriangle().stroke(Color.white.opacity(0.8), lineWidth: 1))
            .frame(width: 14, height: 12)
            .contentShape(Rectangle().inset(by: -6))
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("levels")).onChanged { onDrag($0.location.x) })
            .position(x: x, y: 13)
    }
}

private struct LevelsTriangle: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}
