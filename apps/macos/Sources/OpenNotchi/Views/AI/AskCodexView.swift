import AppKit
import SwiftUI

struct CodexAttachment: Identifiable {
    let id = UUID()
    let name: String
    let data: Data
    let isImage: Bool
    let fileExtension: String
}

/// A small, persistent, on-demand Codex conversation inside the notch.
struct AskCodexView: View {
    @StateObject private var chat = NotchCodexChat.shared
    @Environment(\.notchAccent) private var accent
    @State private var attachments: [CodexAttachment] = []
    @State private var attachmentError: String?
    @State private var dropTargeted = false
    @EnvironmentObject private var vm: NotchViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Ask Codex", systemImage: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if chat.isRunning {
                    ProgressView().controlSize(.mini)
                    Button("Stop") { chat.stop() }.buttonStyle(.plain)
                }
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 9) {
                        if chat.entries.isEmpty {
                            Text("Paste a prompt below. Codex will leave its answer here; no notification is sent.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(chat.entries) { entry in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(String(entry.prompt.prefix(1_200)) + (entry.prompt.count > 1_200 ? "…" : ""))
                                    .font(.system(size: 11, weight: .medium))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(accent.highlight.opacity(0.16)))
                                if entry.prompt.count > 1_200 {
                                    Button("Copy full prompt") {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(entry.prompt, forType: .string)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 10))
                                }
                                if let names = entry.attachmentNames, !names.isEmpty {
                                    Text(names.joined(separator: " · "))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                if let answer = entry.answer {
                                    HStack(alignment: .top) {
                                        Text(answer)
                                            .font(.system(size: 11))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Button {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(answer, forType: .string)
                                        } label: { Image(systemName: "doc.on.doc") }
                                            .buttonStyle(.plain)
                                            .help("Copy answer")
                                    }
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.07)))
                                } else {
                                    Text(chat.isRunning ? "Codex is answering…" : "Stopped")
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .id(entry.id)
                        }
                    }
                }
                .onChange(of: chat.entries.count) { _, _ in
                    if let id = chat.entries.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .frame(maxHeight: .infinity)

            if let error = attachmentError ?? chat.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange).textSelection(.enabled)
            }

            HStack(spacing: 7) {
                Button(action: pickFiles) { Label("Add files", systemImage: "paperclip") }
                Button(action: attachLatestScreenshot) {
                    Label("Last screenshot", systemImage: "camera.viewfinder")
                }
                .help("Attach the newest screenshot saved on this Mac")
                Button(action: pasteAttachments) { Label("Paste clipboard", systemImage: "doc.on.clipboard") }
                    .help("Attach a photo or file copied to the clipboard")
                Spacer()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10))

            if !attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(attachments) { attachment in
                            HStack(spacing: 4) {
                                if attachment.isImage, let image = NSImage(data: attachment.data) {
                                    Image(nsImage: image).resizable().scaledToFill().frame(width: 24, height: 24)
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                } else {
                                    Image(systemName: "doc")
                                }
                                Text(attachment.name).lineLimit(1).frame(maxWidth: 110)
                                Button {
                                    attachments.removeAll { $0.id == attachment.id }
                                } label: { Image(systemName: "xmark.circle.fill") }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Remove \(attachment.name)")
                            }
                            .font(.system(size: 10))
                            .padding(4)
                            .background(RoundedRectangle(cornerRadius: 7).fill(.white.opacity(0.08)))
                        }
                    }
                }
            }

            CodexComposer(isRunning: chat.isRunning, hasAttachments: !attachments.isEmpty,
                          onSend: submit, onPasteAttachment: pasteAttachments)
        }
        .padding(.horizontal, 4)
        .onDrop(of: [.fileURL, .image], isTargeted: $dropTargeted) { providers in
            for provider in providers {
                if provider.canLoadObject(ofClass: URL.self) {
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url { Task { @MainActor in addFile(url) } }
                    }
                } else if provider.canLoadObject(ofClass: NSImage.self) {
                    _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                        if let image = image as? NSImage { Task { @MainActor in addImage(image) } }
                    }
                }
            }
            return true
        }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 12).strokeBorder(accent.highlight, lineWidth: 2)
                    .overlay(Text("Drop files or photos").font(.system(size: 12, weight: .semibold)))
                    .allowsHitTesting(false)
            }
        }
    }

    private func pasteAttachments() {
        let pasteboard = NSPasteboard.general
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            urls.forEach(addFile)
        } else if let image = NSImage(pasteboard: pasteboard) {
            addImage(image)
        } else {
            attachmentError = "The clipboard has no photo or file."
        }
    }

    private func attachLatestScreenshot() {
        guard let url = LatestScreenshot.find() else {
            attachmentError = "No saved screenshot found. You can still paste a photo from the clipboard."
            return
        }
        addFile(url)
    }

    private func submit(_ draft: String) -> Bool {
        let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chat.isRunning, !prompt.isEmpty || !attachments.isEmpty else { return false }
        guard chat.ask(prompt.isEmpty ? "Please examine the attached content." : prompt,
                       attachments: attachments) else { return false }
        attachments = []
        return true
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        vm.holdOpen = true
        panel.begin { response in
            vm.holdOpen = false
            if response == .OK { panel.urls.forEach(addFile) }
        }
    }

    private func addFile(_ url: URL) {
        guard attachments.count < 5 else { attachmentError = "Attach up to 5 files per prompt."; return }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= 20_000_000 else {
            attachmentError = "Each file must be under 20 MB."
            return
        }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else {
            attachmentError = "Could not read \(url.lastPathComponent)."
            return
        }
        let ext = url.pathExtension.lowercased()
        let isImage = ["png", "jpg", "jpeg", "heic", "gif", "webp", "tiff", "bmp"].contains(ext)
        if isImage, let image = NSImage(data: data) {
            addImage(image, name: url.lastPathComponent)
        } else {
            attachments.append(CodexAttachment(name: url.lastPathComponent, data: data,
                                               isImage: false, fileExtension: ext))
            attachmentError = nil
        }
    }

    private func addImage(_ image: NSImage, name: String = "Pasted photo.jpg") {
        guard attachments.count < 5 else { attachmentError = "Attach up to 5 files per prompt."; return }
        guard let base64 = ChatAttachment.jpegBase64(image), let data = Data(base64Encoded: base64) else {
            attachmentError = "Could not read the photo."
            return
        }
        attachments.append(CodexAttachment(name: name, data: data, isImage: true, fileExtension: "jpg"))
        attachmentError = nil
    }
}

/// Keeps large drafts from rebuilding the chat and writes them only after typing pauses.
private struct CodexComposer: View {
    let isRunning: Bool
    let hasAttachments: Bool
    let onSend: (String) -> Bool
    let onPasteAttachment: () -> Void
    @State private var draft = ""
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Paste or type a prompt…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
                .lineLimit(2...4)
                .onSubmit(submit)
                .onPasteCommand(of: [.image, .fileURL]) { _ in onPasteAttachment() }
                .frame(minHeight: 42, maxHeight: 76)
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.08)))
            Button("Ask Codex", action: submit)
                .buttonStyle(.borderedProminent)
                .disabled(isRunning || (draft.isEmpty && !hasAttachments))
        }
        .onAppear { draft = UserDefaults.standard.string(forKey: "notchCodexDraft") ?? "" }
        .onChange(of: draft) { _, value in
            saveTask?.cancel()
            saveTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                UserDefaults.standard.set(value, forKey: "notchCodexDraft")
            }
        }
        .onDisappear {
            saveTask?.cancel()
            UserDefaults.standard.set(draft, forKey: "notchCodexDraft")
        }
    }

    private func submit() {
        guard onSend(draft) else { return }
        saveTask?.cancel()
        draft = ""
        UserDefaults.standard.set("", forKey: "notchCodexDraft")
    }
}

private enum LatestScreenshot {
    static func find() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let configured = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
        let directories = [configured.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) },
                           home.appendingPathComponent("Desktop")].compactMap { $0 }
        let candidates = directories.flatMap { directory in
            (try? FileManager.default.contentsOfDirectory(at: directory,
                includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        }
        return candidates.filter { url in
            let name = url.lastPathComponent.lowercased()
            let isScreenshot = name.hasPrefix("screenshot") || name.hasPrefix("screen shot")
                || name.hasPrefix("снимок экрана")
            return isScreenshot && ["png", "jpg", "jpeg", "heic"].contains(url.pathExtension.lowercased())
        }.max { a, b in
            let first = (try? a.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            let second = (try? b.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            return first < second
        }
    }
}

@MainActor
final class NotchCodexChat: ObservableObject {
    struct Entry: Codable, Identifiable {
        var id = UUID()
        let prompt: String
        var attachmentNames: [String]?
        var answer: String?
    }

    static let shared = NotchCodexChat()
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var isRunning = false
    @Published var error: String?
    private var process: Process?
    private var stopped = false
    private let file: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenNotchi")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        file = dir.appendingPathComponent("codex-answers.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    @discardableResult
    func ask(_ prompt: String, attachments: [CodexAttachment] = []) -> Bool {
        guard !isRunning else { return false }
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
        ]
        guard let cli = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            error = "Codex CLI was not found. Install the ChatGPT desktop app or Codex CLI."
            return false
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("opennotchi-codex-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
        catch { self.error = error.localizedDescription; return false }
        let answerFile = work.appendingPathComponent("answer.txt")
        let errorFile = work.appendingPathComponent("error.txt")
        var imagePaths: [String] = []
        var fileDescriptions: [String] = []
        if !attachments.isEmpty {
            let dir = work.appendingPathComponent("attachments")
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                for attachment in attachments {
                    let ext = attachment.fileExtension.isEmpty ? "bin" : attachment.fileExtension
                    let destination = dir.appendingPathComponent("\(attachment.id.uuidString).\(ext)")
                    try attachment.data.write(to: destination, options: .atomic)
                    if attachment.isImage { imagePaths.append(destination.path) }
                    else { fileDescriptions.append("- \(attachment.name): \(destination.path)") }
                }
            } catch {
                self.error = "Could not prepare attachments: \(error.localizedDescription)"
                try? FileManager.default.removeItem(at: work)
                return false
            }
        }
        guard FileManager.default.createFile(atPath: errorFile.path, contents: nil),
              let errorHandle = try? FileHandle(forWritingTo: errorFile) else {
            self.error = "Could not prepare Codex output."
            try? FileManager.default.removeItem(at: work)
            return false
        }
        let input = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.currentDirectoryURL = work
        process.arguments = ["exec", "--ephemeral", "--ignore-user-config", "--sandbox", "read-only",
                             "--skip-git-repo-check", "-C", work.path, "-o", answerFile.path]
            + imagePaths.flatMap { ["-i", $0] } + ["-"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorHandle
        error = nil
        stopped = false
        entries.append(Entry(prompt: prompt, attachmentNames: attachments.map(\.name)))
        save()
        isRunning = true
        self.process = process

        process.terminationHandler = { [weak self] finished in
            try? errorHandle.close()
            let answer = (try? String(contentsOf: answerFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let details = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
            try? FileManager.default.removeItem(at: work)
            Task { @MainActor in
                guard let self, self.process === finished else { return }
                self.process = nil
                self.isRunning = false
                if self.stopped { return }
                if finished.terminationStatus == 0, let answer, !answer.isEmpty {
                    self.entries[self.entries.count - 1].answer = answer
                    self.save()
                } else if finished.terminationReason != .uncaughtSignal {
                    self.error = String(details.suffix(500)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if self.error?.isEmpty == true { self.error = "Codex could not answer. Please try again." }
                }
            }
        }
        do {
            try process.run()
            let fullPrompt = fileDescriptions.isEmpty ? prompt
                : prompt + "\n\nAttached files (read these local files before answering):\n" + fileDescriptions.joined(separator: "\n")
            DispatchQueue.global(qos: .utility).async {
                try? input.fileHandleForWriting.write(contentsOf: Data(fullPrompt.utf8))
                try? input.fileHandleForWriting.close()
            }
            return true
        } catch {
            self.process = nil
            isRunning = false
            entries.removeLast()
            save()
            self.error = error.localizedDescription
            try? errorHandle.close()
            try? FileManager.default.removeItem(at: work)
            return false
        }
    }

    func stop() {
        stopped = true
        process?.terminate()
    }

    private func save() {
        let recent = Array(entries.suffix(15))
        if let data = try? JSONEncoder().encode(recent) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
