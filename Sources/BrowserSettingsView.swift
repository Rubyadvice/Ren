import SwiftUI
import UniformTypeIdentifiers

struct BrowserSettingsView: View {
    @Bindable var library: BrowserLibrary
    @State private var homepageInput = ""
    @State private var importing = false
    @State private var readingBookmarks = false
    @State private var homepageStatus: String?
    @State private var importStatus: String?
    @State private var homepageError: String?
    @State private var importError: String?

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { generalSettings }
            Tab("CrispType", systemImage: "textformat") { crispTypeSettings }
            Tab("Trackpad", systemImage: "hand.point.up.left") { trackpadSettings }
        }
        .frame(width: 520, height: 405)
        .onAppear { homepageInput = library.homepage?.absoluteString ?? "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.html]) { result in
            Task { await importBookmarks(result) }
        }
    }

    private var generalSettings: some View {
        Form {
            Section {
                Picker("Appearance", selection: $library.appearance) {
                    ForEach(AppearanceMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Appearance")
            }

            Section {
                TextField("Homepage", text: $homepageInput, prompt: Text("https://example.com"))
                    .onSubmit { saveHomepage() }
                    .onChange(of: homepageInput) { homepageStatus = nil; homepageError = nil }
                HStack {
                    Button("Save Homepage") { saveHomepage() }
                    Button("Use Start Page") {
                        homepageInput = ""
                        saveHomepage()
                    }
                    .disabled(library.homepage == nil && homepageInput.isEmpty)
                }
                Text("The homepage opens in new windows and when you click Home. New tabs open the Start Page.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                feedback(status: homepageStatus, error: homepageError)
            } header: {
                Text("Homepage")
            }

            Section {
                Button("Import Bookmarks…") { importing = true }
                    .disabled(readingBookmarks)
                Text("Choose a bookmarks HTML export from Chrome, Safari, Firefox, or another browser.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                feedback(status: importStatus, error: importError)
            } header: {
                Text("Bookmarks")
            }

            Section {
                if #available(macOS 27.0, *) {
                    Toggle("Send Global Privacy Control (GPC)", isOn: $library.globalPrivacyControlEnabled)
                }
                Toggle("Block heavy ad & tracker scripts", isOn: $library.trackerBlockingEnabled)
                Toggle("Block cookie & donation popups", isOn: $library.popupBlockingEnabled)
                Toggle("Async image decoding (Smooth Scroll)", isOn: $library.scrollBoostEnabled)
                Text("Sends the native WebKit Sec-GPC: 1 preference signal, blocks third-party ad and session-replay scripts from the first request, and decodes images off the scroll paint path.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Privacy & Performance")
            }
        }
        .formStyle(.grouped)
    }

    private var crispTypeSettings: some View {
        let preset = Binding<CrispType.Preset?>(
            get: { library.crispType.preset },
            set: { if let preset = $0 { library.crispType.apply(preset) } }
        )
        return Form {
            Section {
                Toggle("Enable CrispType on webpages", isOn: $library.crispType.enabled)
                Picker("Preset", selection: preset) {
                    ForEach(CrispType.Preset.allCases, id: \.self) { preset in
                        Text(preset.rawValue).tag(Optional(preset))
                    }
                    if library.crispType.preset == nil { Text("Custom").tag(nil as CrispType.Preset?) }
                }
                .disabled(!library.crispType.enabled)
            }
            Section("Customize") {
                Picker("Font smoothing", selection: $library.crispType.smoothing) {
                    ForEach(CrispType.Smoothing.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                Picker("Text rendering", selection: $library.crispType.rendering) {
                    ForEach(CrispType.Rendering.allCases, id: \.self) { option in
                        Text(option.label).tag(option)
                    }
                }
                Slider(value: $library.crispType.strokeBoost, in: 0...0.3, step: 0.05) {
                    Text("Text weight boost")
                } minimumValueLabel: {
                    Text("0")
                } maximumValueLabel: {
                    Text("\(library.crispType.strokeBoost, format: .number.precision(.fractionLength(2))) px")
                        .monospacedDigit()
                }
                if library.crispType.strokeBoost > 0 {
                    Text("Text weight boost draws every letter twice and slows scrolling on text-heavy pages.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Picker("Body text size", selection: $library.crispType.bodySize) {
                    ForEach(CrispType.bodySizes, id: \.self) { size in
                        Text(size == 0 ? "Website Default" : "\(size) px").tag(size)
                    }
                }
            }
            .disabled(!library.crispType.enabled)
        }
        .formStyle(.grouped)
    }

    private var trackpadSettings: some View {
        Form {
            Section {
                Toggle("Swipe with three fingers to switch tabs", isOn: $library.tabSwipe.enabled)
                Text("Drag laterally with three fingers to open the tab switcher, highlight a website, and release to switch.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Section("Customize") {
                Slider(value: $library.tabSwipe.sensitivity, in: TabSwipeSettings.sensitivityRange, step: 0.05) {
                    Text("Swipe sensitivity")
                } minimumValueLabel: {
                    Text("0.25×")
                } maximumValueLabel: {
                    Text("\(library.tabSwipe.sensitivity, format: .number.precision(.fractionLength(2)))×")
                        .monospacedDigit()
                }
                Toggle("Reverse swipe direction", isOn: $library.tabSwipe.reversed)
            }
            .disabled(!library.tabSwipe.enabled)
            Text("If macOS uses a three-finger swipe to switch desktops, change that gesture to four fingers in System Settings → Trackpad → More Gestures.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private func feedback(status: String?, error: String?) -> some View {
        if let error {
            Label(error, systemImage: "exclamationmark.circle")
                .foregroundStyle(.red)
        } else if let status {
            Label(status, systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private func saveHomepage() {
        do {
            try library.saveHomepage(homepageInput)
            homepageError = nil
            homepageStatus = library.homepage == nil ? "The Start Page is your homepage." : "Homepage saved."
        } catch {
            homepageStatus = nil
            homepageError = error.localizedDescription
        }
    }

    private func importBookmarks(_ selection: Result<URL, Error>) async {
        readingBookmarks = true
        importError = nil
        importStatus = "Importing bookmarks…"
        defer { readingBookmarks = false }
        do {
            let count = try await library.importBookmarks(from: selection.get())
            importStatus = switch count {
            case 0: "These bookmarks are already saved."
            case 1: "Imported 1 bookmark."
            default: "Imported \(count) bookmarks."
            }
        } catch {
            importStatus = nil
            importError = error.localizedDescription
        }
    }
}
