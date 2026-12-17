import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    static weak var shared: AppDelegate?

    private var browserWindow: NSWindow?
    private let browser = BrowserModel()
    private var handledOpenRequest = false

    var hasVisibleBrowser: Bool { browserWindow?.isVisible ?? false }

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = buildMenu()
        // Esquema propio que usa la extensión de Finder: sevenunpack://run?action=...&path=...
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleURLEvent(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        // Si no nos han lanzado para una acción concreta, mostramos la ventana principal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            if !self.handledOpenRequest { self.showBrowser() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showBrowser() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        JobManager.shared.jobs.isEmpty
    }

    // Archivos abiertos con doble clic / arrastrados al Dock / "Abrir con".
    func application(_ application: NSApplication, open urls: [URL]) {
        handledOpenRequest = true
        let files = urls.filter(\.isFileURL)
        if let first = files.first(where: Archiver.isArchive) {
            showBrowser()
            browser.open(first)
        } else if !files.isEmpty {
            showBrowser()
            askCompress(files)
        }
    }

    // MARK: - Acciones desde Finder

    @objc func handleURLEvent(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let s = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let comps = URLComponents(string: s) else { return }
        let firstRequest = !handledOpenRequest
        handledOpenRequest = true
        let items = comps.queryItems ?? []
        let action = items.first { $0.name == "action" }?.value ?? ""
        let paths = items.filter { $0.name == "path" }.compactMap(\.value).map { URL(fileURLWithPath: $0) }
        if firstRequest && !hasVisibleBrowser { JobManager.shared.quitWhenIdle = true }
        perform(action: action, on: paths)
    }

    func perform(action: String, on urls: [URL]) {
        let archives = urls.filter(Archiver.isArchive)
        switch action {
        case "extractHere", "extractToFolder":
            let mode: Archiver.ExtractMode = action == "extractHere" ? .smart : .intoFolder
            for a in archives {
                JobManager.shared.add(Job(kind: .extract(archive: a, destination: a.deletingLastPathComponent(),
                                                         mode: mode, members: [])))
            }
        case "extractTo":
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Descomprimir aquí"
            panel.message = "Elige dónde descomprimir"
            panel.directoryURL = archives.first?.deletingLastPathComponent()
            if panel.runModal() == .OK, let dest = panel.url {
                for a in archives {
                    JobManager.shared.add(Job(kind: .extract(archive: a, destination: dest, mode: .intoFolder, members: [])))
                }
            } else if JobManager.shared.quitWhenIdle && !hasVisibleBrowser {
                NSApp.terminate(nil)
            }
        case "open":
            JobManager.shared.quitWhenIdle = false
            showBrowser()
            if let a = archives.first { browser.open(a) }
        case "compress":
            JobManager.shared.quitWhenIdle = JobManager.shared.quitWhenIdle && !hasVisibleBrowser
            NSApp.activate(ignoringOtherApps: true)
            askCompress(urls)
        case "compressZip":
            guard let first = urls.first else { return }
            let name = urls.count == 1 ? Archiver.baseName(of: first) : "Archivo"
            let out = first.deletingLastPathComponent().appendingPathComponent("\(name).zip")
            JobManager.shared.add(Job(kind: .compress(items: urls, output: out, format: .zip)))
        default:
            break
        }
    }

    // MARK: - Servicios de macOS (alternativa al menú de la extensión)

    @objc func serviceExtractHere(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        servicePerform("extractHere", pboard)
    }

    @objc func serviceExtractToFolder(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        servicePerform("extractToFolder", pboard)
    }

    @objc func serviceCompress(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        servicePerform("compress", pboard)
    }

    private func servicePerform(_ action: String, _ pboard: NSPasteboard) {
        let urls = (pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        let firstRequest = !handledOpenRequest
        handledOpenRequest = true
        if firstRequest && !hasVisibleBrowser { JobManager.shared.quitWhenIdle = true }
        perform(action: action, on: urls)
    }

    // MARK: - Ventanas

    func showBrowser() {
        if browserWindow == nil {
            let host = NSHostingController(rootView: BrowserView(model: browser))
            let w = NSWindow(contentViewController: host)
            w.title = "7unpack"
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.setContentSize(NSSize(width: 720, height: 480))
            w.setFrameAutosaveName("BrowserWindow")
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            browserWindow = w
        }
        JobManager.shared.quitWhenIdle = false
        browserWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openArchivePanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Elige un archivo comprimido"
        if panel.runModal() == .OK, let url = panel.url {
            showBrowser()
            browser.open(url)
        }
    }

    @objc func compressPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "Comprimir"
        panel.message = "Elige archivos o carpetas para comprimir (deben estar en la misma carpeta)"
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            askCompress(panel.urls)
        }
    }

    func askCompress(_ urls: [URL]) {
        let sheetWindow = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        func finish() {
            if let parent = sheetWindow.sheetParent { parent.endSheet(sheetWindow) } else { sheetWindow.close() }
        }
        let view = CompressSheet(items: urls, onDone: { name, format in
            finish()
            let out = urls[0].deletingLastPathComponent().appendingPathComponent("\(name).\(format.rawValue)")
            JobManager.shared.add(Job(kind: .compress(items: urls, output: out, format: format)))
        }, onCancel: {
            finish()
            if JobManager.shared.quitWhenIdle && JobManager.shared.jobs.isEmpty && !self.hasVisibleBrowser {
                NSApp.terminate(nil)
            }
        })
        sheetWindow.contentViewController = NSHostingController(rootView: view)
        if let parent = browserWindow, parent.isVisible {
            parent.beginSheet(sheetWindow)
        } else {
            sheetWindow.title = "Comprimir"
            sheetWindow.isReleasedWhenClosed = false
            sheetWindow.center()
            sheetWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    @objc func showAbout() {
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: "Descompresor para macOS.\nMotor: \(Archiver.backendDescription)"),
        ])
    }

    // MARK: - Menú

    private func buildMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Acerca de 7unpack", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(.separator())
        let services = NSMenuItem(title: "Servicios", action: nil, keyEquivalent: "")
        services.submenu = NSMenu()
        NSApp.servicesMenu = services.submenu
        appMenu.addItem(services)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Ocultar 7unpack", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Salir de 7unpack", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "Archivo")
        fileMenu.addItem(withTitle: "Abrir archivo comprimido…", action: #selector(openArchivePanel), keyEquivalent: "o")
        fileMenu.addItem(withTitle: "Comprimir…", action: #selector(compressPanel), keyEquivalent: "n")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Cerrar ventana", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edición")
        editMenu.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let winItem = NSMenuItem()
        let winMenu = NSMenu(title: "Ventana")
        winMenu.addItem(withTitle: "Minimizar", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        winItem.submenu = winMenu
        NSApp.windowsMenu = winMenu
        main.addItem(winItem)
        return main
    }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
