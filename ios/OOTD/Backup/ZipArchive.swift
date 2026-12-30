import Foundation

/// ZIP 层错误。界面统一显示 `导入失败`，这里只区分内部原因，便于排查与测试断言。
enum ZipError: Error, Equatable {
    case unsupported
    case corrupt
    case unsafePath
    case tooLarge
    case checksumMismatch
}

/// 解压硬上限，默认值与规格书 6.3 一致：2 万条目、单文件 50 MiB、总解压 1.5 GiB。
struct ZipLimits: Equatable {
    var maxEntries: Int
    var maxFileSize: Int
    var maxTotalSize: Int

    init(maxEntries: Int = 20_000,
         maxFileSize: Int = 50 * 1024 * 1024,
         maxTotalSize: Int = 1_536 * 1024 * 1024) {
        self.maxEntries = maxEntries
        self.maxFileSize = maxFileSize
        self.maxTotalSize = maxTotalSize
    }

    static let `default` = ZipLimits()
}

/// 中央目录里的一条条目，只暴露只读所需字段。
struct ZipEntry: Equatable {
    var path: String
    var compressionMethod: Int
    var size: Int
    var crc32: UInt32
}

/// 纯 Swift 的 PKZIP 读写器，只实现 Store（method 0，不压缩）：
/// 因此不需要 deflate 实现，也不引入任何第三方库。
///
/// 写：本地文件头 + 原始数据 + 中央目录 + 目录结束记录，文件名按 UTF-8（General Purpose bit 11），
/// 每个文件流式复制（64 KiB 缓冲）并回填 CRC-32 与长度。
/// 读：从文件尾部向前找目录结束记录，再按中央目录逐条校验；任何非 method 0、加密位、Zip64 越界条目、
/// 越权路径、超限额或 CRC 不符都会抛错，从根源阻断恶意包与半写损坏。
enum ZipArchive {
    static let storeMethod = 0
    /// General Purpose bit 11：文件名按 UTF-8 解释。
    static let utf8Flag: UInt16 = 0x0800
    static let chunkSize = 64 * 1024

    private static let localSignature: UInt32 = 0x0403_4b50
    private static let centralSignature: UInt32 = 0x0201_4b50
    private static let endSignature: UInt32 = 0x0605_4b50
    /// 中央目录自身也设上限，避免恶意包让解析阶段吃满内存。
    private static let maxDirectorySize = 32 * 1024 * 1024

    /// 包内只允许这三类路径：完整清单、数据 JSON、四类媒体图的常规文件名。
    private static let mediaPathPattern = try! NSRegularExpression(
        pattern: "^Media/(originals|previews|thumbs|cutouts)/[A-Za-z0-9._-]+$"
    )

    // MARK: - 写

    /// 把 `files` 依次写成 Store-only 归档。顺序即包内顺序，调用方负责给出确定性顺序。
    static func write(_ files: [(path: String, url: URL)], to zipURL: URL) throws {
        guard files.count <= 0xffff else { throw ZipError.tooLarge }
        let manager = FileManager.default
        try? manager.removeItem(at: zipURL)
        guard manager.createFile(atPath: zipURL.path, contents: nil) else { throw ZipError.corrupt }
        let output = try FileHandle(forWritingTo: zipURL)
        defer { try? output.close() }

        var offset: UInt64 = 0
        var directory = Data()
        var seen = Set<String>()

        for file in files {
            try validatePath(file.path)
            guard seen.insert(file.path).inserted else { throw ZipError.unsafePath }
            let attributes = try manager.attributesOfItem(atPath: file.url.path)
            let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
            let name = Data(file.path.utf8)
            guard size <= 0xffff_ffff, offset <= 0xffff_ffff, name.count <= 0xffff else {
                throw ZipError.tooLarge
            }
            let stamp = dosStamp(attributes[.modificationDate] as? Date ?? Date())
            let headerOffset = offset

            var header = Data()
            appendUInt32(localSignature, &header)
            appendUInt16(20, &header)
            appendUInt16(utf8Flag, &header)
            appendUInt16(UInt16(storeMethod), &header)
            appendUInt16(stamp.time, &header)
            appendUInt16(stamp.date, &header)
            appendUInt32(0, &header) // CRC 与两个长度先占位，写完数据回填
            appendUInt32(0, &header)
            appendUInt32(0, &header)
            appendUInt16(UInt16(name.count), &header)
            appendUInt16(0, &header) // 无扩展字段
            header.append(name)
            try output.write(contentsOf: header)
            offset += UInt64(header.count)

            let input = try FileHandle(forReadingFrom: file.url)
            var crc: UInt32 = 0xffff_ffff
            var copied: UInt64 = 0
            do {
                while let chunk = try input.read(upToCount: chunkSize), !chunk.isEmpty {
                    crc = update(crc, chunk)
                    try output.write(contentsOf: chunk)
                    copied += UInt64(chunk.count)
                    offset += UInt64(chunk.count)
                }
                try input.close()
            } catch {
                try? input.close()
                throw error
            }
            guard copied == size else { throw ZipError.corrupt }
            crc ^= 0xffff_ffff

            _ = try output.seek(toOffset: headerOffset + 14)
            var patch = Data()
            appendUInt32(crc, &patch)
            appendUInt32(UInt32(size), &patch)
            appendUInt32(UInt32(size), &patch)
            try output.write(contentsOf: patch)
            _ = try output.seek(toOffset: offset)

            var record = Data()
            appendUInt32(centralSignature, &record)
            appendUInt16(20, &record) // 生成此条目的版本
            appendUInt16(20, &record) // 解压所需版本
            appendUInt16(utf8Flag, &record)
            appendUInt16(UInt16(storeMethod), &record)
            appendUInt16(stamp.time, &record)
            appendUInt16(stamp.date, &record)
            appendUInt32(crc, &record)
            appendUInt32(UInt32(size), &record)
            appendUInt32(UInt32(size), &record)
            appendUInt16(UInt16(name.count), &record)
            appendUInt16(0, &record) // 无扩展字段
            appendUInt16(0, &record) // 无注释
            appendUInt16(0, &record) // 不跨盘
            appendUInt16(0, &record) // 内部属性
            appendUInt32(UInt32(0o100644) << 16, &record) // 外部属性：普通文件 0644
            appendUInt32(UInt32(headerOffset), &record)
            record.append(name)
            directory.append(record)
        }

        let directoryOffset = offset
        guard directoryOffset <= 0xffff_ffff, directory.count <= 0xffff_ffff else { throw ZipError.tooLarge }
        try output.write(contentsOf: directory)

        var end = Data()
        appendUInt32(endSignature, &end)
        appendUInt16(0, &end) // 当前盘号
        appendUInt16(0, &end) // 中央目录所在盘号
        appendUInt16(UInt16(files.count), &end)
        appendUInt16(UInt16(files.count), &end)
        appendUInt32(UInt32(directory.count), &end)
        appendUInt32(UInt32(directoryOffset), &end)
        appendUInt16(0, &end) // 无注释
        try output.write(contentsOf: end)
    }

    // MARK: - 读

    /// 只读中央目录，用于测试与调用方自检。
    static func entries(_ zipURL: URL) throws -> [ZipEntry] {
        let parsed = try parse(zipURL)
        return parsed.records.map { record in
            ZipEntry(path: record.path,
                     compressionMethod: record.method,
                     size: record.uncompressedSize,
                     crc32: record.crc)
        }
    }

    /// 全量解压到 `directory`，返回写出的相对路径（按条目顺序）。
    /// 只做结构、路径、限额与 CRC 校验；目录级别的原子性由 `BackupService` 负责。
    static func extract(_ zipURL: URL, to directory: URL, limits: ZipLimits = .default) throws -> [String] {
        let parsed = try parse(zipURL)
        let records = parsed.records
        guard records.count <= limits.maxEntries else { throw ZipError.tooLarge }

        var total = 0
        var seen = Set<String>()
        for record in records {
            guard record.method == storeMethod else { throw ZipError.unsupported }
            // bit 0：条目被加密。本项目从不写加密包，出现即拒绝。
            guard record.flags & 0x0001 == 0 else { throw ZipError.unsupported }
            guard record.uncompressedSize != 0xffff_ffff, record.compressedSize != 0xffff_ffff else {
                throw ZipError.unsupported
            }
            guard record.uncompressedSize >= 0, record.compressedSize >= 0 else { throw ZipError.corrupt }
            // Store-only 下压缩后长度必须等于原始长度。
            guard record.compressedSize == record.uncompressedSize else { throw ZipError.corrupt }
            guard record.uncompressedSize <= limits.maxFileSize else { throw ZipError.tooLarge }
            total += record.uncompressedSize
            guard total <= limits.maxTotalSize else { throw ZipError.tooLarge }
            try validatePath(record.path)
            guard seen.insert(record.path).inserted else { throw ZipError.corrupt }
        }

        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = try FileHandle(forReadingFrom: zipURL)
        defer { try? source.close() }

        var written = [String]()
        for record in records {
            let localOffset = UInt64(record.localOffset)
            guard localOffset + 30 <= parsed.fileSize else { throw ZipError.corrupt }
            _ = try source.seek(toOffset: localOffset)
            guard let headBytes = try source.read(upToCount: 30), headBytes.count == 30 else {
                throw ZipError.corrupt
            }
            let head = [UInt8](headBytes)
            guard uint32(head, 0) == localSignature else { throw ZipError.corrupt }
            guard uint16(head, 6) & 0x0001 == 0, Int(uint16(head, 8)) == record.method else {
                throw ZipError.unsupported
            }
            let nameLength = Int(uint16(head, 26))
            let extraLength = Int(uint16(head, 28))
            guard let nameBytes = try source.read(upToCount: nameLength), nameBytes.count == nameLength else {
                throw ZipError.corrupt
            }
            guard String(bytes: [UInt8](nameBytes), encoding: .utf8) == record.path else {
                throw ZipError.corrupt
            }
            let dataOffset = localOffset + 30 + UInt64(nameLength) + UInt64(extraLength)
            guard dataOffset + UInt64(record.uncompressedSize) <= parsed.fileSize else {
                throw ZipError.corrupt
            }

            let target = try destination(directory, record.path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard manager.createFile(atPath: target.path, contents: nil) else { throw ZipError.corrupt }
            let output = try FileHandle(forWritingTo: target)
            do {
                _ = try source.seek(toOffset: dataOffset)
                var remaining = record.uncompressedSize
                var crc: UInt32 = 0xffff_ffff
                while remaining > 0 {
                    guard let chunk = try source.read(upToCount: min(chunkSize, remaining)), !chunk.isEmpty else {
                        throw ZipError.corrupt
                    }
                    crc = update(crc, chunk)
                    try output.write(contentsOf: chunk)
                    remaining -= chunk.count
                }
                try output.close()
                guard (crc ^ 0xffff_ffff) == record.crc else { throw ZipError.checksumMismatch }
            } catch {
                try? output.close()
                try? manager.removeItem(at: target)
                throw error
            }
            written.append(record.path)
        }
        return written
    }

    // MARK: - 路径与 CRC

    /// 包内路径白名单：`manifest.json`、`data.json` 与 `Media/<四类目录>/<常规文件名>`。
    /// 拒绝 `..`、反斜杠、空字节、前导斜杠与绝对路径，杜绝写出沙盒之外。
    static func validatePath(_ path: String) throws {
        guard !path.isEmpty, path.utf8.count <= 512 else { throw ZipError.unsafePath }
        guard !path.contains("\u{0}"), !path.contains("\\"), !path.contains("..") else {
            throw ZipError.unsafePath
        }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { throw ZipError.unsafePath }
        if path == "manifest.json" || path == "data.json" { return }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty, segments.allSatisfy({ !$0.isEmpty }) else { throw ZipError.unsafePath }
        let range = NSRange(path.startIndex..<path.endIndex, in: path)
        guard mediaPathPattern.firstMatch(in: path, range: range) != nil else { throw ZipError.unsafePath }
    }

    static func crc32(_ data: Data) -> UInt32 {
        update(0xffff_ffff, data) ^ 0xffff_ffff
    }

    private static func update(_ crc: UInt32, _ data: Data) -> UInt32 {
        var value = crc
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                value = (value >> 8) ^ crcTable[Int((value ^ UInt32(byte)) & 0xff)]
            }
        }
        return value
    }

    private static let crcTable: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            table[index] = value
        }
        return table
    }()

    // MARK: - 中央目录解析

    private struct Record {
        var path: String
        var flags: UInt16
        var method: Int
        var crc: UInt32
        var compressedSize: Int
        var uncompressedSize: Int
        var localOffset: Int
        var diskStart: UInt16
    }

    private struct Parsed {
        var records: [Record]
        var fileSize: UInt64
    }

    private static func parse(_ zipURL: URL) throws -> Parsed {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else { throw ZipError.corrupt }

        // 目录结束记录最长 22 字节，可能附带最长 65535 字节注释，从尾部向前找。
        let tailLength = Int(min(fileSize, UInt64(64 * 1024 + 22)))
        _ = try handle.seek(toOffset: fileSize - UInt64(tailLength))
        guard let tailBytes = try handle.read(upToCount: tailLength), tailBytes.count == tailLength else {
            throw ZipError.corrupt
        }
        let tail = [UInt8](tailBytes)
        var endIndex = -1
        var cursor = tail.count - 22
        while cursor >= 0 {
            if uint32(tail, cursor) == endSignature {
                let commentLength = Int(uint16(tail, cursor + 20))
                if cursor + 22 + commentLength <= tail.count { endIndex = cursor; break }
            }
            cursor -= 1
        }
        guard endIndex >= 0 else { throw ZipError.corrupt }

        let diskNumber = uint16(tail, endIndex + 4)
        let directoryDisk = uint16(tail, endIndex + 6)
        let totalEntries = Int(uint16(tail, endIndex + 10))
        let directorySize = Int(uint32(tail, endIndex + 12))
        let directoryOffset = Int(uint32(tail, endIndex + 16))
        // 分卷包与 Zip64 一律不支持。
        guard diskNumber == 0, directoryDisk == 0 else { throw ZipError.unsupported }
        guard totalEntries != 0xffff, directorySize != 0xffff_ffff, directoryOffset != 0xffff_ffff else {
            throw ZipError.unsupported
        }
        guard directoryOffset >= 0, directorySize >= 0,
              UInt64(directoryOffset) + UInt64(directorySize) <= fileSize else {
            throw ZipError.corrupt
        }
        guard directorySize <= maxDirectorySize else { throw ZipError.tooLarge }

        _ = try handle.seek(toOffset: UInt64(directoryOffset))
        guard let directoryBytes = try handle.read(upToCount: directorySize),
              directoryBytes.count == directorySize else {
            throw ZipError.corrupt
        }
        let directory = [UInt8](directoryBytes)

        var records = [Record]()
        var index = 0
        while index + 46 <= directory.count {
            guard uint32(directory, index) == centralSignature else { throw ZipError.corrupt }
            let flags = uint16(directory, index + 8)
            let method = Int(uint16(directory, index + 10))
            let crc = uint32(directory, index + 16)
            let compressedSize = Int(uint32(directory, index + 20))
            let uncompressedSize = Int(uint32(directory, index + 24))
            let nameLength = Int(uint16(directory, index + 28))
            let extraLength = Int(uint16(directory, index + 30))
            let commentLength = Int(uint16(directory, index + 32))
            let diskStart = uint16(directory, index + 34)
            let localOffset = Int(uint32(directory, index + 42))
            let nameStart = index + 46
            guard nameStart + nameLength <= directory.count else { throw ZipError.corrupt }
            let nameBytes = Array(directory[nameStart..<(nameStart + nameLength)])
            guard let path = String(bytes: nameBytes, encoding: .utf8) else { throw ZipError.corrupt }
            records.append(Record(path: path,
                                  flags: flags,
                                  method: method,
                                  crc: crc,
                                  compressedSize: compressedSize,
                                  uncompressedSize: uncompressedSize,
                                  localOffset: localOffset,
                                  diskStart: diskStart))
            let next = nameStart + nameLength + extraLength + commentLength
            guard next > index, next <= directory.count else { throw ZipError.corrupt }
            index = next
        }
        guard index == directory.count else { throw ZipError.corrupt }
        guard records.count == totalEntries else { throw ZipError.corrupt }
        return Parsed(records: records, fileSize: fileSize)
    }

    // MARK: - 小工具

    /// 组合解压目标 URL，并再次确认仍落在目标目录内（路径白名单之外的第二道防线）。
    private static func destination(_ directory: URL, _ path: String) throws -> URL {
        var base = directory.standardizedFileURL.path
        if base.hasSuffix("/") { base.removeLast() }
        let url = URL(fileURLWithPath: base + "/" + path).standardizedFileURL
        guard url.path.hasPrefix(base + "/") else { throw ZipError.unsafePath }
        return url
    }

    /// 文件修改时间转 DOS 日期时间（1980 起算，秒精度为 2 秒）。
    private static func dosStamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? TimeZone.current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let month = max(1, min(12, parts.month ?? 1))
        let day = max(1, min(31, parts.day ?? 1))
        let hour = max(0, min(23, parts.hour ?? 0))
        let minute = max(0, min(59, parts.minute ?? 0))
        let second = max(0, min(59, parts.second ?? 0))
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let stamp = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, stamp)
    }
}

private func appendUInt16(_ value: UInt16, _ data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
}

private func appendUInt32(_ value: UInt32, _ data: inout Data) {
    var little = value.littleEndian
    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
}

/// 越界一律返回 0：调用方都会先做边界检查，返回 0 只会让签名校验失败并归为 corrupt。
private func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    guard offset >= 0, offset + 1 < bytes.count else { return 0 }
    return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
}

private func uint32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    guard offset >= 0, offset + 3 < bytes.count else { return 0 }
    return UInt32(bytes[offset])
        | (UInt32(bytes[offset + 1]) << 8)
        | (UInt32(bytes[offset + 2]) << 16)
        | (UInt32(bytes[offset + 3]) << 24)
}