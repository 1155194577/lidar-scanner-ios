import Compression
import Foundation

/// Extracts a Sensor Recording ZIP into a directory.
enum RecordingUnzip {
    enum ExtractError: LocalizedError {
        case notAZip
        case unsupported(String)
        case corrupt(String)
        case unsafePath(String)

        var errorDescription: String? {
            switch self {
            case .notAZip: return "The file is not a ZIP archive."
            case .unsupported(let detail): return "The recording ZIP uses something unsupported: \(detail)."
            case .corrupt(let detail): return "The recording ZIP is damaged: \(detail)."
            case .unsafePath(let path): return "The recording ZIP contains an unsafe path: \(path)."
            }
        }
    }

    /// Extracts matching file entries of `zip` into `directory`, creating it if needed.
    /// Entries whose path is absolute or escapes `directory` are rejected.
    static func extract(_ zip: URL, to directory: URL, shouldExtract: ((String) -> Bool)? = nil) throws {
        let archive = try Data(contentsOf: zip, options: .mappedIfSafe)
        let entries = try centralDirectory(archive)

        // Validate every path before writing anything, so a hostile entry leaves no partial tree.
        let root = directory.standardizedFileURL.path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let files = try entries.filter { !$0.name.hasSuffix("/") }.map { entry -> (URL, Entry) in
            let destination = try destination(for: entry.name, in: directory)
            guard destination.standardizedFileURL.path.hasPrefix(prefix) else {
                throw ExtractError.unsafePath(entry.name)
            }
            return (destination, entry)
        }

        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        for (destination, entry) in files {
            try Task.checkCancellation()
            guard shouldExtract?(entry.name) ?? true else { continue }
            let data = try contents(of: entry, in: archive)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }
    }

    private struct Entry {
        let name: String
        let method: Int
        let crc: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localOffset: Int
    }

    private static func centralDirectory(_ archive: Data) throws -> [Entry] {
        guard let end = endOfCentralDirectory(archive) else { throw ExtractError.notAZip }
        if end >= 20, (try? u32(archive, end - 20)) == 0x0706_4b50 {
            throw ExtractError.unsupported("ZIP64 archive")
        }
        // shortcut: no ZIP64 support; a recording stays far under 4 GiB per entry and in total.
        // Upgrade by reading the ZIP64 EOCD record and the 64-bit sizes from the locator and extra fields.
        let disk = try u16(archive, end + 4)
        let entryCount = try u16(archive, end + 10)
        let directorySize = try u32(archive, end + 12)
        let directoryOffset = try u32(archive, end + 16)
        guard disk == 0 else { throw ExtractError.unsupported("multi-disk archive") }
        guard entryCount != 0xffff, directorySize != 0xffff_ffff, directoryOffset != 0xffff_ffff else {
            throw ExtractError.unsupported("ZIP64 archive")
        }
        guard Int(directoryOffset) + Int(directorySize) <= archive.count else {
            throw ExtractError.corrupt("central directory offset")
        }

        var cursor = Int(directoryOffset)
        var entries: [Entry] = []
        entries.reserveCapacity(entryCount)
        for _ in 0..<entryCount {
            guard try u32(archive, cursor) == 0x0201_4b50 else { throw ExtractError.corrupt("central directory header") }
            let flags = try u16(archive, cursor + 8)
            let method = try u16(archive, cursor + 10)
            let crc = try u32(archive, cursor + 16)
            let compressed = try u32(archive, cursor + 20)
            let uncompressed = try u32(archive, cursor + 24)
            let nameLength = try u16(archive, cursor + 28)
            let extraLength = try u16(archive, cursor + 30)
            let commentLength = try u16(archive, cursor + 32)
            let localOffset = try u32(archive, cursor + 42)
            let start = cursor + 46
            guard start + nameLength <= archive.count else { throw ExtractError.corrupt("entry name") }
            let name = String(decoding: archive[(archive.startIndex + start)..<(archive.startIndex + start + nameLength)],
                              as: UTF8.self)
            guard flags & 0x1 == 0 else { throw ExtractError.unsupported("encrypted entry \(name)") }
            guard compressed != 0xffff_ffff, uncompressed != 0xffff_ffff, localOffset != 0xffff_ffff else {
                throw ExtractError.unsupported("ZIP64 entry \(name)")
            }
            entries.append(Entry(name: name, method: method, crc: crc, compressedSize: Int(compressed),
                                 uncompressedSize: Int(uncompressed), localOffset: Int(localOffset)))
            cursor = start + nameLength + extraLength + commentLength
        }
        return entries
    }

    private static func endOfCentralDirectory(_ archive: Data) -> Int? {
        var candidate = archive.count - 22
        let lowest = max(0, archive.count - 65_557)
        while candidate >= lowest {
            // The comment length must match, so a signature inside a comment is not mistaken for the record.
            if (try? u32(archive, candidate)) == 0x0605_4b50,
               (try? u16(archive, candidate + 20)) == archive.count - candidate - 22 {
                return candidate
            }
            candidate -= 1
        }
        return nil
    }

    private static func contents(of entry: Entry, in archive: Data) throws -> Data {
        guard try u32(archive, entry.localOffset) == 0x0403_4b50 else {
            throw ExtractError.corrupt("local header for \(entry.name)")
        }
        let start = entry.localOffset + 30 + (try u16(archive, entry.localOffset + 26))
            + (try u16(archive, entry.localOffset + 28))
        guard start + entry.compressedSize <= archive.count else {
            throw ExtractError.corrupt("data for \(entry.name)")
        }
        let stored = Data(archive[(archive.startIndex + start)..<(archive.startIndex + start + entry.compressedSize)])
        let data: Data
        switch entry.method {
        case 0:
            data = stored
        case 8:
            // COMPRESSION_ZLIB is raw DEFLATE on Apple platforms, which is what ZIP method 8 stores.
            data = try inflate(stored, size: entry.uncompressedSize, name: entry.name)
        default:
            throw ExtractError.unsupported("compression method \(entry.method) for \(entry.name)")
        }
        guard data.count == entry.uncompressedSize else { throw ExtractError.corrupt("size mismatch for \(entry.name)") }
        guard crc32(data) == entry.crc else { throw ExtractError.corrupt("CRC mismatch for \(entry.name)") }
        return data
    }

    private static func inflate(_ compressed: Data, size: Int, name: String) throws -> Data {
        guard size > 0 else { return Data() }
        guard !compressed.isEmpty else { throw ExtractError.corrupt("empty data for \(name)") }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { destination in
            compressed.withUnsafeBytes { source in
                compression_decode_buffer(destination.bindMemory(to: UInt8.self).baseAddress!, size,
                                          source.bindMemory(to: UInt8.self).baseAddress!, compressed.count,
                                          nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ExtractError.corrupt("could not inflate \(name)") }
        return output
    }

    private static func destination(for name: String, in directory: URL) throws -> URL {
        guard !name.hasPrefix("/") else { throw ExtractError.unsafePath(name) }
        let components = name.split(separator: "/").map(String.init)
        guard !components.isEmpty, !components.contains("..") else { throw ExtractError.unsafePath(name) }
        return components.reduce(directory) { $0.appendingPathComponent($1) }
    }

    private static let crcTable: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
    }

    private static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crcTable[Int(($0 ^ UInt32($1)) & 0xff)] ^ ($0 >> 8) }
    }

    private static func u16(_ data: Data, _ offset: Int) throws -> Int {
        guard offset >= 0, offset + 2 <= data.count else { throw ExtractError.corrupt("read past the end of the archive") }
        let at = data.startIndex + offset
        return Int(data[at]) | Int(data[at + 1]) << 8
    }

    private static func u32(_ data: Data, _ offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { throw ExtractError.corrupt("read past the end of the archive") }
        let at = data.startIndex + offset
        return UInt32(data[at]) | UInt32(data[at + 1]) << 8 | UInt32(data[at + 2]) << 16 | UInt32(data[at + 3]) << 24
    }
}
