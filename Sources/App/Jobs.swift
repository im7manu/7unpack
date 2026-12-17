import AppKit
import SwiftUI

/// Una tarea de extracción o compresión en segundo plano.
@MainActor
final class Job: ObservableObject, Identifiable {
    enum Kind {
        case extract(archive: URL, destination: URL, mode: Archiver.ExtractMode, members: [String])
        case compress(items: [URL], output: URL, format: Archiver.CompressFormat)
    }
    enum State: Equatable {
        case running, needsPassword(retry: Bool), done(URL), failed(String), cancelled
    }

    let id = UUID()
    let kind: Kind
    @Published var state: State = .running
    @Published var progress: Double?
    @Published var currentFile = ""
    var password: String?
    private var token = CancelToken()

    init(kind: Kind, password: String? = nil) {
        self.kind = kind
        self.password = password
    }

    var title: String {
        switch kind {
        case .extract(let a, _, _, _): return "Descomprimiendo \(a.lastPathComponent)"
        case .compress(_, let o, _): return "Comprimiendo \(o.lastPathComponent)"
        }
    }

    var isFinished: Bool {
        switch state {
        case .done, .cancelled: return true
        default: return false
        }
    }

    func start(onFinish: @escaping (Job) -> Void) {
        state = .running
        progress = nil
        token = CancelToken()
        let token = self.token
        let kind = self.kind
        let password = self.password
        let report: (Double?, String) -> Void = { [weak self] p, file in
            Task { @MainActor in
                self?.progress = p
                if !file.isEmpty { self?.currentFile = file }
            }
        }
        Task.detached(priority: .userInitiated) {
            let result: Result<URL, Error>
            do {
                switch kind {
                case .extract(let a, let d, let m, let members):
                    result = .success(try Archiver.extract(a, to: d, mode: m, password: password,
                                                           only: members, token: token, progress: report))
                case .compress(let items, let out, let f):
                    result = .success(try Archiver.compress(items, to: out, format: f, token: token, progress: report))
                }
            } catch {
                result = .failure(error)
            }
            await MainActor.run {
                switch result {
                case .success(let url):
                    self.progress = 1
                    self.state = .done(url)
                case .failure(let error as ArchiveError):
                    switch error {
                    case .passwordRequired: self.state = .needsPassword(retry: false)
                    case .wrongPassword:
                        self.state = .needsPassword(retry: !(password ?? "").isEmpty)
                    case .cancelled: self.state = .cancelled
                    default: self.state = .failed(error.localizedDescription)
                    }
                case .failure(let error):
                    self.state = .failed(error.localizedDescription)
                }
                onFinish(self)
            }
        }
    }

    func cancel() { token.cancel() }
}

@MainActor
final class JobManager: ObservableObject {
    static let shared = JobManager()

    @Published var jobs: [Job] = []
    /// true si la app se abrió sólo para una acción del menú contextual: al terminar, se cierra sola.
    var quitWhenIdle = false
    var revealInFinder = true
    private var window: NSWindow?

    func add(_ job: Job) {
        jobs.append(job)
        showWindow()
        job.start { [weak self] in self?.finished($0) }
    }

    func retry(_ job: Job, password: String) {
        job.password = password
        job.start { [weak self] in self?.finished($0) }
    }

    func remove(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
        closeIfIdle()
    }

    private func finished(_ job: Job) {
        if case .done(let url) = job.state {
            if revealInFinder { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, case .done = job.state else { return }
                self.remove(job)
            }
        } else if case .cancelled = job.state {
            remove(job)
        } else {
            // Contraseña o error: traemos la ventana al frente para que el usuario lo vea.
            showWindow()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func closeIfIdle() {
        guard jobs.isEmpty else { return }
        window?.orderOut(nil)
        if quitWhenIdle && !(AppDelegate.shared?.hasVisibleBrowser ?? false) {
            NSApp.terminate(nil)
        }
    }

    func showWindow() {
        if window == nil {
            let host = NSHostingController(rootView: JobsView().environmentObject(self))
            let w = NSPanel(contentViewController: host)
            w.title = "7unpack"
            w.styleMask = [.titled, .closable, .utilityWindow]
            w.isFloatingPanel = true
            w.hidesOnDeactivate = false
            w.isReleasedWhenClosed = false
            w.setContentSize(NSSize(width: 440, height: 120))
            w.center()
            window = w
        }
        window?.orderFrontRegardless()
    }
}

struct JobsView: View {
    @EnvironmentObject var manager: JobManager

    var body: some View {
        VStack(spacing: 0) {
            ForEach(manager.jobs) { job in
                JobRow(job: job)
                if job.id != manager.jobs.last?.id { Divider() }
            }
        }
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct JobRow: View {
    @ObservedObject var job: Job
    @EnvironmentObject var manager: JobManager
    @State private var password = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 6) {
                Text(job.title).font(.headline).lineLimit(1).truncationMode(.middle)
                content
            }
        }
        .padding(14)
    }

    @ViewBuilder private var content: some View {
        switch job.state {
        case .running:
            HStack {
                if let p = job.progress {
                    ProgressView(value: p)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Button { job.cancel() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).help("Cancelar")
            }
            Text(job.currentFile.isEmpty ? "Preparando…" : job.currentFile)
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        case .needsPassword(let retry):
            Text(retry ? "Contraseña incorrecta. Inténtalo de nuevo:" : "Este archivo está protegido. Introduce la contraseña:")
                .font(.callout).foregroundStyle(retry ? .red : .primary)
            HStack {
                SecureField("Contraseña", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                Button("Cancelar") { manager.remove(job) }
                Button("Descomprimir", action: submit).keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty)
            }
        case .done:
            Label("Hecho", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed(let msg):
            Text(msg).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cerrar") { manager.remove(job) }.keyboardShortcut(.defaultAction)
            }
        case .cancelled:
            Text("Cancelado").foregroundStyle(.secondary)
        }
    }

    private func submit() {
        guard !password.isEmpty else { return }
        manager.retry(job, password: password)
        password = ""
    }
}
