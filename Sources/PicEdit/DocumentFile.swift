import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

extension UTType {
    /// PicEdit's own document type (`.picedit`), declared in Info.plist.
    static let picEdit = UTType(exportedAs: "io.github.kamemamo.picedit.document", conformingTo: .data)
}

// MARK: - file layout
//
// A .picedit file is a binary property list:
//   format "picedit", version, canvas size and background,
//   layers (every editable setting; text stays editable),
//   images: each distinct bitmap once — the original imported bytes (JPEG, HEIC…)
//           when the pixels were never changed, otherwise lossless PNG.

struct PicEditFile: Codable {
    var format = "picedit"
    var version = 1
    var width: Int
    var height: Int
    var background: RGBA?
    var activeId: Int?
    var layers: [LayerRecord]
    var images: [ImageBlob]

    struct LayerRecord: Codable {
        var layer: Layer
        var image: Int?          // index into `images`
    }

    struct ImageBlob: Codable {
        var encoding: String     // "original" or "png"
        var data: Data
    }
}

enum PicEditFileError: LocalizedError {
    case notPicEdit, newerVersion(Int), badImage
    var errorDescription: String? {
        switch self {
        case .notPicEdit: "PicEdit のファイルではありません。"
        case .newerVersion(let v): "新しいバージョンの PicEdit で保存されたファイルです（形式 \(v)）。PicEdit をアップデートしてください。"
        case .badImage: "ファイル内の画像を読み込めませんでした。"
        }
    }
}

extension PicEditFile {
    static let currentVersion = 1

    /// Builds the file contents. `pngData` encodes a bitmap losslessly.
    init(width: Int, height: Int, background: RGBA?, activeId: Int?, layers: [Layer], pngData: (CGImage) -> Data?) {
        self.width = width; self.height = height; self.background = background; self.activeId = activeId
        var images: [ImageBlob] = []
        var seen: [ObjectIdentifier: Int] = [:]   // duplicated layers share one bitmap
        var records: [LayerRecord] = []
        for l in layers {
            var idx: Int?
            if l.kind == .image, let img = l.image {
                let key = ObjectIdentifier(img)
                if let i = seen[key] {
                    idx = i
                } else if let orig = l.originalData {
                    images.append(ImageBlob(encoding: "original", data: orig)); idx = images.count - 1
                } else if let png = pngData(img) {
                    images.append(ImageBlob(encoding: "png", data: png)); idx = images.count - 1
                }
                if let idx { seen[key] = idx }
            }
            records.append(LayerRecord(layer: l, image: idx))
        }
        self.layers = records
        self.images = images
    }

    func encoded() throws -> Data {
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        return try enc.encode(self)
    }

    static func decode(_ data: Data) throws -> PicEditFile {
        let f: PicEditFile
        do { f = try PropertyListDecoder().decode(PicEditFile.self, from: data) } catch { throw PicEditFileError.notPicEdit }
        guard f.format == "picedit" else { throw PicEditFileError.notPicEdit }
        guard f.version <= currentVersion else { throw PicEditFileError.newerVersion(f.version) }
        return f
    }

    /// Layers with their bitmaps restored. `decodeImage` turns stored bytes into a normalized bitmap.
    func restoredLayers(decodeImage: (Data) -> CGImage?) throws -> [Layer] {
        var cache: [Int: CGImage] = [:]
        return try layers.map { rec in
            var l = rec.layer
            if let i = rec.image {
                guard images.indices.contains(i) else { throw PicEditFileError.badImage }
                let img: CGImage
                if let c = cache[i] { img = c } else {
                    guard let d = decodeImage(images[i].data) else { throw PicEditFileError.badImage }
                    img = d; cache[i] = d
                }
                l.image = img
                if images[i].encoding == "original" { l.originalData = images[i].data }
            }
            return l
        }
    }
}

// MARK: - Layer coding (bitmaps are stored separately; missing keys keep their defaults)

extension Layer: Codable {
    enum CodingKeys: String, CodingKey {
        case id, kind, name, visible, opacity, blend, cx, cy, scale, stretch, rot, flipX, flipY, filters, grade, lens
        case text, fontFamily, size, color, bold, italic, align, vertical, lineHeight, letter
        case strokeColor, strokeW, shadow, bgOn, bgColor, autoName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(Int.self, forKey: .id),
                  kind: try c.decode(LayerKind.self, forKey: .kind),
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "")
        func v<T: Decodable>(_ k: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: k) }
        visible = try v(.visible) ?? visible
        opacity = try v(.opacity) ?? opacity
        blend = try v(.blend) ?? blend
        cx = try v(.cx) ?? cx
        cy = try v(.cy) ?? cy
        scale = try v(.scale) ?? scale
        stretch = try v(.stretch) ?? stretch
        rot = try v(.rot) ?? rot
        flipX = try v(.flipX) ?? flipX
        flipY = try v(.flipY) ?? flipY
        filters = try v(.filters) ?? filters
        grade = try v(.grade) ?? grade
        lens = try v(.lens) ?? lens
        text = try v(.text) ?? text
        fontFamily = try v(.fontFamily) ?? fontFamily
        size = try v(.size) ?? size
        color = try v(.color) ?? color
        bold = try v(.bold) ?? bold
        italic = try v(.italic) ?? italic
        align = try v(.align) ?? align
        vertical = try v(.vertical) ?? vertical
        lineHeight = try v(.lineHeight) ?? lineHeight
        letter = try v(.letter) ?? letter
        strokeColor = try v(.strokeColor) ?? strokeColor
        strokeW = try v(.strokeW) ?? strokeW
        shadow = try v(.shadow) ?? shadow
        bgOn = try v(.bgOn) ?? bgOn
        bgColor = try v(.bgColor) ?? bgColor
        autoName = try v(.autoName) ?? autoName
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id); try c.encode(kind, forKey: .kind); try c.encode(name, forKey: .name)
        try c.encode(visible, forKey: .visible); try c.encode(opacity, forKey: .opacity); try c.encode(blend, forKey: .blend)
        try c.encode(cx, forKey: .cx); try c.encode(cy, forKey: .cy); try c.encode(scale, forKey: .scale); try c.encode(rot, forKey: .rot)
        try c.encode(flipX, forKey: .flipX); try c.encode(flipY, forKey: .flipY); try c.encode(filters, forKey: .filters)
        if !grade.isIdentity || grade.lookID != nil { try c.encode(grade, forKey: .grade) }
        if lens != 0 { try c.encode(lens, forKey: .lens) }
        if stretch != 1 { try c.encode(stretch, forKey: .stretch) }
        if kind == .text {
            try c.encode(text, forKey: .text); try c.encode(fontFamily, forKey: .fontFamily); try c.encode(size, forKey: .size)
            try c.encode(color, forKey: .color); try c.encode(bold, forKey: .bold); try c.encode(italic, forKey: .italic)
            try c.encode(align, forKey: .align); try c.encode(vertical, forKey: .vertical)
            try c.encode(lineHeight, forKey: .lineHeight); try c.encode(letter, forKey: .letter)
            try c.encode(strokeColor, forKey: .strokeColor); try c.encode(strokeW, forKey: .strokeW)
            try c.encode(shadow, forKey: .shadow); try c.encode(bgOn, forKey: .bgOn); try c.encode(bgColor, forKey: .bgColor)
            try c.encode(autoName, forKey: .autoName)
        }
    }
}

extension Filters {
    // same names as the synthesized encoding keys
    private enum Keys: String, CodingKey { case brightness, contrast, saturate, hue, blur, grayscale, sepia, invert }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init()
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? brightness
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? contrast
        saturate = try c.decodeIfPresent(Double.self, forKey: .saturate) ?? saturate
        hue = try c.decodeIfPresent(Double.self, forKey: .hue) ?? hue
        blur = try c.decodeIfPresent(Double.self, forKey: .blur) ?? blur
        grayscale = try c.decodeIfPresent(Double.self, forKey: .grayscale) ?? grayscale
        sepia = try c.decodeIfPresent(Double.self, forKey: .sepia) ?? sepia
        invert = try c.decodeIfPresent(Double.self, forKey: .invert) ?? invert
    }
}

/// Lossless PNG encoding of a bitmap.
func pngData(_ img: CGImage) -> Data? {
    let d = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, img, nil)
    return CGImageDestinationFinalize(dest) ? d as Data : nil
}
