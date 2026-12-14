import SwiftUI

/// Developer overlay for the sky engine: force a scene, scrub the time of day,
/// switch the quality tier and watch the frame rate. Turned on in Settings.
struct SkyDebugHUD: View {
    @Bindable private var env = SkyEnvironment.shared
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Sky Engine")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text(String(format: "%.0f fps", env.fps))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(env.fps >= 55 || env.fps == 0 ? Color.secondary : Color.orange)
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.up" : "chevron.down")
                }
                .buttonStyle(.plain)
            }
            if expanded {
                Picker("Scene", selection: $env.overrideScene) {
                    Text("Live setting").tag(WeatherSkyScene?.none)
                    ForEach(WeatherSkyScene.allCases.filter { $0 != .automatic }) { scene in
                        Text(scene.label).tag(WeatherSkyScene?.some(scene))
                    }
                }
                HStack(spacing: 6) {
                    Slider(value: hourBinding, in: 0...24)
                    Text(hourLabel)
                        .font(.caption.monospacedDigit())
                        .frame(width: 44, alignment: .trailing)
                    Button("Now") { env.overrideHour = nil }
                        .controlSize(.small)
                        .disabled(env.overrideHour == nil)
                }
                Picker("Tier", selection: $env.tier) {
                    ForEach(SkyQualityTier.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Lens droplets & frost", isOn: $env.lensEffects)
                    .font(.caption)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(env.gpuName)")
                    Text(String(format: "GPU %.2f ms · clouds %.0f%% res", env.gpuMilliseconds, env.cloudResolution * 100))
                    Text(String(format: "%@ · sun %.1f°", env.phase, env.sunElevation))
                    HStack(spacing: 4) {
                        Text(String(format: "luminance %.2f", env.skyLuminance))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(env.dominantTint)
                            .frame(width: 12, height: 12)
                            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.4)))
                        Text(env.prefersLightContent ? "light UI" : "dark UI")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(width: 270)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .padding(12)
    }

    private var hourBinding: Binding<Double> {
        Binding {
            env.overrideHour ?? currentHour
        } set: {
            env.overrideHour = $0
        }
    }

    private var currentHour: Double {
        let c = Calendar.current.dateComponents([.hour, .minute], from: Date())
        return Double(c.hour ?? 0) + Double(c.minute ?? 0) / 60
    }

    private var hourLabel: String {
        let h = env.overrideHour ?? currentHour
        let minutes = Int((h * 60).rounded()) % (24 * 60)
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }
}
