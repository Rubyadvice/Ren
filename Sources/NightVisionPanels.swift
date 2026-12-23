import SwiftUI

// MARK: - Assistant

struct NightVisionAssistantPanel: View {
    let tab: NightVisionTab
    let accent: Color
    let onClose: () -> Void
    @State private var job = NightVisionAssistant.Job.summary
    @State private var question = ""
    @State private var includePage = true
    @State private var links: [NightVisionLink] = []
    @State private var chosen: [NightVisionLink] = []
    @State private var newAddress = ""
    private let reader = NightVisionReader.shared

    private var assistant: NightVisionAssistant { tab.assistant }
    private var usesPage: Bool { includePage && !tab.isOnStartPage }

    private var canRun: Bool {
        (usesPage || !chosen.isEmpty) && (chosen.isEmpty || reader.state == .ready)
            && (job != .question || !question.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Assistant", systemImage: "sparkles").font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Close Assistant", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if let reason = NightVisionAssistant.unavailableReason {
                Text(reason).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        controls
                        results
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("Answers are written on this Mac and can be wrong. Nothing is sent to an AI service.")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12.5))
        .padding(16)
        .frame(width: 330)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.045, green: 0.055, blue: 0.085))
        .task(id: "\(tab.id)\(tab.address)\(tab.isLoading)") {
            guard !tab.isOnStartPage, !tab.isLoading else { links = []; return }
            links = await tab.pageLinks()
        }
        .onChange(of: tab.id) { resetChoices() }
        .onChange(of: ObjectIdentifier(tab.assistant)) { resetChoices() }
    }

    private func resetChoices() {
        question = ""
        newAddress = ""
        chosen = []
        links = []
    }

    @ViewBuilder
    private var controls: some View {
        Picker("Task", selection: $job) {
            ForEach(NightVisionAssistant.Job.allCases) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        if job == .question {
            TextField("What do you want to know?", text: $question, axis: .vertical)
                .lineLimit(1...4).textFieldStyle(.roundedBorder).onSubmit(run)
        }
        if !tab.isOnStartPage {
            Toggle("Use this page", isOn: $includePage)
        }
        DisclosureGroup("Read other pages (\(chosen.count) of \(NightVisionAssistant.maximumLinks))") {
            VStack(alignment: .leading, spacing: 8) {
                Text("These are opened in the background without your cookies. Each site sees a visit from \(NightVisionProxySettings.shared.active == nil ? "your IP address" : "your proxy").")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                readerStatus
                TextField("Add an address", text: $newAddress)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        guard let url = BrowserLibrary.webURL(newAddress, allowBareHost: true) else { return }
                        toggle(NightVisionLink(title: url.host() ?? url.absoluteString, url: url), on: true)
                        newAddress = ""
                    }
                ForEach(chosen.filter { !links.contains($0) } + links) { link in
                    Toggle(isOn: Binding(get: { chosen.contains(link) }, set: { toggle(link, on: $0) })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: link.title).lineLimit(2)
                            Text(verbatim: link.url.host() ?? "").font(.system(size: 10.5)).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!chosen.contains(link) && chosen.count >= NightVisionAssistant.maximumLinks)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        }
        if assistant.isWorking {
            HStack {
                ProgressView().controlSize(.small)
                Text(verbatim: assistant.progress ?? "").foregroundStyle(.secondary).lineLimit(2)
                Spacer()
                Button("Stop") { assistant.stop() }
            }
        } else {
            Button(action: run) { Text(job.rawValue).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(accent).disabled(!canRun)
        }
    }

    @ViewBuilder
    private var readerStatus: some View {
        switch reader.state {
        case .ready: EmptyView()
        case .downloading:
            HStack { ProgressView().controlSize(.small); Text("Downloading the link reader…") }
        case .missing, .failed:
            if case .failed(let message) = reader.state { Text(message).foregroundStyle(.orange) }
            Button("Download Link Reader (40 MB)") { Task { await reader.install() } }
            Text("Uses the open-source Obscura engine, checked against its published checksum.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var results: some View {
        if let error = assistant.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        if !assistant.answer.isEmpty {
            Text(verbatim: assistant.answer).textSelection(.enabled).lineSpacing(3)
        }
        ForEach(assistant.sources) { source in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                switch source.status {
                case .reading: ProgressView().controlSize(.mini)
                case .done, .shortened: Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
                case .failed: Image(systemName: "xmark.circle").foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: source.title).lineLimit(1)
                    switch source.status {
                    case .shortened: Text("Long page, only part was read").foregroundStyle(.secondary)
                    case .failed(let reason): Text(verbatim: reason).foregroundStyle(.secondary)
                    case .reading, .done: EmptyView()
                    }
                }
            }
            .font(.system(size: 11))
        }
    }

    private func toggle(_ link: NightVisionLink, on: Bool) {
        chosen.removeAll { $0 == link }
        if on, chosen.count < NightVisionAssistant.maximumLinks { chosen.append(link) }
    }

    private func run() {
        guard canRun, !assistant.isWorking else { return }
        let tab = tab
        assistant.run(job, question: question,
                      page: usesPage ? (tab.displayTitle, { await tab.pageText() }) : nil, links: chosen)
    }
}

// MARK: - Proxy

struct NightVisionProxyPanel: View {
    @State private var draft: NightVisionProxy
    @State private var password: String
    @State private var invalid = false
    @Environment(\.dismiss) private var dismiss
    private let settings = NightVisionProxySettings.shared

    init() {
        _draft = State(initialValue: NightVisionProxySettings.shared.active ?? NightVisionProxy())
        _password = State(initialValue: NightVisionProxySettings.shared.password)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Proxy").font(.headline)
            Text("Sites see the proxy’s IP address instead of yours. If it stops working, pages won’t load. The proxy’s operator can see which sites you visit.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Form {
                Picker("Type", selection: $draft.kind) {
                    ForEach(NightVisionProxy.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Server", text: $draft.host, prompt: Text("proxy.example.com"))
                TextField("Port", value: $draft.port, format: .number.grouping(.never))
                TextField("Username", text: $draft.username, prompt: Text("Optional"))
                SecureField("Password", text: $password, prompt: Text("Optional"))
            }
            if !draft.username.isEmpty {
                Text("Your password isn’t saved. You’ll enter it again after reopening Ren.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if invalid { Text("Check the server and port.").foregroundStyle(.orange) }
            Text("Changing the proxy burns every open NightVision tab.").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                if settings.active != nil {
                    Button("Turn Off Proxy") { settings.turnOff(); dismiss() }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Use Proxy") {
                    draft.host = draft.host.trimmingCharacters(in: .whitespacesAndNewlines)
                    draft.username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
                    invalid = !draft.isValid
                    guard !invalid else { return }
                    settings.use(draft, password: password)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
