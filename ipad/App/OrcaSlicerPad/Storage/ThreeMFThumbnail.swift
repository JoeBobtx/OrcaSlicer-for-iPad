import Compression
import Foundation

/// Reads a plate thumbnail out of a 3MF, which is a ZIP. The desktop writes
/// "Metadata/plate_<n>.png" for each plate; the 3MF core thumbnail and the small plate image are
/// fallbacks. Only the central directory and the one entry are read, so large projects stay cheap.
/// Foundation and Compression only (no UIKit), so a Quick Look extension could share it.
/// Every read is bounds-checked: a short, truncated or malformed file gives nil, never a crash.
enum ThreeMFThumbnail {
    static func candidates(plate: Int) -> [String] {
        ["Metadata/plate_\(plate).png", "Metadata/plate_\(plate)_small.png", "Metadata/thumbnail.png", "Metadata/top_\(plate).png"]
    }

    /// The PNG bytes of the first candidate entry the file has, or nil.
    static func png(at url: URL, plate: Int = 1) -> Data? {
        guard let zip = try? Reader(url) else { return nil }
        for name in candidates(plate: plate) {
            if let data = zip.entry(name), data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return data }
        }
        return nil
    }

    /// Minimal ZIP reader: stored and deflated entries, ZIP64 sizes and offsets, data descriptors
    /// (sizes come from the central directory).
    struct Reader {
        private let handle: FileHandle
        private let fileSize: UInt64
        private var entries: [String: (method: UInt16, compressed: UInt64, size: UInt64, offset: UInt64)] = [:]

        init(_ url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            fileSize = try handle.seekToEnd()
            let bad = CocoaError(.fileReadCorruptFile)
            guard fileSize >= 22 else { throw bad }
            let tailLength = min(fileSize, 65_557)
            let tail = try read(at: fileSize - tailLength, count: Int(tailLength))
            guard let eocd = Self.lastIndex(of: 0x0605_4B50, in: tail),
                  let count16 = tail.u16(eocd + 10), let size32 = tail.u32(eocd + 12), let offset32 = tail.u32(eocd + 16) else { throw bad }
            var count = UInt64(count16), cdSize = UInt64(size32), cdOffset = UInt64(offset32)
            // ZIP64: the locator sits just before the end record and points at the ZIP64 end record.
            if cdOffset == 0xFFFF_FFFF || count16 == 0xFFFF, eocd >= 20, tail.u32(eocd - 20) == 0x0706_4B50 {
                guard let at = tail.u64(eocd - 20 + 8), at < fileSize else { throw bad }
                let z = try read(at: at, count: 56)
                guard z.u32(0) == 0x0606_4B50, let c = z.u64(32), let s = z.u64(40), let o = z.u64(48) else { throw bad }
                count = c; cdSize = s; cdOffset = o
            }
            guard cdSize < 64 << 20, cdOffset < fileSize, cdSize <= fileSize - cdOffset else { throw bad }
            let cd = try read(at: cdOffset, count: Int(cdSize))
            var p = 0
            for _ in 0..<min(count, 100_000) {
                guard cd.u32(p) == 0x0201_4B50, let method = cd.u16(p + 10),
                      let c32 = cd.u32(p + 20), let s32 = cd.u32(p + 24),
                      let nl = cd.u16(p + 28), let el = cd.u16(p + 30), let cl = cd.u16(p + 32), let o32 = cd.u32(p + 42) else { break }
                let nameLength = Int(nl), extraLength = Int(el), commentLength = Int(cl)
                guard p + 46 + nameLength + extraLength <= cd.count else { break }
                var compressed = UInt64(c32), size = UInt64(s32), offset = UInt64(o32)
                let name = String(decoding: cd[(cd.startIndex + p + 46)..<(cd.startIndex + p + 46 + nameLength)], as: UTF8.self)
                // ZIP64 extra field: only the values that overflowed are present, in this order.
                var e = p + 46 + nameLength
                let extraEnd = e + extraLength
                while e + 4 <= extraEnd, let id = cd.u16(e), let len = cd.u16(e + 2) {
                    let length = Int(len)
                    guard e + 4 + length <= extraEnd else { break }
                    if id == 0x0001 {
                        var q = e + 4
                        func next() -> UInt64? {
                            guard q + 8 <= e + 4 + length, let v = cd.u64(q) else { return nil }
                            q += 8
                            return v
                        }
                        if size == 0xFFFF_FFFF { size = next() ?? size }
                        if compressed == 0xFFFF_FFFF { compressed = next() ?? compressed }
                        if offset == 0xFFFF_FFFF { offset = next() ?? offset }
                    }
                    e += 4 + length
                }
                entries[name] = (method, compressed, size, offset)
                p += 46 + nameLength + extraLength + commentLength
            }
        }

        /// The uncompressed bytes of `name` (stored or deflated, 1 byte to 32 MB), or nil.
        func entry(_ name: String) -> Data? {
            guard let e = entries[name], e.size > 0, e.compressed > 0, e.size <= 32 << 20, e.compressed <= 32 << 20,
                  e.offset < fileSize, let local = try? read(at: e.offset, count: 30), local.count == 30,
                  local.u32(0) == 0x0403_4B50, let nl = local.u16(26), let el = local.u16(28) else { return nil }
            let start = e.offset + 30 + UInt64(nl) + UInt64(el)
            guard start < fileSize, e.compressed <= fileSize - start,
                  let raw = try? read(at: start, count: Int(e.compressed)), raw.count == Int(e.compressed) else { return nil }
            switch e.method {
            case 0: return raw.count == Int(e.size) ? raw : nil
            case 8:
                // Apple's COMPRESSION_ZLIB is raw DEFLATE (RFC 1951), which is what ZIP stores.
                var out = Data(count: Int(e.size))
                let written = out.withUnsafeMutableBytes { dst -> Int in
                    raw.withUnsafeBytes { src -> Int in
                        guard let d = dst.bindMemory(to: UInt8.self).baseAddress, let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                        return compression_decode_buffer(d, Int(e.size), s, raw.count, nil, COMPRESSION_ZLIB)
                    }
                }
                return written == Int(e.size) ? out : nil
            default: return nil
            }
        }

        private func read(at offset: UInt64, count: Int) throws -> Data {
            guard count > 0, offset < fileSize else { return Data() }
            try handle.seek(toOffset: offset)
            return try handle.read(upToCount: count) ?? Data()
        }

        private static func lastIndex(of signature: UInt32, in d: Data) -> Int? {
            guard d.count >= 22 else { return nil }
            for i in stride(from: d.count - 22, through: 0, by: -1) where d.u32(i) == signature { return i }
            return nil
        }
    }
}

private extension Data {
    func u16(_ i: Int) -> UInt16? {
        guard i >= 0, i + 2 <= count else { return nil }
        return UInt16(self[startIndex + i]) | UInt16(self[startIndex + i + 1]) << 8
    }
    func u32(_ i: Int) -> UInt32? {
        guard let a = u16(i), let b = u16(i + 2) else { return nil }
        return UInt32(a) | UInt32(b) << 16
    }
    func u64(_ i: Int) -> UInt64? {
        guard let a = u32(i), let b = u32(i + 4) else { return nil }
        return UInt64(a) | UInt64(b) << 32
    }
}
