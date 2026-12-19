import AutoSignLocalization
import Compression
import Foundation
import ImageIO
import zlib

/// Read just the ZIP directory, main Info.plist and an optional icon. A release
/// tag is not necessarily the version iOS reports for the installed app.
struct ReleaseIPA {
    struct Metadata {
        let name: String
        let bundleIdentifier: String
        let version: String
        let build: String?
        let minimumOS: String?
        let icon: Data?
        let size: Int64
    }

    private let session: URLSession
    private var url: URL
    private let size: Int
    private var localFile: URL?

    private static var invalid: AppSourceError {
        .invalid(L10n.tr("无法读取 GitHub 附件中的 IPA 信息，请检查安装包是否有效。"))
    }

    static func inspect(_ url: URL, size: Int64?, session: URLSession) async throws -> Metadata {
        var location = url
        var length = size ?? 0
        if size == nil {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.httpMethod = "HEAD"
            let (_, response) = try await session.data(for: request)
            try AppSourceService.validateResponse(response)
            length = response.expectedContentLength
            location = response.url ?? url
        }
        guard (22...Int64(UInt32.max)).contains(length) else { throw invalid }
        var archive = ReleaseIPA(session: session, url: location, size: Int(length))
        defer { if let file = archive.localFile { try? FileManager.default.removeItem(at: file) } }
        let entries = try await archive.directory()
        let plists = entries.filter { $0.name == "Info.plist" }
        guard plists.count == 1, let plist = plists.first else { throw invalid }
        let data = try await archive.extract(plist)
        guard let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String, SigningService.isValidBundleIdentifier(identifier),
              let version = info["CFBundleShortVersionString"] as? String, !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw invalid }
        let name = ["CFBundleDisplayName", "CFBundleName"].compactMap { info[$0] as? String }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? url.deletingPathExtension().lastPathComponent
        let icons = info["CFBundleIcons"] as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        let files = primary?["CFBundleIconFiles"] as? [String] ?? info["CFBundleIconFiles"] as? [String] ?? []
        let prefix = files.last.map { ($0 as NSString).deletingPathExtension } ?? "AppIcon"
        var icon: Data?
        if let entry = entries.first(where: { $0.app == plist.app && $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".png") }),
           let image = try? await archive.extract(entry) {
            icon = thumbnail(image)
        }
        try Task.checkCancellation()
        return Metadata(name: name, bundleIdentifier: identifier, version: version, build: info["CFBundleVersion"] as? String,
                        minimumOS: info["MinimumOSVersion"] as? String, icon: icon, size: length)
    }

    private static func thumbnail(_ data: Data) -> Data? {
        let result = NSMutableData()
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              let destination = CGImageDestinationCreateWithData(result, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? result as Data : nil
    }

    private mutating func bytes(_ range: Range<Int>) async throws -> Data {
        try Task.checkCancellation()
        guard range.lowerBound >= 0, range.upperBound <= size, !range.isEmpty else { throw Self.invalid }
        if localFile == nil {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            let span = "\(range.lowerBound)-\(range.upperBound - 1)"
            request.setValue("bytes=\(span)", forHTTPHeaderField: "Range")
            let (file, response) = try await session.download(for: request)
            defer { if localFile == nil { try? FileManager.default.removeItem(at: file) } }
            try AppSourceService.validateResponse(response)
            guard let http = response as? HTTPURLResponse else { throw Self.invalid }
            let count = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
            if http.statusCode == 206 {
                guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(span)/\(size)",
                      count == range.count else { throw Self.invalid }
                url = http.url ?? url
                return try Data(contentsOf: file)
            }
            // A proxy can ignore Range. Read from its single disk-backed response.
            guard http.statusCode == 200, count == size else { throw Self.invalid }
            localFile = file
        }
        guard let file = localFile else { throw Self.invalid }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(range.lowerBound))
        guard let data = try handle.read(upToCount: range.count), data.count == range.count else { throw Self.invalid }
        return data
    }

    private struct Entry {
        let app: String
        let name: String
        let offset: Int
        let compressed: Int
        let length: Int
        let method: Int
        let crc: Int
    }

    private mutating func directory() async throws -> [Entry] {
        let start = max(0, size - 1_048_576)
        let tail = try await bytes(start..<size)
        // End of central directory, including the optional ZIP comment.
        guard let end = tail.range(of: Data([0x50, 0x4b, 5, 6]), options: .backwards)?.lowerBound,
              end + 22 <= tail.count, end + 22 + tail.u16(end + 20) == tail.count,
              tail.u32(end + 4) == 0 else { throw Self.invalid }
        let offset = tail.u32(end + 16), length = tail.u32(end + 12)
        guard length <= 16 * 1_048_576, offset + length == start + end else { throw Self.invalid }
        let data = offset >= start ? tail.subdata(in: (offset - start)..<end) : try await bytes(offset..<(offset + length))
        var entries: [Entry] = []
        var cursor = 0
        while cursor < data.count {
            guard cursor + 46 <= data.count, data.u32(cursor) == 0x02014b50 else { throw Self.invalid }
            let nameEnd = cursor + 46 + data.u16(cursor + 28)
            let next = nameEnd + data.u16(cursor + 30) + data.u16(cursor + 32)
            guard next <= data.count else { throw Self.invalid }
            let path = String(decoding: data[(cursor + 46)..<nameEnd], as: UTF8.self).split(separator: "/", omittingEmptySubsequences: false)
            if path.count == 3, path[0] == "Payload", path[1].hasSuffix(".app"),
               path[2] == "Info.plist" || path[2].hasSuffix(".png") {
                entries.append(Entry(app: String(path[1]), name: String(path[2]), offset: data.u32(cursor + 42),
                    compressed: data.u32(cursor + 20), length: data.u32(cursor + 24),
                    method: data.u16(cursor + 10), crc: data.u32(cursor + 16)))
            }
            cursor = next
        }
        return entries
    }

    private mutating func extract(_ entry: Entry) async throws -> Data {
        // Cap both input and decompressed output before allocating either.
        guard (1...2_097_152).contains(entry.length), (1...2_097_152).contains(entry.compressed),
              entry.offset + 30 <= size else { throw Self.invalid }
        let end = min(size, entry.offset + 30 + 2 * Int(UInt16.max) + entry.compressed)
        let data = try await bytes(entry.offset..<end)
        guard data.u32(0) == 0x04034b50, data.u16(6) & 1 == 0, data.u16(8) == entry.method else { throw Self.invalid }
        let nameEnd = 30 + data.u16(26), start = nameEnd + data.u16(28)
        guard start + entry.compressed <= data.count,
              String(decoding: data[30..<nameEnd], as: UTF8.self) == "Payload/\(entry.app)/\(entry.name)" else { throw Self.invalid }
        let payload = data.subdata(in: start..<(start + entry.compressed))
        let result: Data
        switch entry.method {
        case 0: result = payload
        case 8:
            var output = [UInt8](repeating: 0, count: entry.length + 1)
            let count = payload.withUnsafeBytes {
                compression_decode_buffer(&output, entry.length + 1, $0.bindMemory(to: UInt8.self).baseAddress!,
                                          payload.count, nil, COMPRESSION_ZLIB)
            }
            guard count == entry.length else { throw Self.invalid }
            result = Data(output.prefix(count))
        default: throw Self.invalid
        }
        let checksum = result.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32(result.count)) }
        guard result.count == entry.length, checksum == entry.crc else { throw Self.invalid }
        return result
    }
}

// Callers validate each complete fixed-length ZIP header before reading fields.
private extension Data {
    func u16(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self))) }
    }

    func u32(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}
