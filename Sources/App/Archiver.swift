import Foundation

/// Una entrada dentro de un archivo comprimido.
struct ArchiveEntry: Hashable {
    var path: String
    var size: Int64
    var isDirectory: Bool
    var modified: String
}

enum ArchiveError: LocalizedError {
    case passwordRequired
    case wrongPassword
    case toolFailed(String)
    case unsupported(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .passwordRequired: return "El archivo está protegido con contraseña."
        case .wrongPassword: return "Contraseña incorrecta."
        case .toolFailed(let msg): return msg
        case .unsupported(let msg): return msg
        case .cancelled: return "Cancelado."
        }
    }
}

/// Proceso cancelable: guarda el Process en curso para poder terminarlo.
final class CancelToken {
    private let lock = NSLock()
    private var process: Process?
    private(set) var isCancelled = false

    func attach(_ p: Process) {
        lock.lock(); defer { lock.unlock() }
        process = p
        if isCancelled { p.terminate() }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        isCancelled = true
        process?.terminate()
    }
}

enum Archiver {
    // MARK: - Formatos

    static let archiveExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz",
        "lzma", "zst", "tzst", "lz4", "iso", "cab", "cpio", "xar", "pkg", "lha", "lzh",
        "arj", "z", "jar", "apk", "cbz", "cbr", "cb7", "001", "dmg", "wim", "deb", "rpm",
    ]

    private static let tarSuffixes = [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tar.lz4",
                                      ".tar.lzma", ".tar.z", ".tgz", ".tbz", ".tbz2", ".txz", ".tzst", ".tar"]
    private static let singleStreamExts: Set<String> = ["gz", "bz2", "xz", "lzma", "z"]

    static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased())
    }

    static func isTarFamily(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return tarSuffixes.contains { name.hasSuffix($0) }
    }

    /// Un .gz / .bz2 / .xz que comprime un único fichero (no un tar).
    static func isSingleStream(_ url: URL) -> Bool {
        !isTarFamily(url) && singleStreamExts.contains(url.pathExtension.lowercased())
    }

    /// Nombre "limpio" del archivo, sin extensiones de compresión ni de volumen.
    static func baseName(of url: URL) -> String {
        var name = url.lastPathComponent
        let lower = name.lowercased()
        for suffix in tarSuffixes where lower.hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        // archivo.part1.rar / archivo.part01.rar
        if let r = name.range(of: #"\.part0*1\.rar$"#, options: [.regularExpression, .caseInsensitive]) {
            return String(name[..<r.lowerBound])
        }
        // archivo.7z.001 / archivo.zip.001
        if let r = name.range(of: #"\.(7z|zip|rar)\.0*1$"#, options: [.regularExpression, .caseInsensitive]) {
            return String(name[..<r.lowerBound])
        }
        if !url.pathExtension.isEmpty {
            name = (name as NSString).deletingPathExtension
        }
        return name.isEmpty ? "Archivo" : name
    }

    // MARK: - Backend

    /// 7-Zip (si está instalado vía Homebrew) es más completo: RAR5 con contraseña, volúmenes, etc.
    static let sevenZip: URL? = {
        let candidates = ["/opt/homebrew/bin/7zz", "/usr/local/bin/7zz",
                          "/opt/homebrew/bin/7z", "/usr/local/bin/7z"]
        return candidates.map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    static let bsdtar = URL(fileURLWithPath: "/usr/bin/bsdtar")
    static let gzip = URL(fileURLWithPath: "/usr/bin/gzip")

    static var backendDescription: String {
        sevenZip != nil ? "7-Zip + libarchive" : "libarchive (integrado en macOS)"
    }

    private static func useSevenZip(for url: URL) -> Bool {
        sevenZip != nil && !isTarFamily(url)
    }

    // MARK: - Listar

    static func list(_ archive: URL, password: String?) throws -> [ArchiveEntry] {
        if isSingleStream(archive) {
            let size = (try? archive.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return [ArchiveEntry(path: baseName(of: archive), size: Int64(size), isDirectory: false, modified: "")]
        }
        if useSevenZip(for: archive), let sz = sevenZip {
            let r = try run(sz, ["l", "-slt", "-ba", "-p\(password ?? "")", archive.path])
            try checkPasswordErrors(r.output)
            guard r.status == 0 else { throw ArchiveError.toolFailed(cleanError(r.output)) }
            return parseSevenZipList(r.output)
        }
        let args = ["--passphrase", bsdtarPassphrase(password), "-tvf", archive.path]
        let r = try run(bsdtar, args)
        try checkPasswordErrors(r.output)
        guard r.status == 0 else { throw ArchiveError.toolFailed(cleanError(r.output)) }
        return parseBsdtarList(r.output)
    }

    private static func parseSevenZipList(_ out: String) -> [ArchiveEntry] {
        var entries: [ArchiveEntry] = []
        var cur: [String: String] = [:]
        func flush() {
            if let path = cur["Path"] {
                let attrs = cur["Attributes"] ?? ""
                let isDir = cur["Folder"] == "+" || attrs.hasPrefix("D")
                entries.append(ArchiveEntry(path: path, size: Int64(cur["Size"] ?? "") ?? 0,
                                            isDirectory: isDir, modified: cur["Modified"] ?? ""))
            }
            cur = [:]
        }
        for line in out.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { flush(); continue }
            if let eq = line.range(of: " = ") {
                cur[String(line[..<eq.lowerBound])] = String(line[eq.upperBound...])
            }
        }
        flush()
        return entries
    }

    private static let bsdtarLine = try! NSRegularExpression(
        pattern: #"^(\S+)\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\S+\s+\d+\s+[\d:]+)\s(.*)$"#)

    private static func parseBsdtarList(_ out: String) -> [ArchiveEntry] {
        out.split(separator: "\n").compactMap { sub in
            let line = String(sub)
            let ns = line as NSString
            guard let m = bsdtarLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
            let perms = ns.substring(with: m.range(at: 1))
            var path = ns.substring(with: m.range(at: 4))
            if perms.hasPrefix("l"), let arrow = path.range(of: " -> ") { path = String(path[..<arrow.lowerBound]) }
            let isDir = perms.hasPrefix("d") || path.hasSuffix("/")
            while path.hasSuffix("/") { path.removeLast() }
            return ArchiveEntry(path: path, size: Int64(ns.substring(with: m.range(at: 2))) ?? 0,
                                isDirectory: isDir, modified: ns.substring(with: m.range(at: 3)))
        }
    }

    // MARK: - Extraer

    enum ExtractMode {
        /// Si el archivo contiene un único elemento en la raíz, se deja tal cual; si no, se crea carpeta.
        case smart
        /// Siempre en una carpeta con el nombre del archivo.
        case intoFolder
    }

    /// Extrae `archive` dentro de `destination` y devuelve la URL del resultado (carpeta o fichero).
    static func extract(_ archive: URL, to destination: URL, mode: ExtractMode, password: String?,
                        only members: [String] = [], token: CancelToken,
                        progress: @escaping (Double?, String) -> Void) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        // Se extrae primero en una carpeta temporal oculta dentro del destino (mismo volumen: mover es instantáneo).
        let tmp = destination.appendingPathComponent(".7unpack-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        var keepTmp = false
        defer { if !keepTmp { try? fm.removeItem(at: tmp) } }

        if isSingleStream(archive) {
            let outFile = tmp.appendingPathComponent(baseName(of: archive))
            progress(nil, outFile.lastPathComponent)
            try runToFile(gzip, ["-dc", archive.path], output: outFile, token: token)
        } else if useSevenZip(for: archive), let sz = sevenZip {
            let total = 100.0
            var args = ["x", "-y", "-bsp1", "-bso1", "-bse1", "-p\(password ?? "")", "-o\(tmp.path)", archive.path]
            args += members
            let r = try run(sz, args, token: token) { chunk in
                // 7-Zip imprime " 42% 12 - ruta/fichero"
                if let pct = lastMatch(#"(\d{1,3})%"#, in: chunk), let v = Double(pct) {
                    let file = lastMatch(#"\d+%\s*(?:\d+\s*-\s*)?([^\r\n\u{8}]+)"#, in: chunk) ?? ""
                    progress(min(v / total, 1), file.trimmingCharacters(in: .whitespaces))
                }
            }
            if token.isCancelled { throw ArchiveError.cancelled }
            try checkPasswordErrors(r.output)
            guard r.status == 0 else { throw ArchiveError.toolFailed(cleanError(r.output)) }
        } else {
            // Contar entradas para tener progreso real.
            let total = (try? list(archive, password: password).count) ?? 0
            var done = 0
            var args = ["--passphrase", bsdtarPassphrase(password), "-xvf", archive.path, "-C", tmp.path]
            args += members
            let r = try run(bsdtar, args, token: token) { chunk in
                for line in chunk.split(separator: "\n") where line.hasPrefix("x ") {
                    done += 1
                    let name = String(line.dropFirst(2))
                    progress(total > 0 ? min(Double(done) / Double(total), 1) : nil, name)
                }
            }
            if token.isCancelled { throw ArchiveError.cancelled }
            try checkPasswordErrors(r.output)
            guard r.status == 0 else { throw ArchiveError.toolFailed(cleanError(r.output)) }
        }

        // Limpieza de basura típica de zips creados en Mac.
        try? fm.removeItem(at: tmp.appendingPathComponent("__MACOSX"))

        let items = try fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent != ".DS_Store" }
        if items.isEmpty { throw ArchiveError.toolFailed("El archivo está vacío o no se pudo extraer nada.") }

        if !members.isEmpty {
            // Extracción parcial: los elementos van directamente al destino.
            var last = destination
            for item in items {
                let target = uniqueURL(destination.appendingPathComponent(item.lastPathComponent))
                try fm.moveItem(at: item, to: target)
                last = target
            }
            return items.count == 1 ? last : destination
        }

        if mode == .smart && items.count == 1 {
            let target = uniqueURL(destination.appendingPathComponent(items[0].lastPathComponent))
            try fm.moveItem(at: items[0], to: target)
            return target
        }
        let folder = uniqueURL(destination.appendingPathComponent(baseName(of: archive), isDirectory: true))
        try fm.moveItem(at: tmp, to: folder)
        keepTmp = true
        return folder
    }

    // MARK: - Comprimir

    enum CompressFormat: String, CaseIterable, Identifiable {
        case zip, sevenZip = "7z", tarGz = "tar.gz", tarXz = "tar.xz"
        var id: String { rawValue }
        var label: String {
            switch self {
            case .zip: return "ZIP (compatible con todo)"
            case .sevenZip: return "7Z (más compresión)"
            case .tarGz: return "TAR.GZ"
            case .tarXz: return "TAR.XZ"
            }
        }
    }

    static func compress(_ items: [URL], to output: URL, format: CompressFormat, token: CancelToken,
                         progress: @escaping (Double?, String) -> Void) throws -> URL {
        guard let parent = items.first?.deletingLastPathComponent() else {
            throw ArchiveError.unsupported("No hay nada que comprimir.")
        }
        let target = uniqueURL(output)
        let total = items.reduce(0) { $0 + countFiles($1) }
        var done = 0
        var args = ["-a", "-cvf", target.path, "--exclude", ".DS_Store", "--exclude", "__MACOSX"]
        if format == .zip { args += ["--options", "zip:compression=deflate"] }
        args += ["-C", parent.path] + items.map { $0.lastPathComponent }
        let r = try run(bsdtar, args, token: token) { chunk in
            for line in chunk.split(separator: "\n") where line.hasPrefix("a ") {
                done += 1
                progress(total > 0 ? min(Double(done) / Double(total), 1) : nil, String(line.dropFirst(2)))
            }
        }
        if token.isCancelled {
            try? FileManager.default.removeItem(at: target)
            throw ArchiveError.cancelled
        }
        guard r.status == 0 else {
            try? FileManager.default.removeItem(at: target)
            throw ArchiveError.toolFailed(cleanError(r.output))
        }
        return target
    }

    private static func countFiles(_ url: URL) -> Int {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return 1 }
        let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
        var n = 1
        while e?.nextObject() != nil { n += 1 }
        return n
    }

    // MARK: - Utilidades

    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let name = url.lastPathComponent
        // Respeta extensiones dobles: "datos.tar.gz" -> "datos 2.tar.gz"
        var stem = name, ext = ""
        if let dot = name.firstIndex(of: "."), dot != name.startIndex {
            stem = String(name[..<dot]); ext = String(name[dot...])
        }
        var i = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem) \(i)\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            i += 1
        }
    }

    /// bsdtar sin --passphrase se queda pidiendo la contraseña en bucle si no hay terminal.
    /// Con una contraseña centinela falla limpio ("Incorrect passphrase") y la app la pide al usuario.
    private static func bsdtarPassphrase(_ pw: String?) -> String {
        if let pw, !pw.isEmpty { return pw }
        return "\u{1}7unpack-no-password"
    }

    private static func checkPasswordErrors(_ out: String) throws {
        let l = out.lowercased()
        if l.contains("wrong password") || l.contains("incorrect passphrase") { throw ArchiveError.wrongPassword }
        if l.contains("encrypted file is unsupported") || l.contains("encryption is not supported") {
            throw ArchiveError.unsupported("Este archivo usa un cifrado que libarchive no soporta. Instala 7-Zip con: brew install sevenzip")
        }
        if l.contains("passphrase required") || l.contains("can not open encrypted archive")
            || l.contains("enter password") {
            throw ArchiveError.passwordRequired
        }
    }

    private static func cleanError(_ out: String) -> String {
        let lines = out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("x ") && !$0.hasPrefix("a ") }
        let interesting = lines.filter { $0.lowercased().contains("error") || $0.hasPrefix("bsdtar:") }
        let msg = (interesting.isEmpty ? lines.suffix(3) : interesting.suffix(4)).joined(separator: "\n")
        return msg.isEmpty ? "No se pudo procesar el archivo." : msg.replacingOccurrences(of: "bsdtar: ", with: "")
    }

    private static func lastMatch(_ pattern: String, in s: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = s as NSString
        guard let m = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).last,
              m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    struct RunResult { var status: Int32; var output: String }

    /// Ejecuta una herramienta y devuelve su salida combinada (stdout+stderr).
    @discardableResult
    static func run(_ tool: URL, _ args: [String], token: CancelToken? = nil,
                    onChunk: ((String) -> Void)? = nil) throws -> RunResult {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        var data = Data()
        let lock = NSLock()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty else { return }
            lock.lock(); data.append(d); lock.unlock()
            if let onChunk, let s = String(data: d, encoding: .utf8) { onChunk(s) }
        }
        try p.run()
        token?.attach(p)
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock(); data.append(rest); lock.unlock()
        return RunResult(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    private static func runToFile(_ tool: URL, _ args: [String], output: URL, token: CancelToken) throws {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.standardOutput = handle
        let err = Pipe()
        p.standardError = err
        try p.run()
        token.attach(p)
        p.waitUntilExit()
        if token.isCancelled { throw ArchiveError.cancelled }
        if p.terminationStatus != 0 {
            let msg = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw ArchiveError.toolFailed(msg.isEmpty ? "No se pudo descomprimir." : msg)
        }
    }
}
