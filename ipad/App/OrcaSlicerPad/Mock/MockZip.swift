import Foundation
import UIKit

/// The mock's project file: a stored (uncompressed) ZIP shaped like a desktop 3MF, with a plate
/// thumbnail in "Metadata/plate_1.png", so Home's thumbnails work without the real core.
enum MockZip {
    static func write(_ entries: [(name: String, data: Data)], to url: URL) throws {
        var out = Data(), central = Data()
        for e in entries {
            let name = Data(e.name.utf8), crc = crc32(e.data), offset = UInt32(out.count)
            out.le(0x0403_4B50); out.le16(20); out.le16(0); out.le16(0); out.le16(0); out.le16(0x21)
            out.le(crc); out.le(UInt32(e.data.count)); out.le(UInt32(e.data.count))
            out.le16(UInt16(name.count)); out.le16(0); out.append(name); out.append(e.data)
            central.le(0x0201_4B50); central.le16(20); central.le16(20); central.le16(0); central.le16(0)
            central.le16(0); central.le16(0x21); central.le(crc); central.le(UInt32(e.data.count)); central.le(UInt32(e.data.count))
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
            central.le(0); central.le(offset); central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le(0x0605_4B50); out.le16(0); out.le16(0); out.le16(UInt16(entries.count)); out.le16(UInt16(entries.count))
        out.le(UInt32(central.count)); out.le(cdOffset); out.le16(0)
        try out.write(to: url, options: .atomic)
    }

    /// A 256-pt plate thumbnail: the bed and each object's footprint in the filament color.
    static func plateThumbnail(bed: SIMD2<Float>, footprints: [(min: SIMD2<Float>, max: SIMD2<Float>)], color: UIColor) -> Data {
        let size = CGSize(width: 256, height: 256)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        return UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
            let plate = CGRect(x: 16, y: 16, width: 224, height: 224)
            UIColor(white: 0.82, alpha: 1).setFill()
            UIBezierPath(roundedRect: plate, cornerRadius: 10).fill()
            color.setFill()
            for f in footprints {
                let x0 = CGFloat(f.min.x / bed.x), x1 = CGFloat(f.max.x / bed.x)
                let y0 = CGFloat(1 - f.max.y / bed.y), y1 = CGFloat(1 - f.min.y / bed.y)
                let r = CGRect(x: plate.minX + x0 * plate.width, y: plate.minY + y0 * plate.height,
                               width: max(6, (x1 - x0) * plate.width), height: max(6, (y1 - y0) * plate.height))
                UIBezierPath(roundedRect: r, cornerRadius: 3).fill()
            }
            _ = ctx
        }
    }

    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func le(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}
