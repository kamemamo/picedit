// Color engine ported from RawLab (https://github.com/kamemamo/rawlab, MIT License,
// Copyright (c) 2026 mamoru matsuzawa): DecoderKit/ColorAdjust.swift, ShadowTone.swift,
// DevelopPipeline.swift and LookStore.swift.
//
// Changes for PicEdit: RawLab develops scene-referred RAW data and always applies a base
// S-curve. PicEdit edits finished (display-referred) images, so every control here is a
// no-op at its default value; contrast moves the same curve RawLab uses, relative to identity.
import CoreImage
import Foundation

// MARK: - settings stored on each image layer

struct ColorSettings: Hashable, Codable, CustomStringConvertible {
    var exposure = 0.0        // EV, -2.5...2.5
    var temperature = 0.0     // K, -5000...5000 (+ warmer)
    var tint = 0.0            // -60...60 (+ magenta)
    var contrast = 0.0        // -1...1
    var highlights = 0.0      // 0...1 (recover)
    var shadows = 0.0         // -1...1
    var shadowRange = 0.25    // brightness range the shadow control touches
    var vibrance = 0.0        // -1...1
    var hsl = ColorAdjustments()
    var lookID: String?       // a RawLab look (3D LUT) by id
    var lookName: String?     // kept so the panel can show it even if the look is missing
    var lookStrength = 100.0  // 0...100 %

    var isIdentity: Bool {
        exposure == 0 && temperature == 0 && tint == 0 && contrast == 0 && highlights == 0 && shadows == 0
            && vibrance == 0 && hsl.isZero && (lookID == nil || lookStrength == 0)
    }

    var description: String {
        "\(exposure)|\(temperature)|\(tint)|\(contrast)|\(highlights)|\(shadows)|\(shadowRange)|\(vibrance)|\(hsl.values.map { "\($0.hue),\($0.saturation),\($0.luminance)" })|\(lookID ?? "")|\(lookStrength)"
    }

    init() {}

    // missing keys keep their defaults
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys) throws -> T? { try c.decodeIfPresent(T.self, forKey: k) }
        exposure = try v(.exposure) ?? 0
        temperature = try v(.temperature) ?? 0
        tint = try v(.tint) ?? 0
        contrast = try v(.contrast) ?? 0
        highlights = try v(.highlights) ?? 0
        shadows = try v(.shadows) ?? 0
        shadowRange = try v(.shadowRange) ?? 0.25
        vibrance = try v(.vibrance) ?? 0
        hsl = try v(.hsl) ?? ColorAdjustments()
        lookID = try v(.lookID)
        lookName = try v(.lookName)
        lookStrength = try v(.lookStrength) ?? 100
    }
}

// MARK: - pipeline (Core Image, linear working space)

enum ColorEngine {
    /// Same order as RawLab's DevelopPipeline.apply.
    static func apply(_ s: ColorSettings, to input: CIImage) -> CIImage {
        var img = input
        if s.exposure != 0 {
            img = img.applyingFilter("CIExposureAdjust", parameters: ["inputEV": s.exposure])
        }
        if s.temperature != 0 || s.tint != 0 {
            img = img.applyingFilter("CITemperatureAndTint", parameters: [
                "inputNeutral": CIVector(x: 6500, y: 0),
                "inputTargetNeutral": CIVector(x: 6500 - s.temperature, y: -s.tint),
            ])
        }
        if s.highlights != 0 {
            img = img.applyingFilter("CIHighlightShadowAdjust", parameters: [
                "inputHighlightAmount": 1 - s.highlights,
                "inputShadowAmount": 0,
            ])
        }
        if s.contrast != 0 {
            // RawLab's S-curve in sRGB gamma space; k = 0 is a straight line here
            let k = s.contrast
            img = img
                .applyingFilter("CILinearToSRGBToneCurve")
                .applyingFilter("CIToneCurve", parameters: [
                    "inputPoint0": CIVector(x: 0, y: 0),
                    "inputPoint1": CIVector(x: 0.25, y: 0.25 - 0.06 * k),
                    "inputPoint2": CIVector(x: 0.5, y: 0.5),
                    "inputPoint3": CIVector(x: 0.75, y: 0.75 + 0.05 * k),
                    "inputPoint4": CIVector(x: 1, y: 1),
                ])
                .applyingFilter("CISRGBToneCurveToLinear")
        }
        if s.shadows != 0, s.shadowRange > 0 {
            img = ShadowTone.apply(img, amount: s.shadows, range: s.shadowRange)
        }
        if !s.hsl.isZero {
            img = ColorCube.apply(img, s.hsl)
        }
        if s.vibrance != 0 {
            img = img.applyingFilter("CIVibrance", parameters: ["inputAmount": s.vibrance])
        }
        if let id = s.lookID {
            img = LookLibrary.apply(img, id: id, strength: s.lookStrength)
        }
        return img
    }
}

// MARK: - 8 color ranges (OKLCH)

enum ColorRange: Int, CaseIterable, Codable, Hashable, Identifiable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .red: "赤"
        case .orange: "オレンジ"
        case .yellow: "黄"
        case .green: "緑"
        case .aqua: "水色"
        case .blue: "青"
        case .purple: "紫"
        case .magenta: "マゼンタ"
        }
    }

    /// OKLCH hue at the centre of the range (degrees)
    var centerHue: Double {
        switch self {
        case .red: 25
        case .orange: 55
        case .yellow: 100
        case .green: 140
        case .aqua: 195
        case .blue: 255
        case .purple: 295
        case .magenta: 335
        }
    }

    /// sRGB swatch shown in the panel
    var swatch: (r: Double, g: Double, b: Double) {
        OKLab.toSRGB(L: 0.68, C: 0.16, hueDegrees: centerHue)
    }
}

struct HSLValue: Codable, Hashable {
    var hue: Double = 0          // degrees, ±60
    var saturation: Double = 0   // -1 grey … +1 double
    var luminance: Double = 0    // ±1
    var isZero: Bool { hue == 0 && saturation == 0 && luminance == 0 }
}

struct ColorAdjustments: Codable, Hashable {
    var values: [HSLValue] = Array(repeating: HSLValue(), count: ColorRange.allCases.count)

    init() {}

    subscript(range: ColorRange) -> HSLValue {
        get { values[range.rawValue] }
        set { values[range.rawValue] = newValue }
    }

    var isZero: Bool { values.allSatisfy(\.isZero) }

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let decoded = (try? c.decode([HSLValue].self)) ?? []
        values = (0..<ColorRange.allCases.count).map { $0 < decoded.count ? decoded[$0] : HSLValue() }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(values)
    }

    /// Adjustment at hue h, blended smoothly between neighbouring ranges.
    func adjustment(atHue h: Double) -> (hue: Double, saturation: Double, luminance: Double) {
        let ranges = ColorRange.allCases
        for (i, r) in ranges.enumerated() {
            let next = ranges[(i + 1) % ranges.count]
            var span = next.centerHue - r.centerHue
            if span <= 0 { span += 360 }
            var d = h - r.centerHue
            if d < 0 { d += 360 }
            guard d < span else { continue }
            let t = d / span
            let w = t * t * (3 - 2 * t)
            let a = self[r], b = self[next]
            return (a.hue * (1 - w) + b.hue * w, a.saturation * (1 - w) + b.saturation * w, a.luminance * (1 - w) + b.luminance * w)
        }
        return (0, 0, 0)
    }
}

enum OKLab {
    static func srgbToLinear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func linearToSRGB(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }

    static func fromLinear(_ r: Double, _ g: Double, _ b: Double) -> (L: Double, a: Double, b: Double) {
        let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
        let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
        let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    static func toLinear(_ L: Double, _ a: Double, _ b: Double) -> (Double, Double, Double) {
        let l = pow(L + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(L - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(L - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    static func lch(fromSRGB r: Double, _ g: Double, _ b: Double) -> (L: Double, C: Double, h: Double) {
        let lab = fromLinear(srgbToLinear(r), srgbToLinear(g), srgbToLinear(b))
        var h = atan2(lab.b, lab.a) * 180 / .pi
        if h < 0 { h += 360 }
        return (lab.L, hypot(lab.a, lab.b), h)
    }

    static func toSRGB(L: Double, C: Double, hueDegrees h: Double) -> (Double, Double, Double) {
        let rad = h * .pi / 180
        let (r, g, b) = toLinear(L, C * cos(rad), C * sin(rad))
        return (linearToSRGB(min(max(r, 0), 1)), linearToSRGB(min(max(g, 0), 1)), linearToSRGB(min(max(b, 0), 1)))
    }
}

/// 8-range HSL as a 32³ color cube, built once per setting.
enum ColorCube {
    static let dimension = 32
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ColorAdjustments: Data] = [:]

    static func data(for adj: ColorAdjustments) -> Data {
        lock.lock()
        if let d = cache[adj] { lock.unlock(); return d }
        lock.unlock()
        let d = build(adj)
        lock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[adj] = d
        lock.unlock()
        return d
    }

    private static func build(_ adj: ColorAdjustments) -> Data {
        let n = dimension
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        cube.withUnsafeMutableBufferPointer { p in
            DispatchQueue.concurrentPerform(iterations: n) { bi in
                for gi in 0..<n {
                    for ri in 0..<n {
                        let r = Double(ri) / Double(n - 1), g = Double(gi) / Double(n - 1), b = Double(bi) / Double(n - 1)
                        let (L, C, h) = OKLab.lch(fromSRGB: r, g, b)
                        // leave near-neutral colours (white, grey, black) alone
                        let x = min(max((C - 0.015) / 0.06, 0), 1)
                        let protect = x * x * (3 - 2 * x)
                        var out = (r, g, b)
                        if protect > 0 {
                            let a = adj.adjustment(atHue: h)
                            let newH = h + a.hue * protect
                            var newC = C * max(1 + a.saturation * protect, 0)
                            let newL = min(max(L + a.luminance * 0.15 * protect * (1 - abs(L - 0.5)), 0), 1)
                            var rgb = OKLab.toLinear(newL, newC * cos(newH * .pi / 180), newC * sin(newH * .pi / 180))
                            var tries = 0
                            while tries < 12, rgb.0 < -0.001 || rgb.1 < -0.001 || rgb.2 < -0.001
                                || rgb.0 > 1.001 || rgb.1 > 1.001 || rgb.2 > 1.001 {
                                newC *= 0.9
                                rgb = OKLab.toLinear(newL, newC * cos(newH * .pi / 180), newC * sin(newH * .pi / 180))
                                tries += 1
                            }
                            out = (OKLab.linearToSRGB(min(max(rgb.0, 0), 1)),
                                   OKLab.linearToSRGB(min(max(rgb.1, 0), 1)),
                                   OKLab.linearToSRGB(min(max(rgb.2, 0), 1)))
                        }
                        let i = ((bi * n + gi) * n + ri) * 4
                        p[i] = Float(out.0); p[i + 1] = Float(out.1); p[i + 2] = Float(out.2); p[i + 3] = 1
                    }
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    static func apply(_ image: CIImage, _ adj: ColorAdjustments) -> CIImage {
        image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": data(for: adj),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
        ])
    }
}

/// Lifts or sinks only the darkest part of the histogram (0…range), keeping colours.
enum ShadowTone {
    static let dimension = 64
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [String: Data] = [:]

    static func curve(_ l: Double, amount: Double, range: Double) -> Double {
        guard range > 0, l > 0, l < range else { return l }
        let x = l / range
        let gain = amount > 0 ? 2.4 : 0.9
        return l + amount * gain * range * x * (1 - x) * (1 - x)
    }

    static func apply(_ image: CIImage, amount: Double, range: Double) -> CIImage {
        image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": dimension,
            "inputCubeData": data(amount: amount, range: range),
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
        ])
    }

    private static func data(amount: Double, range: Double) -> Data {
        let key = "\(amount)-\(range)"
        lock.lock()
        if let d = cache[key] { lock.unlock(); return d }
        lock.unlock()
        let d = build(amount: amount, range: range)
        lock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[key] = d
        lock.unlock()
        return d
    }

    private static func build(amount: Double, range: Double) -> Data {
        let n = dimension
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        cube.withUnsafeMutableBufferPointer { p in
            DispatchQueue.concurrentPerform(iterations: n) { bi in
                for gi in 0..<n {
                    for ri in 0..<n {
                        let d = Double(n - 1)
                        let sr = Double(ri) / d, sg = Double(gi) / d, sb = Double(bi) / d
                        let lr = OKLab.srgbToLinear(sr), lg = OKLab.srgbToLinear(sg), lb = OKLab.srgbToLinear(sb)
                        let y = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
                        var out = (sr, sg, sb)
                        if y > 0 {
                            let l = OKLab.linearToSRGB(y)
                            let moved = curve(l, amount: amount, range: range)
                            if moved != l {
                                let k = OKLab.srgbToLinear(min(max(moved, 0), 1)) / y
                                func back(_ v: Double) -> Double { OKLab.linearToSRGB(min(max(v * k, 0), 1)) }
                                out = (back(lr), back(lg), back(lb))
                            }
                        }
                        let i = ((bi * n + gi) * n + ri) * 4
                        p[i] = Float(out.0); p[i + 1] = Float(out.1); p[i + 2] = Float(out.2); p[i + 3] = 1
                    }
                }
            }
        }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
