import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.streaming {
                streamingSection
            } else {
                waitingSection
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 300)
        .onAppear { model.refreshAddresses() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "speaker.wave.2.fill")
                .foregroundStyle(Color.accentColor)
            Text("Goonj").font(.headline)
            Spacer()
            Circle()
                .fill(model.streaming ? Color.green : Color.secondary.opacity(0.4))
                .frame(width: 8, height: 8)
            Text(model.streaming ? "Live" : "Idle")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var streamingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.phoneName ?? "Your phone").font(.title3.weight(.semibold))
                Text("is playing through this Mac").font(.caption).foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(model.delayMs.map { "\($0)" } ?? "–")
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("ms delay").foregroundStyle(.secondary)
            }
            Text("Wi-Fi + buffer + Mac output. Lost packets \(String(format: "%.1f", model.lossPercent)) % · gaps heard \(model.gaps)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if model.resumes > 0 {
                Text("Wi-Fi dropped \(model.resumes) time\(model.resumes == 1 ? "" : "s"); the stream carried on.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack(spacing: 8) {
                Button {
                    model.muted.toggle()
                } label: {
                    Image(systemName: model.muted ? "speaker.slash.fill" : "speaker.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                Slider(value: $model.volume, in: 0...1)
                Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
            }

            Button("Disconnect") { model.disconnect() }
        }
    }

    private var waitingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.statusLine).font(.subheadline.weight(.medium))
            Text("Open Goonj on your phone, pick “\(model.macName)” and tap Start.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("Pairing code").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text(model.pairingCode)
                        .font(.system(size: 30, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .tracking(4)
                    Spacer()
                    Button("New code") { model.makeNewCode() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                Text(model.pairedPhones == 0
                     ? "The phone asks for it once."
                     : "\(model.pairedPhones) phone\(model.pairedPhones == 1 ? "" : "s") paired.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let port = model.port, !model.addresses.isEmpty {
                Text("Typing the address instead: \(model.addresses.map { "\($0):\(port)" }.joined(separator: " or "))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Forget phones") { model.forgetPhones() }
                .disabled(model.pairedPhones == 0)
            Spacer()
            Button("Quit") { model.quit() }
        }
        .buttonStyle(.borderless)
        .font(.caption)
    }
}
