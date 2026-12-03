import SwiftUI
import AppKit

struct RGBA: Equatable, Hashable, Codable, CustomStringConvertible {
    var r: Double, g: Double, b: Double, a: Double = 1

    static let white = RGBA(r: 1, g: 1, b: 1)
    static let black = RGBA(r: 0, g: 0, b: 0)

    init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xff) / 255; g = Double((hex >> 8) & 0xff) / 255; b = Double(hex & 0xff) / 255; a = 1
    }
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
        r = n.redComponent; g = n.greenComponent; b = n.blueComponent; a = n.alphaComponent
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    var description: String { "\(r),\(g),\(b),\(a)" }
}

enum Tool: String, CaseIterable, Identifiable {
    case move, select, mask, crop, perspective, text, hand
    var id: String { rawValue }
    var label: String {
        switch self {
        case .move: "選択"; case .select: "範囲選択"; case .mask: "マスク"; case .crop: "切り抜き"; case .perspective: "パース補正"
        case .text: "文字"; case .hand: "移動"
        }
    }
    var symbol: String {
        switch self {
        case .move: "cursorarrow"; case .select: "rectangle.dashed"; case .mask: "eye.slash"; case .crop: "crop"; case .perspective: "perspective"
        case .text: "textformat"; case .hand: "hand.raised"
        }
    }
    var key: String {
        switch self { case .move: "V"; case .select: "M"; case .mask: "K"; case .crop: "C"; case .perspective: "P"; case .text: "T"; case .hand: "H" }
    }
}

enum LayerKind: String, Codable { case image, text }
enum TextAlign: String, Codable { case left, center, right }

enum Blend: String, CaseIterable, Identifiable, Codable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference, hue, saturation, color, luminosity
    var id: String { rawValue }
    var label: String {
        switch self {
        case .normal: "通常"; case .multiply: "乗算"; case .screen: "スクリーン"; case .overlay: "オーバーレイ"
        case .darken: "比較(暗)"; case .lighten: "比較(明)"; case .colorDodge: "覆い焼き"; case .colorBurn: "焼き込み"
        case .softLight: "ソフトライト"; case .hardLight: "ハードライト"; case .difference: "差の絶対値"
        case .hue: "色相"; case .saturation: "彩度"; case .color: "カラー"; case .luminosity: "輝度"
        }
    }
    var cg: CGBlendMode {
        switch self {
        case .normal: .normal; case .multiply: .multiply; case .screen: .screen; case .overlay: .overlay
        case .darken: .darken; case .lighten: .lighten; case .colorDodge: .colorDodge; case .colorBurn: .colorBurn
        case .softLight: .softLight; case .hardLight: .hardLight; case .difference: .difference
        case .hue: .hue; case .saturation: .saturation; case .color: .color; case .luminosity: .luminosity
        }
    }
}

struct Filters: Equatable, Hashable, Codable {
    var brightness = 100.0, contrast = 100.0, saturate = 100.0, hue = 0.0
    var blur = 0.0, grayscale = 0.0, sepia = 0.0, invert = 0.0
    var isIdentity: Bool { self == Filters() }
}

struct Layer: Identifiable {
    var id: Int
    var kind: LayerKind
    var name: String
    var visible = true
    var opacity = 1.0
    var blend = Blend.normal
    var cx = 0.0, cy = 0.0, scale = 1.0, rot = 0.0
    /// Extra vertical scale: height is scaled by `scale × stretch` (1 = same as the width).
    var stretch = 1.0
    /// Vertical scale.
    var scaleY: Double { scale * stretch }
    var flipX = false, flipY = false
    var filters = Filters()
    /// RawLab-style color (white balance, tone, 8-color HSL, look)
    var grade = ColorSettings()
    /// Lens distortion correction, -100…100 (+ straightens barrel, − pincushion). Image layers only.
    var lens = 0.0

    // image
    /// Pixels of an image layer. Changing them drops `originalData`.
    var image: CGImage? { didSet { originalData = nil } }
    /// The untouched bytes of the imported file (JPEG, HEIC…), kept so .picedit files stay small.
    var originalData: Data?

    // text
    var text = "テキスト"
    var fontFamily = "Hiragino Sans"
    var size = 60.0
    var color = RGBA.white
    var bold = true, italic = false
    var align = TextAlign.center
    var vertical = false
    var lineHeight = 1.25, letter = 0.0
    var strokeColor = RGBA.black
    var strokeW = 3.0
    var shadow = false
    var bgOn = false
    var bgColor = RGBA.black
    var autoName = true

    static let placeholder = Layer(id: -1, kind: .image, name: "")

    var textKey: String {
        "\(text)\u{1}\(fontFamily)|\(size)|\(color)|\(bold)|\(italic)|\(align)|\(vertical)|\(lineHeight)|\(letter)|\(strokeColor)|\(strokeW)|\(shadow)|\(bgOn)|\(bgColor)"
    }
    var kindLabel: String { switch kind { case .image: "画像"; case .text: "文字" } }
}

struct Snapshot {
    var id = UUID()
    var w: Int, h: Int
    var bg: RGBA?
    var layers: [Layer]
    var activeId: Int?
}

enum Fonts {
    static let all: [String] = NSFontManager.shared.availableFontFamilies.sorted()
    static let favorites: [String] = [
        "Hiragino Sans", "Hiragino Kaku Gothic ProN", "Hiragino Mincho ProN", "Hiragino Maru Gothic ProN",
        "YuGothic", "YuMincho", "Klee", "Toppan Bunkyu Gothic", "Toppan Bunkyu Mincho", "Tsukushi A Round Gothic",
        "Helvetica Neue", "Avenir Next", "Futura", "Gill Sans", "Georgia", "Didot", "Impact", "Arial Black", "Menlo", "Courier New",
    ].filter { all.contains($0) }
    static let others: [String] = all.filter { !favorites.contains($0) }
}

extension Binding where Value == Double {
    func scaled(_ k: Double) -> Binding<Double> {
        Binding(get: { wrappedValue * k }, set: { wrappedValue = $0 / k })
    }
}

extension Binding where Value == RGBA {
    var color: Binding<Color> {
        Binding<Color>(get: { wrappedValue.color }, set: { wrappedValue = RGBA($0) })
    }
}

func clampv<T: Comparable>(_ v: T, _ a: T, _ b: T) -> T { min(b, max(a, v)) }
func normDeg(_ r: Double) -> Double { ((r + 180).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) - 180 }
