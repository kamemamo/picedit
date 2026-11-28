// Reads the looks (3D LUTs matched to a reference photo) that RawLab saves, so PicEdit can apply them.
// Format, from RawLab's DecoderKit/LookStore.swift (MIT, https://github.com/kamemamo/rawlab):
//   <RawLab Library>/Looks/<id>.lut   RGBA Float32, red changing fastest, size n³
//   <RawLab Library>/Looks/<id>.json  {"name": "<reference file name>"}
//   <RawLab Library>/Looks/<id>.jpg   small copy of the reference photo
// The library is ~/Pictures/RawLab Library, or $RAWLAB_LIBRARY when set (same as RawLab).
import CoreGraphics
import CoreImage
import Foundation
import ImageIO

struct LookInfo: Identifiable, Hashable {
    let id: String
    let name: String
    let modified: Date
}

enum LookLibrary {
    static var directory: URL {
        if let override = ProcessInfo.processInfo.environment["RAWLAB_LIBRARY"] {
            return URL(fileURLWithPath: override).appendingPathComponent("Looks")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Pictures/RawLab Library/Looks")
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cubes: [String: (size: Int, data: Data)] = [:]
    nonisolated(unsafe) private static var thumbs: [String: CGImage] = [:]

    private struct Meta: Codable { var name: String }

    /// Looks saved by RawLab, newest first.
    static func list() -> [LookInfo] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return [] }
        return files.filter { $0.pathExtension == "lut" }.compactMap { url in
            let id = url.deletingPathExtension().lastPathComponent
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return LookInfo(id: id, name: name(id) ?? "ルック", modified: date)
        }
        .sorted { $0.modified > $1.modified }
    }

    static func name(_ id: String) -> String? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(id).json")) else { return nil }
        return (try? JSONDecoder().decode(Meta.self, from: data))?.name
    }

    static func exists(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("\(id).lut").path)
    }

    /// Small copy of the reference photo the look was matched to.
    static func thumbnail(_ id: String) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let t = thumbs[id] { return t }
        let url = directory.appendingPathComponent("\(id).jpg")
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 160,
              ] as CFDictionary) else { return nil }
        thumbs[id] = img
        return img
    }

    static func cube(_ id: String) -> (size: Int, data: Data)? {
        lock.lock()
        if let c = cubes[id] { lock.unlock(); return c }
        lock.unlock()
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("\(id).lut")) else { return nil }
        let n = Int(cbrt(Double(data.count / 16)).rounded())
        guard n >= 2, n * n * n * 16 == data.count else { return nil }
        lock.lock()
        cubes[id] = (n, data)
        lock.unlock()
        return (n, data)
    }

    /// Applies a look at 0…100 % strength (RawLab mixes with the unlooked image the same way).
    static func apply(_ image: CIImage, id: String, strength: Double) -> CIImage {
        guard strength > 0, let c = cube(id) else { return image }
        let looked = image.applyingFilter("CIColorCubeWithColorSpace", parameters: [
            "inputCubeDimension": c.size,
            "inputCubeData": c.data,
            "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!,
        ])
        guard strength < 100 else { return looked }
        return looked.applyingFilter("CIMix", parameters: [
            kCIInputBackgroundImageKey: image,
            kCIInputAmountKey: strength / 100,
        ])
    }
}
