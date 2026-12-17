import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Nodo del árbol de contenido del archivo.
final class Node: Identifiable, Hashable {
    let id: String          // ruta completa dentro del archivo
    let name: String
    var isDirectory: Bool
    var size: Int64
    var modified: String
    var childMap: [String: Node] = [:]

    init(id: String, name: String, isDirectory: Bool, size: Int64 = 0, modified: String = "") {
        self.id = id; self.name = name; self.isDirectory = isDirectory; self.size = size; self.modified = modified
    }

    var children: [Node]? {
        guard isDirectory else { return nil }
        return childMap.values.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    var totalSize: Int64 { isDirectory ? childMap.values.reduce(0) { $0 + $1.totalSize } : size }

    static func == (a: Node, b: Node) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static func tree(from entries: [ArchiveEntry]) -> [Node] {
        let root = Node(id: "", name: "", isDirectory: true)
        for e in entries {
            let parts = e.path.split(separator: "/").map(String.init).filter { $0 != "." && !$0.isEmpty }
            guard !parts.isEmpty else { continue }
            var cur = root
            for (i, part) in parts.enumerated() {
                let path = parts[0...i].joined(separator: "/")
                let last = i == parts.count - 1
                if let existing = cur.childMap[part] {
                    if last { existing.isDirectory = existing.isDirectory || e.isDirectory; existing.size = e.size; existing.modified = e.modified }
                    cur = existing
                } else {
                    let n = Node(id: path, name: part, isDirectory: last ? e.isDirectory : true,
                                 size: last ? e.size : 0, modified: last ? e.modified : "")
                    cur.childMap[part] = n
                    cur = n
                }
            }
        }
        return root.children ?? []
    }
}

@MainActor
final class BrowserModel: ObservableObject {
    @Published var archive: URL?
    @Published var roots: [Node] = []
    @Published var entryCount = 0
    @Published var totalSize: Int64 = 0
    @Published var loading = false
    @Published var error: String?
    @Published var needsPassword = false
    @Published var selection = Set<String>()
    var password: String?

    func open(_ url: URL) {
        archive = url
        roots = []; selection = []; error = nil; needsPassword = false; password = nil
        load()
    }

    func load() {
        guard let url = archive else { return }
        loading = true
        let pw = password
        Task.detached {
            let result = Result { try Archiver.list(url, password: pw) }
            await MainActor.run {
                self.loading = false
                switch result {
                case .success(let entries):
                    self.roots = Node.tree(from: entries)
                    self.entryCount = entries.filter { !$0.isDirectory }.count
                    self.totalSize = entries.reduce(0) { $0 + $1.size }
                    self.needsPassword = false
                case .failure(ArchiveError.passwordRequired), .failure(ArchiveError.wrongPassword):
                    self.needsPassword = true
                case .failure(let e):
                    self.error = e.localizedDescription
                }
            }
        }
    }

    func close() {
        archive = nil; roots = []; selection = []; error = nil; needsPassword = false
    }

    func extract(to dest: URL, mode: Archiver.ExtractMode, onlySelection: Bool) {
        guard let a = archive else { return }
        let members = onlySelection ? Array(selection) : []
        JobManager.shared.add(Job(kind: .extract(archive: a, destination: dest, mode: mode, members: members),
                                  password: password))
    }
}

struct BrowserView: View {
    @ObservedObject var model: BrowserModel
    @State private var dropTargeted = false
    @State private var password = ""

    var body: some View {
        Group {
            if let archive = model.archive {
                archiveView(archive)
            } else {
                dropZone
            }
        }
        .frame(minWidth: 620, minHeight: 420)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
    }

    // MARK: Pantalla inicial

    private var dropZone: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96)
            Text("7unpack").font(.largeTitle.weight(.semibold))
            Text("Arrastra aquí un archivo comprimido para abrirlo,\no cualquier archivo o carpeta para comprimirlo.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button { AppDelegate.shared?.openArchivePanel() } label: {
                    Label("Abrir archivo…", systemImage: "doc.zipper")
                }.keyboardShortcut("o")
                Button { AppDelegate.shared?.compressPanel() } label: {
                    Label("Comprimir…", systemImage: "archivebox")
                }
            }.controlSize(.large)
            Text("Formatos: ZIP, RAR, 7Z, TAR, GZ, BZ2, XZ, ISO, CAB, CPIO, XAR…  ·  Motor: \(Archiver.backendDescription)")
                .font(.caption).foregroundStyle(.tertiary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                .foregroundStyle(dropTargeted ? Color.accentColor : Color.secondary.opacity(0.3))
                .padding(16)
        )
    }

    // MARK: Contenido del archivo

    private func archiveView(_ archive: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: archive.path)).resizable().frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(archive.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(model.loading ? "Leyendo…" :
                            "\(model.entryCount) archivos · \(ByteCountFormatter.string(fromByteCount: model.totalSize, countStyle: .file)) sin comprimir")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { model.close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("Cerrar archivo")
            }
            .padding(12)
            Divider()

            if model.loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.needsPassword {
                passwordPrompt
            } else if let err = model.error {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                    Text(err).multilineTextAlignment(.center).textSelection(.enabled)
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(model.roots, children: \.children, selection: $model.selection) {
                    TableColumn("Nombre") { node in
                        HStack(spacing: 6) {
                            Image(nsImage: icon(for: node)).resizable().frame(width: 16, height: 16)
                            Text(node.name).lineLimit(1)
                        }
                    }
                    TableColumn("Tamaño") { node in
                        Text(ByteCountFormatter.string(fromByteCount: node.totalSize, countStyle: .file))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }.width(min: 70, ideal: 90, max: 120)
                    TableColumn("Modificado") { node in
                        Text(node.modified).foregroundStyle(.secondary)
                    }.width(min: 90, ideal: 140, max: 200)
                }
            }

            Divider()
            HStack {
                if !model.selection.isEmpty {
                    Text("\(model.selection.count) seleccionados").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !model.selection.isEmpty {
                    Button("Extraer selección…") { chooseDestination(onlySelection: true) }
                }
                Button("Extraer en…") { chooseDestination(onlySelection: false) }
                Button("Extraer aquí") {
                    model.extract(to: archive.deletingLastPathComponent(), mode: .intoFolder, onlySelection: false)
                }
                .keyboardShortcut(.defaultAction)
            }
            .disabled(model.loading || model.needsPassword || model.error != nil)
            .padding(12)
        }
    }

    private var passwordPrompt: some View {
        VStack(spacing: 12) {
            Image(systemName: "lock.fill").font(.largeTitle).foregroundStyle(.secondary)
            Text(model.password == nil ? "Este archivo está protegido con contraseña." : "Contraseña incorrecta.")
            HStack {
                SecureField("Contraseña", text: $password).textFieldStyle(.roundedBorder).frame(width: 220)
                    .onSubmit(unlock)
                Button("Abrir", action: unlock).disabled(password.isEmpty)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func unlock() {
        guard !password.isEmpty else { return }
        model.password = password
        password = ""
        model.load()
    }

    private func icon(for node: Node) -> NSImage {
        if node.isDirectory { return NSWorkspace.shared.icon(for: .folder) }
        let ext = (node.name as NSString).pathExtension
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)
    }

    private func chooseDestination(onlySelection: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Extraer aquí"
        panel.directoryURL = model.archive?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        model.extract(to: dest, mode: .intoFolder, onlySelection: onlySelection)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var urls: [URL] = []
        let group = DispatchGroup()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            if urls.count == 1, let u = urls.first, Archiver.isArchive(u) {
                model.open(u)
            } else if !urls.isEmpty {
                AppDelegate.shared?.askCompress(urls)
            }
        }
        return true
    }
}

/// Hoja para elegir nombre y formato al comprimir.
struct CompressSheet: View {
    let items: [URL]
    var onDone: (String, Archiver.CompressFormat) -> Void
    var onCancel: () -> Void
    @State private var name: String
    @State private var format: Archiver.CompressFormat = .zip

    init(items: [URL], onDone: @escaping (String, Archiver.CompressFormat) -> Void, onCancel: @escaping () -> Void) {
        self.items = items; self.onDone = onDone; self.onCancel = onCancel
        let defaultName = items.count == 1
            ? (items[0].lastPathComponent as NSString).deletingPathExtension
            : items[0].deletingLastPathComponent().lastPathComponent
        _name = State(initialValue: defaultName.isEmpty ? "Archivo" : defaultName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Comprimir \(items.count == 1 ? "«\(items[0].lastPathComponent)»" : "\(items.count) elementos")")
                .font(.headline)
            Form {
                TextField("Nombre:", text: $name)
                Picker("Formato:", selection: $format) {
                    ForEach(Archiver.CompressFormat.allCases) { Text($0.label).tag($0) }
                }
            }
            Text("Se guardará junto a los originales como «\(name).\(format.rawValue)».")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancelar", action: onCancel).keyboardShortcut(.cancelAction)
                Button("Comprimir") { onDone(name, format) }.keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}
