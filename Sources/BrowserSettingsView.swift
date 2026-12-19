import AppKit
import SwiftUI
import UniformTypeIdentifiers
#if canImport(RenBird)
import RenBird
#endif

struct BrowserSettingsView: View {
    @Bindable var library: BrowserLibrary
    @State private var homepageInput = ""
    @State private var importing = false
    @State private var readingBookmarks = false
    @State private var homepageStatus: String?
    @State private var importStatus: String?
    @State private var homepageError: String?
    @State private var importError: String?
    @State private var safariNeedsPermission = false
    @State private var customListName = ""
    @State private var customListURL = ""
    @State private var customListError: String?
    @State private var showingBirdShowcase = false

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { generalSettings }
            Tab("Shield", systemImage: "shield.lefthalf.filled") { shieldSettings }
            Tab("CrispType", systemImage: "textformat") { crispTypeSettings }
            Tab("Trackpad", systemImage: "hand.point.up.left") { trackpadSettings }
        }
        .frame(width: 540, height: 455)
        .onAppear { homepageInput = library.homepage?.absoluteString ?? "" }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.html, .propertyList, .json]) { result in
            Task { await importBookmarks(result) }
        }
        .sheet(isPresented: $showingBirdShowcase) {
            VStack(spacing: 0) {
                HStack {
                    Text("Ren Bird")
                        .font(.headline)
                    Spacer()
                    Button("Done") { showingBirdShowcase = false }
                }
                .padding(.horizontal, 16)
                .padding(.top, 14)
                BirdShowcaseView()
            }
            .frame(width: 440, height: 560)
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
                Toggle("Weather Sky start page background", isOn: $library.weatherSkyBackgroundEnabled)
                Toggle("Category-colored bookmark icons", isOn: $library.categoryBookmarkIconsEnabled)
                Toggle("Site-colored toolbar tint", isOn: $library.siteToolbarTintEnabled)
                if library.weatherSkyBackgroundEnabled {
                    Picker("Weather", selection: $library.weatherSkyScene) {
                        ForEach(WeatherSkyScene.allCases) { scene in
                            Text(scene.label).tag(scene)
                        }
                    }
                    if library.weatherSkyScene == .automatic {
                        LiveWeatherStatusView()
                    }
                    Toggle("Sky debug HUD", isOn: Bindable(SkyEnvironment.shared).hudVisible)
                }
                Toggle("Ren Bird companion on Start Page", isOn: $library.renBirdEnabled)
                if library.renBirdEnabled {
                    Toggle("Chirp sound when tapping Ren Bird", isOn: $library.renBirdSoundEnabled)
                }
                Button("Preview Ren Bird…") { showingBirdShowcase = true }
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
                HStack(spacing: 8) {
                    Button("Import from Safari") {
                        Task { await importFromBrowser("Safari") { try await library.importFromSafari() } }
                    }
                    .disabled(readingBookmarks)

                    Button("Import from Chrome") {
                        Task { await importFromBrowser("Chrome") { try await library.importFromChrome() } }
                    }
                    .disabled(readingBookmarks)

                    Button("Import from File…") {
                        safariNeedsPermission = false
                        importing = true
                    }
                    .disabled(readingBookmarks)
                }
                Text("Import directly from Safari or Chrome on this Mac, or choose an exported HTML, plist, or JSON bookmarks file.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                feedback(status: importStatus, error: importError)
                if safariNeedsPermission {
                    Button("Open Full Disk Access Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
            } header: {
                Text("Bookmarks")
            }

            Section {
                if #available(macOS 27.0, *) {
                    Toggle("Send Global Privacy Control (GPC)", isOn: $library.globalPrivacyControlEnabled)
                }
                Toggle("ShadowShield (Block accidental PII & EXIF leaks)", isOn: $library.shadowShieldEnabled)
                Toggle("Block heavy ad & tracker scripts", isOn: $library.trackerBlockingEnabled)
                Toggle("Block cookie & donation popups", isOn: $library.popupBlockingEnabled)
                Toggle("Auto-dismiss promo banners & popups", isOn: $library.autoDismissBannersEnabled)
                Toggle("Turbo Mode (Smooth scrolling on social feeds)", isOn: $library.turboModeEnabled)
                Toggle("Async image decoding (Smooth Scroll)", isOn: $library.scrollBoostEnabled)
                Toggle("120 Hz page rendering (Experimental)", isOn: $library.highRefreshRateEnabled)
                    .disabled(!HighRefreshRate.isAvailable)
                Text(HighRefreshRate.footnote)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("ShadowShield stays invisible while typing and pops up only to block accidental personal data leaks or strip EXIF metadata from uploaded photos.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Privacy & Performance")
            }
        }
        .formStyle(.grouped)
    }

    private var shieldSettings: some View {
        @Bindable var shield = ShieldEngine.shared
        return Form {
            Section {
                Toggle("Enable Ren Shield (Ads & Trackers)", isOn: $shield.enabled)
                Toggle("Skip YouTube sponsored segments (SponsorBlock)", isOn: $shield.sponsorBlockEnabled)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(shield.compiledRuleCount.formatted()) active rules · cold start \(shield.coldStartMilliseconds) ms")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        if let updated = shield.lastUpdatedAt {
                            Text("Last updated \(updated.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                    Button(shield.isUpdatingLists ? "Updating…" : "Update Lists Now") {
                        Task { await shield.refreshLists(force: true) }
                    }
                    .disabled(shield.isUpdatingLists)
                }
            } header: {
                Text("Protection")
            }

            Section {
                ForEach(shield.filterLists) { list in
                    HStack {
                        Toggle(isOn: Binding(
                            get: { list.enabled },
                            set: { shield.setListEnabled(list.id, enabled: $0) }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(list.name)
                                Text(list.url.host() ?? list.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !list.isBuiltIn {
                            Button(role: .destructive) {
                                shield.removeCustomList(list.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("Name", text: $customListName)
                        .frame(width: 110)
                    TextField("https://example.com/list.txt", text: $customListURL)
                    Button("Add") {
                        if shield.addCustomList(name: customListName, urlString: customListURL) {
                            customListName = ""
                            customListURL = ""
                            customListError = nil
                        } else {
                            customListError = "Enter a valid HTTP/HTTPS filter list URL."
                        }
                    }
                    .disabled(customListURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let customListError {
                    Text(customListError).font(.caption).foregroundStyle(.red)
                }
            } header: {
                Text("Filter Lists")
            }

            Section {
                TextEditor(text: $shield.customRules)
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 68)
                Button("Apply Custom Rules") { shield.applyCustomRules() }
            } header: {
                Text("Custom Rules (ABP / uBO Syntax)")
            }

            if !shield.pausedDomains.isEmpty {
                Section("Whitelisted Websites") {
                    ForEach(Array(shield.pausedDomains).sorted(), id: \.self) { host in
                        HStack {
                            Text(host)
                            Spacer()
                            Button("Remove") { shield.togglePause(for: host) }
                                .controlSize(.small)
                        }
                    }
                }
            }

            if !shield.whitelistedMediaHosts.isEmpty {
                Section("Whitelisted Media Hosts") {
                    ForEach(Array(shield.whitelistedMediaHosts).sorted(), id: \.self) { host in
                        HStack {
                            Text(host)
                            Spacer()
                            Button("Remove") { shield.removeWhitelistedMediaHost(host) }
                                .controlSize(.small)
                        }
                    }
                }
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
                Text("Swipe left or right with three fingers to switch tabs (or open a new tab if only one is open). Swipe up to open a new tab, or swipe down to close the current tab.")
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

    private func importFromBrowser(_ name: String, action: () async throws -> Int) async {
        readingBookmarks = true
        importError = nil
        safariNeedsPermission = false
        importStatus = "Importing bookmarks from \(name)…"
        defer { readingBookmarks = false }
        do {
            let count = try await action()
            importStatus = switch count {
            case 0: "All \(name) bookmarks are already saved."
            case 1: "Imported 1 bookmark from \(name)."
            default: "Imported \(count) bookmarks from \(name)."
            }
        } catch let error as LibraryError {
            importStatus = nil
            importError = error.localizedDescription
            if case .safariPermissionDenied = error {
                safariNeedsPermission = true
            }
        } catch {
            importStatus = nil
            importError = error.localizedDescription
        }
    }

    private func importBookmarks(_ selection: Result<URL, Error>) async {
        readingBookmarks = true
        importError = nil
        safariNeedsPermission = false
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
