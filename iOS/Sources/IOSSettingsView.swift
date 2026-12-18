import SwiftUI
import UniformTypeIdentifiers
#if canImport(RenBird)
import RenBird
#endif

struct IOSSettingsView: View {
    @Bindable var library: BrowserLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var homepageInput = ""
    @State private var importing = false
    @State private var readingBookmarks = false
    @State private var homepageStatus: String?
    @State private var importStatus: String?
    @State private var homepageError: String?
    @State private var importError: String?
    @State private var showingBirdShowcase = false

    var body: some View {
        NavigationStack {
            Form {
                appearanceSection
                homepageSection
                bookmarksSection
                shieldSection
                performanceSection
                crispTypeSection
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear { homepageInput = library.homepage?.absoluteString ?? "" }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.html, .propertyList, .json]) { result in
                Task { await importBookmarks(result) }
            }
            .sheet(isPresented: $showingBirdShowcase) {
                NavigationStack {
                    ScrollView {
                        BirdShowcaseView()
                    }
                    .navigationTitle("Ren Bird")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingBirdShowcase = false }
                        }
                    }
                }
                .preferredColorScheme(library.appearance.colorScheme)
            }
        }
        .preferredColorScheme(library.appearance.colorScheme)
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Appearance", selection: $library.appearance) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            Toggle("Weather Sky start page background", isOn: $library.weatherSkyBackgroundEnabled)
            Toggle("Category-colored bookmark icons", isOn: $library.categoryBookmarkIconsEnabled)
            Toggle("Site-colored toolbar tint", isOn: $library.siteToolbarTintEnabled)
            Picker("Site Bottom Toolbars", selection: $library.siteBottomBarBehavior) {
                ForEach(SiteBottomBarBehavior.allCases, id: \.self) { mode in
                    Text(mode.label).tag(mode)
                }
            }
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
            Button("Preview Ren Bird…", systemImage: "bird") { showingBirdShowcase = true }
        }
    }

    private var homepageSection: some View {
        Section {
            TextField("https://example.com", text: $homepageInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit { saveHomepage() }
                .onChange(of: homepageInput) {
                    homepageStatus = nil
                    homepageError = nil
                }

            Button("Save Homepage") { saveHomepage() }
            Button("Use Start Page") {
                homepageInput = ""
                saveHomepage()
            }
            .disabled(library.homepage == nil && homepageInput.isEmpty)

            feedback(status: homepageStatus, error: homepageError)
        } header: {
            Text("Homepage")
        } footer: {
            Text("The homepage opens on launch and when you choose Home. New tabs open the Start Page.")
        }
    }

    private var bookmarksSection: some View {
        Section {
            Button("Import from Safari…", systemImage: "safari") { importing = true }
                .disabled(readingBookmarks)
            Button("Import from Chrome…", systemImage: "globe") { importing = true }
                .disabled(readingBookmarks)
            Button("Import from File…", systemImage: "doc") { importing = true }
                .disabled(readingBookmarks)
            feedback(status: importStatus, error: importError)
        } header: {
            Text("Bookmarks")
        } footer: {
            Text("Choose an exported bookmarks file (HTML, Safari plist, or Chrome JSON) from Safari, Chrome, or another browser in Files.")
        }
    }

    private var shieldSection: some View {
        @Bindable var shield = ShieldEngine.shared
        return Section {
            Toggle("Enable Ren Shield (Ads & Trackers)", isOn: $shield.enabled)
            Toggle("YouTube SponsorBlock", isOn: $shield.sponsorBlockEnabled)
            ForEach(shield.filterLists) { list in
                Toggle(list.name, isOn: Binding(
                    get: { list.enabled },
                    set: { shield.setListEnabled(list.id, enabled: $0) }
                ))
            }
            Button(shield.isUpdatingLists ? "Updating Filter Lists…" : "Update Filter Lists Now") {
                Task { await shield.refreshLists(force: true) }
            }
            .disabled(shield.isUpdatingLists)
        } header: {
            Text("Ren Shield")
        } footer: {
            Text("\(shield.compiledRuleCount.formatted()) compiled rules · cold start \(shield.coldStartMilliseconds) ms.")
        }
    }

    private var performanceSection: some View {
        Section {
            if #available(iOS 27.0, *) {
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
        } header: {
            Text("Privacy & Performance")
        } footer: {
            Text("ShadowShield stays invisible while typing and pops up only to block accidental personal data leaks or strip EXIF metadata from uploaded photos. " + HighRefreshRate.footnote)
        }
    }

    private var crispTypeSection: some View {
        let preset = Binding<CrispType.Preset?>(
            get: { library.crispType.preset },
            set: { if let preset = $0 { library.crispType.apply(preset) } }
        )
        return Section {
            Toggle("Enable CrispType on webpages", isOn: $library.crispType.enabled)

            Picker("Preset", selection: preset) {
                ForEach(CrispType.Preset.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(Optional(option))
                }
                if library.crispType.preset == nil {
                    Text("Custom").tag(nil as CrispType.Preset?)
                }
            }
            .disabled(!library.crispType.enabled)

            Picker("Font smoothing", selection: $library.crispType.smoothing) {
                ForEach(CrispType.Smoothing.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            .disabled(!library.crispType.enabled)

            Picker("Text rendering", selection: $library.crispType.rendering) {
                ForEach(CrispType.Rendering.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            .disabled(!library.crispType.enabled)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Text weight boost")
                    Spacer()
                    Text("\(library.crispType.strokeBoost, format: .number.precision(.fractionLength(2))) px")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Slider(value: $library.crispType.strokeBoost, in: 0...0.3, step: 0.05)
                if library.crispType.strokeBoost > 0 {
                    Text("Text weight boost draws every letter twice and slows scrolling on text-heavy pages.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(!library.crispType.enabled)

            Picker("Body text size", selection: $library.crispType.bodySize) {
                ForEach(CrispType.bodySizes, id: \.self) { size in
                    Text(size == 0 ? "Website Default" : "\(size) px").tag(size)
                }
            }
            .disabled(!library.crispType.enabled)
        } header: {
            Text("CrispType")
        }
    }

    @ViewBuilder
    private func feedback(status: String?, error: String?) -> some View {
        if let error {
            Label(error, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.red)
        } else if let status {
            Label(status, systemImage: "checkmark.circle")
                .font(.footnote)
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
