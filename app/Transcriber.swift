import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Job: Identifiable {
    enum State { case receiving, waiting, running(Double), done(URL, String?), failed(String) }
    let id = UUID()
    var name: String
    var source: URL?
    var state: State = .waiting
    // Set for files handed over by another app (e.g. Voice Memos): they have no folder of their own.
    var inbox: URL?

    init(source: URL) { name = source.lastPathComponent; self.source = source }
    init(inbox: URL) { name = "Aufnahme"; self.inbox = inbox; state = .receiving }
}

struct WorkerEvent: Decodable {
    let event: String
    let index: Int
    let value: Double?
    let output: String?
    let warning: String?
    let message: String?
}

@MainActor
final class Transcriber: ObservableObject {
    static let shared = Transcriber()
    @Published var jobs: [Job] = []
    @Published var isRunning = false
    @AppStorage("language") var language = "auto"
    @AppStorage("clean") var clean = false
    @AppStorage("timestamps") var timestamps = false
    @AppStorage("speakers") var speakers = false
    static let transcriptsFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Transcripts")
    private var process: Process?
    private var cancelled = false

    func add(_ urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        jobs.append(contentsOf: files.map { Job(source: $0) })
        startNextBatch()
    }

    func receive(_ promise: NSFilePromiseReceiver) {
        let inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("Transcriber-\(UUID().uuidString)", isDirectory: true)
        let job = Job(inbox: inbox)
        jobs.append(job)
        do { try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true) } catch {
            setState(job.id, .failed("Aufnahme konnte nicht übernommen werden"))
            return
        }
        let id = job.id
        promise.receivePromisedFiles(atDestination: inbox, options: [:], operationQueue: .main) { url, error in
            MainActor.assumeIsolated { Transcriber.shared.received(url, error: error, id: id) }
        }
    }

    private func received(_ url: URL, error: Error?, id: UUID) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            return
        }
        guard case .receiving = jobs[i].state else { return }
        if let error {
            setState(id, .failed("Aufnahme konnte nicht übernommen werden: \(error.localizedDescription)"))
            return
        }
        jobs[i].name = url.lastPathComponent
        jobs[i].source = url
        jobs[i].state = .waiting
        startNextBatch()
    }

    func cancel() {
        cancelled = true
        process?.terminate()
    }

    func clearFinished() {
        jobs.removeAll {
            switch $0.state {
            case .done, .failed, .receiving: return true
            default: return false
            }
        }
    }

    private func setState(_ id: UUID, _ state: Job.State) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].state = state
        switch state {
        case .done, .failed:
            if let inbox = jobs[i].inbox { try? FileManager.default.removeItem(at: inbox) }
        default: break
        }
    }

    // One worker per batch: the model leaves memory as soon as the queue is empty.
    private func startNextBatch() {
        guard !isRunning else { return }
        let waiting = jobs.filter { if case .waiting = $0.state { return true } else { return false } }
        guard let first = waiting.first else { return }
        let batch = waiting.filter { ($0.inbox == nil) == (first.inbox == nil) }
        let root = Bundle.main.object(forInfoDictionaryKey: "ToolDirectory") as? String ?? ""
        let worker = Process()
        worker.executableURL = URL(fileURLWithPath: root + "/.venv/bin/python")
        var arguments = [root + "/transcribe.py", "--events", "--language", language]
        if clean { arguments.append("--clean") }
        if speakers { arguments.append("--speakers") } else if timestamps { arguments.append("--timestamps") }
        if first.inbox != nil { arguments += ["--output-dir", Self.transcriptsFolder.path] }
        worker.arguments = arguments + ["--"] + batch.compactMap(\.source?.path)
        let pipe = Pipe()
        worker.standardOutput = pipe
        worker.standardError = FileHandle.nullDevice
        do { try worker.run() } catch {
            batch.forEach { setState($0.id, .failed("Script nicht gefunden: \(root)")) }
            return
        }
        process = worker
        isRunning = true
        cancelled = false
        let ids = batch.map(\.id)
        Task {
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    if let event = try? JSONDecoder().decode(WorkerEvent.self, from: Data(line.utf8)),
                       ids.indices.contains(event.index) {
                        handle(event, id: ids[event.index])
                    }
                }
            } catch {}
            for job in jobs where ids.contains(job.id) {
                switch job.state {
                case .waiting, .running:
                    setState(job.id, .failed(cancelled ? "Abgebrochen" : "Transkription unerwartet beendet"))
                default: break
                }
            }
            process = nil
            isRunning = false
            startNextBatch()
        }
    }

    private func handle(_ event: WorkerEvent, id: UUID) {
        switch event.event {
        case "progress": setState(id, .running(event.value ?? 0))
        case "done": setState(id, .done(URL(fileURLWithPath: event.output ?? ""), event.warning))
        case "error": setState(id, .failed(event.message ?? "Unbekannter Fehler"))
        default: break
        }
    }
}

struct JobRow: View {
    let job: Job
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).lineLimit(1).truncationMode(.middle)
                switch job.state {
                case .receiving: caption("Wird übernommen …")
                case .waiting: caption("Wartet")
                case .running(let value):
                    if value == 0 { caption("Wird vorbereitet …") } else { ProgressView(value: value) }
                case .done(let url, let warning): caption(warning ?? (job.inbox == nil ? "" : "~/Transcripts/") + url.lastPathComponent)
                case .failed(let message): caption(message, color: .red)
                }
            }
            Spacer(minLength: 0)
            if case .done(let url, _) = job.state {
                Button { copy(url) } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .help("Text kopieren").accessibilityLabel("Text kopieren")
                Button { NSWorkspace.shared.open(url) } label: { Image(systemName: "doc.text") }
                    .help("Transkript öffnen").accessibilityLabel("Transkript öffnen")
                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                    .help("Im Finder zeigen").accessibilityLabel("Im Finder zeigen")
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    private func caption(_ text: String, color: Color = .secondary) -> Text {
        Text(text).font(.caption).foregroundColor(color)
    }

    private func copy(_ url: URL) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}

struct ContentView: View {
    @ObservedObject var model = Transcriber.shared
    let targeted: Bool
    @State private var importing = false
    private let languages = [
        ("auto", "Automatisch"), ("de", "Deutsch"), ("en", "Englisch"), ("ar", "Arabisch"),
        ("zh", "Chinesisch"), ("fr", "Französisch"), ("el", "Griechisch"), ("it", "Italienisch"),
        ("ja", "Japanisch"), ("ko", "Koreanisch"), ("nl", "Niederländisch"), ("pl", "Polnisch"),
        ("pt", "Portugiesisch"), ("es", "Spanisch"), ("vi", "Vietnamesisch"),
    ]

    var body: some View {
        VStack(spacing: 14) {
            Button { importing = true } label: {
                VStack(spacing: 8) {
                    Image(systemName: "waveform").font(.system(size: 34))
                    Text("Audio oder Video hier ablegen").font(.headline)
                    Text("oder klicken zum Auswählen").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 130, maxHeight: model.jobs.isEmpty ? .infinity : 130)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 12)
                    .fill(targeted ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(targeted ? Color.accentColor : .secondary.opacity(0.4),
                                  style: StrokeStyle(lineWidth: 1.5, dash: [6])))
            }
            .buttonStyle(.plain)

            if !model.jobs.isEmpty {
                List(model.jobs) { JobRow(job: $0) }.listStyle(.inset)
                HStack {
                    if model.isRunning { Button("Abbrechen") { model.cancel() } }
                    Spacer()
                    Button("Liste leeren") { model.clearFinished() }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 18) {
                    Picker("Sprache", selection: model.$language) {
                        ForEach(languages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .fixedSize()
                    Toggle("Sprecher erkennen", isOn: model.$speakers)
                        .help("Beschriftet bis zu 8 Personen, mit Zeit für jeden Redebeitrag")
                }
                HStack(spacing: 18) {
                    Toggle("Füllwörter entfernen", isOn: model.$clean)
                    Toggle("Zeitmarken", isOn: model.$timestamps).disabled(model.speakers)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(minWidth: 400, minHeight: 380)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audiovisualContent, .data],
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.add(urls) }
        }
    }
}

/// Accepts Finder files as well as file promises, which Voice Memos, Mail or Photos use instead of real files.
final class DropView: NSView {
    var onTargeted: (Bool) -> Void = { _ in }

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) })
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { onTargeted(true); return .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingExited(_ sender: NSDraggingInfo?) { onTargeted(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { onTargeted(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { accept(sender.draggingPasteboard) }

    func accept(_ pasteboard: NSPasteboard) -> Bool {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self, NSFilePromiseReceiver.self],
                                             options: [.urlReadingFileURLsOnly: true]) ?? []
        Transcriber.shared.add(objects.compactMap { $0 as? URL })
        objects.compactMap { $0 as? NSFilePromiseReceiver }.forEach(Transcriber.shared.receive)
        return !objects.isEmpty
    }
}

struct DropContainer: NSViewRepresentable {
    @Binding var targeted: Bool

    func makeNSView(context: Context) -> DropView {
        let view = DropView()
        let host = NSHostingView(rootView: ContentView(targeted: targeted))
        host.autoresizingMask = [.width, .height]
        host.sizingOptions = []
        view.addSubview(host)
        view.onTargeted = { targeted = $0 }
        return view
    }
    func updateNSView(_ view: DropView, context: Context) {
        (view.subviews.first as? NSHostingView<ContentView>)?.rootView = ContentView(targeted: targeted)
    }
}

struct RootView: View {
    @State private var targeted = false
    var body: some View { DropContainer(targeted: $targeted).frame(minWidth: 400, minHeight: 380) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { Transcriber.shared.add(urls) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Transcriber.shared.cancel() }
    }
}

#if !DROP_TEST
@main
#endif
struct TranscriberApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Window("Transcriber", id: "main") { RootView() }
            .defaultSize(width: 440, height: 480)
    }
}
