import CoreGraphics
import Foundation
import ImageIO

/// Turns pictures in place. Photos only get a note saying which way up they are, so nothing is lost;
/// PNGs, which many apps show without looking for one, are redrawn.
public enum ImageRotation {
    /// `quarters`: clockwise.
    public static func turn(_ path: String, quarters: Int) throws {
        let name = Paths.name(path), url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, nil), let type = CGImageSourceGetType(source) else { throw FileOperations.Message("“\(name)” isn’t a picture that can be rotated") }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let now = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let staging = Paths.join(Paths.parent(path), ".fastfinder-\(UUID().uuidString)")
        defer { unlink(staging) }
        let isPNG = type as String == "public.png"
        guard isPNG || ["public.jpeg", "public.heic", "public.heif", "public.tiff"].contains(type as String),
              let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: staging) as CFURL, type, isPNG ? 1 : CGImageSourceGetCount(source), nil)
        else { throw FileOperations.Message("“\(name)” can’t be rotated without losing quality. Convert it first") }
        if isPNG {
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil), let turned = redraw(image, orientation: turned(now, quarters)) else { throw FileOperations.Message("“\(name)” couldn’t be read") }
            var keep = props
            keep[kCGImagePropertyOrientation] = nil
            keep[kCGImagePropertyPixelWidth] = nil; keep[kCGImagePropertyPixelHeight] = nil
            if var t = keep[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = nil; keep[kCGImagePropertyTIFFDictionary] = t }
            CGImageDestinationAddImage(out, turned, keep as CFDictionary)
            guard CGImageDestinationFinalize(out) else { throw FileOperations.Message("“\(name)” couldn’t be rotated") }
        } else {
            var problem: Unmanaged<CFError>?
            guard CGImageDestinationCopyImageSource(out, source, [kCGImageDestinationOrientation: turned(now, quarters)] as CFDictionary, &problem) else {
                problem?.release()
                throw FileOperations.Message("“\(name)” couldn’t be rotated")
            }
        }
        // Tags, permissions and the creation date stay.
        copyfile(path, staging, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR | COPYFILE_STAT))
        utimes(staging, nil)
        guard rename(staging, path) == 0 else { throw FileError(errno, path) }
    }

    /// The orientation after another turn, mirrored pictures included.
    static func turned(_ o: Int, _ quarters: Int) -> Int {
        let plain = [1, 6, 3, 8], mirrored = [2, 7, 4, 5]
        let ring = mirrored.contains(o) ? mirrored : plain, i = ring.firstIndex(of: o) ?? 0
        return ring[((i + quarters) % 4 + 4) % 4]
    }

    /// The picture as meant to be seen.
    public static func redraw(_ image: CGImage, orientation: Int, longest: Int? = nil) -> CGImage? {
        let sideways = orientation >= 5, w = Double(image.width), h = Double(image.height)
        let scale = longest.map { min(1, Double($0) / max(w, h)) } ?? 1
        let dw = max(1, (w * scale).rounded()), dh = max(1, (h * scale).rounded())
        let deep = image.bitsPerComponent > 8, opaque = [.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        let gray = image.colorSpace?.model == .monochrome && opaque
        let space = image.colorSpace.flatMap { $0.model == .rgb || gray ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let info = gray ? CGImageAlphaInfo.none.rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0) : (opaque ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue | (deep ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard let c = CGContext(data: nil, width: Int(sideways ? dh : dw), height: Int(sideways ? dw : dh), bitsPerComponent: deep ? 16 : 8, bytesPerRow: 0, space: space, bitmapInfo: info)
            ?? CGContext(data: nil, width: Int(sideways ? dh : dw), height: Int(sideways ? dw : dh), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = scale == 1 ? .none : .high
        // Bottom-left origin.
        let t: CGAffineTransform = switch orientation {
        case 2: .init(a: -1, b: 0, c: 0, d: 1, tx: dw, ty: 0)
        case 3: .init(a: -1, b: 0, c: 0, d: -1, tx: dw, ty: dh)
        case 4: .init(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: dh)
        case 5: .init(a: 0, b: -1, c: -1, d: 0, tx: dh, ty: dw)
        case 6: .init(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: dw)
        case 7: .init(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
        case 8: .init(a: 0, b: 1, c: -1, d: 0, tx: dh, ty: 0)
        default: .identity
        }
        c.concatenate(t)
        c.draw(image, in: CGRect(x: 0, y: 0, width: dw, height: dh))
        return c.makeImage()
    }
}

extension FileOperations {
    /// Has `write` make a file under a temporary name, then gives it `name`, or the next free one.
    public static func produce(_ name: String, in dir: String, _ write: (String) throws -> Void) throws -> String {
        let staging = Paths.join(dir, ".fastfinder-\(UUID().uuidString)")
        do {
            try write(staging)
            let dst = Paths.join(dir, name)
            return try place(staging, Paths.exists(dst) ? uniquePath(dst) : dst, keepBoth: true)
        } catch { unlink(staging); throw error }
    }
    public static func problem(_ text: String) -> Error { Message(text) }
}
