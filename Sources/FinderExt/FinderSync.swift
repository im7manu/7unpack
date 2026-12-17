import Cocoa
import FinderSync

/// Extensión de Finder: añade "7unpack ▸ Descomprimir…" al menú del clic derecho.
/// Está en sandbox, así que no toca los archivos: pasa la orden a la app principal por URL.
@objc(FinderSync)
final class FinderSync: FIFinderSync {
    private static let archiveExts: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz", "tbz2", "xz", "txz",
        "lzma", "zst", "tzst", "lz4", "iso", "cab", "cpio", "xar", "pkg", "lha", "lzh",
        "arj", "z", "jar", "apk", "cbz", "cbr", "cb7", "001", "dmg", "wim", "deb", "rpm",
    ]

    override init() {
        super.init()
        // Vigilar todo el sistema de archivos para que el menú aparezca en cualquier carpeta.
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    private var selection: [URL] {
        FIFinderSyncController.default().selectedItemURLs() ?? []
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems else { return nil }
        let urls = selection
        guard !urls.isEmpty else { return nil }
        let archives = urls.filter { Self.archiveExts.contains($0.pathExtension.lowercased()) }

        let sub = NSMenu(title: "7unpack")
        if !archives.isEmpty {
            sub.addItem(withTitle: "Descomprimir", action: #selector(extractHere(_:)), keyEquivalent: "")
            let folderTitle: String
            if archives.count == 1 {
                folderTitle = "Descomprimir en «\(Self.baseName(archives[0]))/»"
            } else {
                folderTitle = "Descomprimir cada uno en su carpeta"
            }
            sub.addItem(withTitle: folderTitle, action: #selector(extractToFolder(_:)), keyEquivalent: "")
            sub.addItem(withTitle: "Descomprimir en…", action: #selector(extractTo(_:)), keyEquivalent: "")
            if archives.count == 1 {
                sub.addItem(.separator())
                sub.addItem(withTitle: "Ver contenido…", action: #selector(openInApp(_:)), keyEquivalent: "")
            }
            sub.addItem(.separator())
        }
        sub.addItem(withTitle: "Comprimir en ZIP", action: #selector(compressZip(_:)), keyEquivalent: "")
        sub.addItem(withTitle: "Comprimir…", action: #selector(compress(_:)), keyEquivalent: "")

        let menu = NSMenu(title: "")
        let root = NSMenuItem(title: "7unpack", action: nil, keyEquivalent: "")
        root.image = NSImage(systemSymbolName: "archivebox", accessibilityDescription: nil)
        root.submenu = sub
        menu.addItem(root)
        return menu
    }

    @IBAction func extractHere(_ sender: AnyObject?) { send("extractHere") }
    @IBAction func extractToFolder(_ sender: AnyObject?) { send("extractToFolder") }
    @IBAction func extractTo(_ sender: AnyObject?) { send("extractTo") }
    @IBAction func openInApp(_ sender: AnyObject?) { send("open") }
    @IBAction func compressZip(_ sender: AnyObject?) { send("compressZip") }
    @IBAction func compress(_ sender: AnyObject?) { send("compress") }

    private func send(_ action: String) {
        var comps = URLComponents()
        comps.scheme = "sevenunpack"
        comps.host = "run"
        comps.queryItems = [URLQueryItem(name: "action", value: action)]
            + selection.map { URLQueryItem(name: "path", value: $0.path) }
        if let url = comps.url { NSWorkspace.shared.open(url) }
    }

    private static func baseName(_ url: URL) -> String {
        let name = url.lastPathComponent
        for suffix in [".tar.gz", ".tar.bz2", ".tar.xz", ".tar.zst", ".tgz", ".tbz2", ".txz"]
        where name.lowercased().hasSuffix(suffix) {
            return String(name.dropLast(suffix.count))
        }
        return url.deletingPathExtension().lastPathComponent
    }
}
