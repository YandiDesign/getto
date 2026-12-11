import Foundation
import Darwin

/// Atribut extended file (xattr) yang penting untuk keamanan macOS.
/// `com.apple.quarantine` adalah yang dibaca Gatekeeper: kalau hilang saat
/// ekstraksi, isi arsip berbahaya bisa lolos pemeriksaan diam-diam.
enum ExtendedAttributes {
    static let quarantine = "com.apple.quarantine"

    static func value(_ name: String, at url: URL) -> Data? {
        url.withUnsafeFileSystemRepresentation { path -> Data? in
            guard let path else { return nil }
            let size = getxattr(path, name, nil, 0, 0, 0)
            guard size > 0 else { return nil }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes {
                getxattr(path, name, $0.baseAddress, size, 0, 0)
            }
            return read == size ? data : nil
        }
    }

    @discardableResult
    static func set(_ name: String, value: Data, at url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return value.withUnsafeBytes {
                setxattr(path, name, $0.baseAddress, value.count, 0, 0)
            } == 0
        }
    }

    /// Salin quarantine dari `source` ke `destination` dan seluruh isinya
    /// (bila folder). Tidak melakukan apa pun kalau sumber tidak ber-quarantine.
    static func copyQuarantine(from source: URL, to destination: URL) {
        guard let flag = value(quarantine, at: source) else { return }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: destination.path, isDirectory: &isDir) else { return }
        set(quarantine, value: flag, at: destination)
        guard isDir.boolValue,
              let walker = fm.enumerator(at: destination,
                                        includingPropertiesForKeys: [.isDirectoryKey]) else { return }
        for case let child as URL in walker {
            let dir = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if !dir { set(quarantine, value: flag, at: child) }
        }
    }
}

/// Tag Finder untuk file selesai (opsional, diaktifkan di Pengaturan).
enum FinderTagging {
    /// Tag "Getto" + nama kategori file. Murni, bisa diuji.
    static func tags(for fileName: String) -> [String] {
        let item = DownloadItem(urlString: "", fileName: fileName, destinationPath: "")
        let category: String?
        switch item.fileCategory {
        case .documents: category = NSLocalizedString("cat.documents", value: "Dokumen", comment: "")
        case .archives: category = NSLocalizedString("cat.archives", value: "Arsip", comment: "")
        case .images: category = NSLocalizedString("cat.images", value: "Gambar", comment: "")
        case .music: category = NSLocalizedString("cat.music", value: "Musik", comment: "")
        case .videos: category = NSLocalizedString("cat.videos", value: "Video", comment: "")
        case .apps: category = NSLocalizedString("cat.apps", value: "Aplikasi", comment: "")
        default: category = nil
        }
        return ["Getto"] + (category.map { [$0] } ?? [])
    }

    /// Tulis tag Finder (`com.apple.metadata:_kMDItemUserTags`).
    @discardableResult
    static func apply(tags: [String], to url: URL) -> Bool {
        guard !tags.isEmpty,
              let data = try? PropertyListSerialization.data(
                fromPropertyList: tags, format: .binary, options: 0) else { return false }
        return ExtendedAttributes.set("com.apple.metadata:_kMDItemUserTags", value: data, at: url)
    }
}

/// Ekstraksi arsip yang tidak mempercayai isi arsip (download dari internet).
///
/// Arsip tidak pernah diekstrak langsung ke folder tujuan: daftar entri
/// diverifikasi dulu, lalu isi diekstrak ke direktori sementara unik,
/// diverifikasi ulang, dan baru dipindahkan ke tujuan.
enum ArchiveExtractorError: LocalizedError {
    case unsupportedFormat
    case sourceMissing
    case toolUnavailable
    case unsafeEntry(String)
    case listingFailed(String)
    case extractionFailed(String)
    case emptyArchive
    case archiveTooLarge(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return NSLocalizedString("err.archiveFormat",
                value: "Format arsip tidak didukung untuk ekstraksi otomatis.", comment: "")
        case .sourceMissing:
            return NSLocalizedString("err.archiveMissing",
                value: "File arsip tidak ditemukan.", comment: "")
        case .toolUnavailable:
            return NSLocalizedString("err.archiveTool",
                value: "Alat ekstraksi arsip tidak tersedia.", comment: "")
        case .unsafeEntry(let name):
            return String(format: NSLocalizedString("err.archiveUnsafe",
                value: "Arsip mengandung entri tidak aman (%@) dan tidak diekstrak.", comment: ""), name)
        case .listingFailed(let detail):
            return String(format: NSLocalizedString("err.archiveList",
                value: "Gagal membaca daftar isi arsip: %@", comment: ""), detail)
        case .extractionFailed(let detail):
            return String(format: NSLocalizedString("err.archiveExtract",
                value: "Gagal mengekstrak arsip: %@", comment: ""), detail)
        case .emptyArchive:
            return NSLocalizedString("err.archiveEmpty",
                value: "Arsip tidak memiliki entri yang bisa diekstrak.", comment: "")
        case .archiveTooLarge(let detail):
            return String(format: NSLocalizedString("err.archiveTooLarge",
                value: "Arsip terlalu besar atau mencurigakan (kemungkinan zip bomb): %@", comment: ""), detail)
        }
    }
}

enum ArchiveExtractor {
    /// zip/tar/gz/bz2/xz lewat bsdtar; rar/7z juga lewat libarchive (bsdtar)
    /// bila tersedia. `unzip` dipakai sebagai fallback untuk zip.
    static let supportedExtensions: Set<String> = [
        "zip", "tar", "gz", "bz2", "xz", "tgz", "rar", "7z"
    ]

    /// Batas anti zip-bomb: jumlah entri dan total ukuran hasil ekstrak.
    static let maxEntries = 10_000
    static let maxTotalUncompressed: Int64 = 50 * 1024 * 1024 * 1024
    static let maxCompressionRatio: Int64 = 10_000

    static func isSupported(_ file: URL) -> Bool {
        supportedExtensions.contains(file.pathExtension.lowercased())
    }

    /// Ekstrak `archive` ke `destinationDirectory` dan kembalikan URL hasil
    /// (file/folder tingkat atas) yang sudah dipindahkan ke tujuan.
    @discardableResult
    static func extract(archive: URL, into destinationDirectory: URL) throws -> [URL] {
        guard isSupported(archive) else { throw ArchiveExtractorError.unsupportedFormat }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: archive.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ArchiveExtractorError.sourceMissing
        }
        let bsdTar = "/usr/bin/tar"
        let hasBSDTar = fm.isExecutableFile(atPath: bsdTar)
        let hasUnzip = fm.isExecutableFile(atPath: "/usr/bin/unzip")
        guard hasBSDTar || (archive.pathExtension.lowercased() == "zip" && hasUnzip) else {
            throw ArchiveExtractorError.toolUnavailable
        }

        try fm.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        let temp = destinationDirectory
            .appendingPathComponent(".getto-extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        // 1) Daftar entri + tipe entri SEBELUM menulis apa pun.
        var names: [String] = []
        var declaredTotal: Int64 = 0
        if hasBSDTar {
            let listing = try run(executable: bsdTar, arguments: ["-tf", archive.path])
            guard listing.status == 0 else {
                throw ArchiveExtractorError.listingFailed(listing.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            names = listing.output.split(separator: "\n").map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let verbose = try run(executable: bsdTar, arguments: ["-tvf", archive.path])
            guard verbose.status == 0 else {
                throw ArchiveExtractorError.listingFailed(verbose.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            for line in verbose.output.split(separator: "\n") where !line.isEmpty {
                // Karakter pertama = tipe: '-' regular, 'd' direktori.
                // 'l' symlink, 'b'/'c' device, 'p' fifo, 'h' hardlink → tolak.
                guard let type = line.first, type == "-" || type == "d" else {
                    throw ArchiveExtractorError.unsafeEntry(String(line.prefix(80)))
                }
                // bsdtar menampilkan symlink sebagai "link -> target".
                if line.contains(" -> ") {
                    throw ArchiveExtractorError.unsafeEntry(String(line.prefix(80)))
                }
                // Format: mode links owner group SIZE tanggal nama.
                let fields = line.split(separator: " ", omittingEmptySubsequences: true)
                if fields.count > 4, let size = Int64(String(fields[4])) {
                    declaredTotal += size
                }
            }
        } else {
            // Fallback zip tanpa bsdtar: daftar nama saja; symlink terdeteksi
            // pada verifikasi pasca-ekstraksi di bawah.
            let listing = try run(executable: "/usr/bin/unzip", arguments: ["-Z1", archive.path])
            guard listing.status == 0 else {
                throw ArchiveExtractorError.listingFailed(listing.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            names = listing.output.split(separator: "\n").map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            // Tanpa bsdtar, baca ukuran dari `unzip -l` (baris: size date time name).
            let sizes = try run(executable: "/usr/bin/unzip", arguments: ["-l", archive.path])
            if sizes.status == 0 {
                for line in sizes.output.split(separator: "\n") {
                    let f = line.split(separator: " ", omittingEmptySubsequences: true)
                    guard f.count >= 4, f[0].allSatisfy({ $0.isNumber }),
                          f[1].contains("-"), let n = Int64(String(f[0])) else { continue }
                    declaredTotal += n
                }
            }
        }
        for name in names { try validate(entry: name) }
        try validateArchiveBudget(entryCount: names.count, declaredTotal: declaredTotal,
                                  archive: archive)

        // 2) Ekstrak ke direktori sementara (tidak langsung ke tujuan).
        let args = hasBSDTar
            ? ["-xf", archive.path, "-C", temp.path, "--no-same-owner", "--no-same-permissions"]
            : ["-o", archive.path, "-d", temp.path]
        let extraction = try run(executable: hasBSDTar ? bsdTar : "/usr/bin/unzip", arguments: args)
        guard extraction.status == 0 else {
            throw ArchiveExtractorError.extractionFailed(
                extraction.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // 3) Verifikasi ulang hasil di temp sebelum dipindahkan (defense in depth).
        let written = try fm.subpathsOfDirectory(atPath: temp.path)
        var writtenTotal: Int64 = 0
        for relative in written {
            try validate(entry: relative)
            let full = (temp.path as NSString).appendingPathComponent(relative)
            guard let attrs = try? fm.attributesOfItem(atPath: full),
                  let type = attrs[.type] as? FileAttributeType else { continue }
            if type == .typeSymbolicLink || type == .typeBlockSpecial ||
               type == .typeCharacterSpecial {
                throw ArchiveExtractorError.unsafeEntry(relative)
            }
            writtenTotal += (attrs[.size] as? NSNumber)?.int64Value ?? 0
            guard writtenTotal <= maxTotalUncompressed else {
                throw ArchiveExtractorError.archiveTooLarge(
                    "hasil ekstrak melebihi \(maxTotalUncompressed) byte")
            }
        }

        // 4) Pindahkan hanya entri tingkat atas yang sudah tervalidasi.
        let topLevel = (try? fm.contentsOfDirectory(atPath: temp.path)) ?? []
        guard !topLevel.isEmpty else { throw ArchiveExtractorError.emptyArchive }
        var moved: [URL] = []
        moved.reserveCapacity(topLevel.count)
        for name in topLevel {
            let source = temp.appendingPathComponent(name)
            let target = uniqueDestination(for: name, in: destinationDirectory)
            do {
                try fm.moveItem(at: source, to: target)
                // Gatekeeper hanya memeriksa file yang masih ber-quarantine.
                ExtendedAttributes.copyQuarantine(from: archive, to: target)
                moved.append(target)
            } catch {
                throw ArchiveExtractorError.extractionFailed(error.localizedDescription)
            }
        }
        return moved
    }

    /// Tolak arsip yang jelas-jelas zip bomb SEBELUM ekstraksi: terlalu banyak
    /// entri, total ukuran deklarasi terlalu besar, atau rasio kompresi ekstrem.
    private static func validateArchiveBudget(entryCount: Int, declaredTotal: Int64,
                                              archive: URL) throws {
        guard entryCount <= maxEntries else {
            throw ArchiveExtractorError.archiveTooLarge(
                "\(entryCount) entri (maks \(maxEntries))")
        }
        guard declaredTotal <= maxTotalUncompressed else {
            throw ArchiveExtractorError.archiveTooLarge(
                "total \(declaredTotal) byte (maks \(maxTotalUncompressed))")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: archive.path)
        let archiveSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        if archiveSize > 0, declaredTotal > 1024 * 1024 * 1024,
           declaredTotal / archiveSize > maxCompressionRatio {
            throw ArchiveExtractorError.archiveTooLarge(
                "rasio kompresi \(declaredTotal / archiveSize):1")
        }
    }

    /// Tolak path absolut, drive letter, `..`, backslash (Windows-style), dan
    /// karakter kontrol. Named pipe / symlink sudah ditolak dari daftar tipe.
    private static func validate(entry: String) throws {
        guard !entry.isEmpty,
              !entry.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            throw ArchiveExtractorError.unsafeEntry(String(entry.prefix(80)))
        }
        let normalized = entry.replacingOccurrences(of: "\\", with: "/")
        guard !normalized.hasPrefix("/") else {
            throw ArchiveExtractorError.unsafeEntry(entry)
        }
        if normalized.count >= 2, normalized.dropFirst().first == ":" {
            throw ArchiveExtractorError.unsafeEntry(entry)
        }
        let components = normalized.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.isEmpty, !components.contains(where: { $0 == ".." }) else {
            throw ArchiveExtractorError.unsafeEntry(entry)
        }
    }

    private static func uniqueDestination(for name: String, in directory: URL) -> URL {
        let fm = FileManager.default
        let safe = (name as NSString).lastPathComponent
        var candidate = safe
        let base = (safe as NSString).deletingPathExtension
        let ext = (safe as NSString).pathExtension
        var n = 1
        while fm.fileExists(atPath: directory.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)"
            n += 1
        }
        return directory.appendingPathComponent(candidate)
    }

    /// Jalankan tool dan kumpulkan output sambil berjalan agar pipe 64KB
    /// tidak penuh saat arsip berisi ribuan entri.
    private static func run(executable: String, arguments: [String]) throws -> (output: String, status: Int32) {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw ArchiveExtractorError.toolUnavailable
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        final class OutputBox: @unchecked Sendable { var data = Data() }
        let box = OutputBox()
        let boxLock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            boxLock.lock(); box.data.append(chunk); boxLock.unlock()
        }
        do {
            try process.run()
        } catch {
            pipe.fileHandleForReading.readabilityHandler = nil
            throw ArchiveExtractorError.extractionFailed(error.localizedDescription)
        }
        process.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        boxLock.lock()
        box.data.append(pipe.fileHandleForReading.readDataToEndOfFile())
        let text = String(data: box.data, encoding: .utf8) ?? ""
        boxLock.unlock()
        return (text, process.terminationStatus)
    }
}
