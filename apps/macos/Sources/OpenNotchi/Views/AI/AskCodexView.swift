import AppKit
import SwiftUI

/// A small, persistent, on-demand Codex conversation inside the notch.
struct AskCodexView: View {
    @StateObject private var chat = NotchCodexChat.shared
    @Environment(\.notchAccent) private var accent
    @State private var draft = ""
    @FocusState private var focused: Bool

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
                                Text(entry.prompt)
                                    .font(.system(size: 11, weight: .medium))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(8)
                                    .background(RoundedRectangle(cornerRadius: 9).fill(accent.highlight.opacity(0.16)))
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

            if let error = chat.error {
                Text(error).font(.system(size: 10)).foregroundStyle(.orange).textSelection(.enabled)
            }

            HStack(alignment: .bottom, spacing: 8) {
                TextEditor(text: $draft)
                    .font(.system(size: 11.5))
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .frame(minHeight: 42, maxHeight: 76)
                    .padding(5)
                    .background(RoundedRectangle(cornerRadius: 9).fill(.white.opacity(0.08)))
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("Paste or type a prompt…")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.tertiary)
                                .padding(10)
                                .allowsHitTesting(false)
                        }
                    }
                Button("Ask Codex") {
                    let prompt = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !prompt.isEmpty else { return }
                    chat.ask(prompt)
                    draft = ""
                    UserDefaults.standard.set("", forKey: "notchCodexDraft")
                }
                .buttonStyle(.borderedProminent)
                .disabled(chat.isRunning || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(.horizontal, 4)
        .onAppear { draft = UserDefaults.standard.string(forKey: "notchCodexDraft") ?? "" }
        .onChange(of: draft) { _, value in UserDefaults.standard.set(value, forKey: "notchCodexDraft") }
    }
}

@MainActor
final class NotchCodexChat: ObservableObject {
    struct Entry: Codable, Identifiable {
        var id = UUID()
        let prompt: String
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

    func ask(_ prompt: String) {
        guard !isRunning else { return }
        let candidates = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
        ]
        guard let cli = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            error = "Codex CLI was not found. Install the ChatGPT desktop app or Codex CLI."
            return
        }

        let work = FileManager.default.temporaryDirectory.appendingPathComponent("opennotchi-codex-\(UUID().uuidString)")
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
        catch { self.error = error.localizedDescription; return }
        let answerFile = work.appendingPathComponent("answer.txt")
        let errorFile = work.appendingPathComponent("error.txt")
        guard FileManager.default.createFile(atPath: errorFile.path, contents: nil),
              let errorHandle = try? FileHandle(forWritingTo: errorFile) else {
            self.error = "Could not prepare Codex output."
            try? FileManager.default.removeItem(at: work)
            return
        }
        let input = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: cli)
        process.currentDirectoryURL = work
        process.arguments = ["exec", "--ephemeral", "--ignore-user-config", "--sandbox", "read-only",
                             "--skip-git-repo-check", "-C", work.path, "-o", answerFile.path, "-"]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorHandle
        error = nil
        stopped = false
        entries.append(Entry(prompt: prompt))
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
            DispatchQueue.global(qos: .utility).async {
                try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                try? input.fileHandleForWriting.close()
            }
        } catch {
            self.process = nil
            isRunning = false
            entries.removeLast()
            save()
            self.error = error.localizedDescription
            try? errorHandle.close()
            try? FileManager.default.removeItem(at: work)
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
