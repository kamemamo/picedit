import CoreGraphics
import Foundation

/// 「同じ色」: the parts of a picture whose colour is like the colour at a point.
enum ColorRegion {
    /// 255 where the colour is like the one at `p` (pixels, y-down; row 0 = top), else 0.
    /// `tolerance` 0…100: how far a colour may be from it. Differences in brightness count for
    /// less than differences in hue, so the shaded side of the same wall is taken in.
    /// `contiguous`: only the parts joined to `p`; otherwise all over the picture.
    static func mask(_ img: CGImage, at p: CGPoint, tolerance: Double, contiguous: Bool) -> [UInt8]? {
        let w = img.width, h = img.height
        let x0 = Int(p.x), y0 = Int(p.y)
        guard w > 0, h > 0, x0 >= 0, x0 < w, y0 >= 0, y0 < h,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        let rgba = data.bindMemory(to: UInt8.self, capacity: w * h * 4)

        // brightness and two colour axes (YCbCr); the colour axes over the brightness, so a colour
        // in shadow is the same colour (not for very dark pixels, whose colour is mostly noise)
        @inline(__always) func ycc(_ i: Int) -> (Float, Float, Float) {
            let r = Float(rgba[i * 4]), g = Float(rgba[i * 4 + 1]), b = Float(rgba[i * 4 + 2])
            let y = 0.299 * r + 0.587 * g + 0.114 * b, k = 128 / max(y, 48)
            return (y, (-0.1687 * r - 0.3313 * g + 0.5 * b) * k, (0.5 * r - 0.4187 * g - 0.0813 * b) * k)
        }
        // the colour clicked: the average of a small square, so one noisy pixel does not decide it
        var sy: Float = 0, sb: Float = 0, sr: Float = 0, n: Float = 0
        for y in max(0, y0 - 2)...min(h - 1, y0 + 2) {
            for x in max(0, x0 - 2)...min(w - 1, x0 + 2) {
                let c = ycc(y * w + x); sy += c.0; sb += c.1; sr += c.2; n += 1
            }
        }
        let cy = sy / n, cb = sb / n, cr = sr / n
        let t = Float(max(0, min(100, tolerance))) * 1.6 + 2, t2 = t * t
        @inline(__always) func like(_ i: Int) -> Bool {
            let c = ycc(i)
            let dy = (c.0 - cy) * 0.35, db = c.1 - cb, dr = c.2 - cr
            return dy * dy + db * db + dr * dr <= t2
        }

        var out = [UInt8](repeating: 0, count: w * h)
        if contiguous {
            var seen = [Bool](repeating: false, count: w * h)
            var stack = [y0 * w + x0]
            seen[y0 * w + x0] = true
            while let i = stack.popLast() {
                guard like(i) else { continue }
                out[i] = 255
                let x = i % w, y = i / w
                if x > 0, !seen[i - 1] { seen[i - 1] = true; stack.append(i - 1) }
                if x < w - 1, !seen[i + 1] { seen[i + 1] = true; stack.append(i + 1) }
                if y > 0, !seen[i - w] { seen[i - w] = true; stack.append(i - w) }
                if y < h - 1, !seen[i + w] { seen[i + w] = true; stack.append(i + w) }
            }
        } else {
            for i in 0..<(w * h) where like(i) { out[i] = 255 }
        }

        // one pixel wider, so the soft edge between colours is covered too
        var grown = out
        for y in 0..<h {
            for x in 0..<w where out[y * w + x] == 0 {
                if (x > 0 && out[y * w + x - 1] != 0) || (x < w - 1 && out[y * w + x + 1] != 0)
                    || (y > 0 && out[(y - 1) * w + x] != 0) || (y < h - 1 && out[(y + 1) * w + x] != 0) {
                    grown[y * w + x] = 255
                }
            }
        }
        return grown
    }
}
