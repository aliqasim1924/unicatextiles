import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var supabaseURL = ""
    @State private var anonKey = ""
    @State private var showKey = false

    private let bitrates = [2500, 4500, 6000, 8000, 10000]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Server", selection: Binding(
                        get: { serverChoice },
                        set: { choice in
                            if choice == "rtmps" { model.updateStream { $0.serverURL = StreamConfig.youtubeRTMPS } }
                            if choice == "rtmp" { model.updateStream { $0.serverURL = StreamConfig.youtubeRTMP } }
                            if choice == "custom", serverChoice != "custom" { model.updateStream { $0.serverURL = "rtmp://" } }
                        })) {
                        Text("YouTube (secure RTMPS)").tag("rtmps")
                        Text("YouTube (RTMP)").tag("rtmp")
                        Text("Custom").tag("custom")
                    }
                    if serverChoice == "custom" {
                        TextField("rtmp://server/app", text: Binding(
                            get: { model.stream.serverURL },
                            set: { v in model.updateStream { $0.serverURL = v } }))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    HStack {
                        Group {
                            if showKey {
                                TextField("Stream key", text: $model.streamKey)
                            } else {
                                SecureField("Stream key", text: $model.streamKey)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button { showKey.toggle() } label: { Image(systemName: showKey ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                    }
                } header: {
                    Text("YouTube")
                } footer: {
                    Text("YouTube Studio → Create → Go live → Stream → copy the Stream key. It's stored in the iPhone Keychain. Turn on Auto-start and turn off Auto-stop so a network blip doesn't end the broadcast.")
                }
                .disabled(model.isStreaming)

                Section {
                    Picker("Quality", selection: Binding(get: { model.stream.resolution }, set: { r in model.updateStream { $0.resolution = r } })) {
                        ForEach(Resolution.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Frame rate", selection: Binding(get: { model.stream.fps }, set: { f in model.updateStream { $0.fps = f } })) {
                        ForEach([25, 30, 50, 60], id: \.self) { Text("\($0) fps").tag($0) }
                    }
                    Picker("Max bitrate", selection: Binding(get: { model.stream.bitrateKbps }, set: { b in model.updateStream { $0.bitrateKbps = b } })) {
                        ForEach(bitrates, id: \.self) { Text(String(format: "%.1f Mbps", Double($0) / 1000)).tag($0) }
                    }
                    Toggle("Send microphone audio", isOn: Binding(get: { model.stream.audioEnabled }, set: { a in model.updateStream { $0.audioEnabled = a } }))
                } header: {
                    Text("Video")
                } footer: {
                    Text("1080p30 at 6 Mbps suits most 4G/5G. On weak signal use 720p at 2.5–4.5 Mbps. The app lowers the bitrate automatically if the network struggles and recovers when it improves. Floodlights on 50 Hz mains: 25 or 50 fps.")
                }
                .disabled(model.isStreaming)

                Section {
                    TextField("https://xxxx.supabase.co", text: $supabaseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("anon public key", text: $anonKey, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.caption.monospaced())
                        .lineLimit(1...4)
                    Button("Save & reconnect") {
                        model.updateFeed(url: supabaseURL, anonKey: anonKey)
                    }
                    HStack {
                        Text("Status")
                        Spacer()
                        Text(model.feedStatus.label).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Scorer connection (Supabase)")
                } footer: {
                    Text("Same values as the scorer web app's .env: Supabase → Project Settings → API → Project URL and anon public key. Read-only; safe to keep on the phone.")
                }

                Section("About") {
                    LabeledContent("Camera format", value: model.caps.activeFormat)
                    LabeledContent("Encoder target", value: "\(model.stats.bitrateTargetKbps > 0 ? model.stats.bitrateTargetKbps : model.stream.bitrateKbps) kbps")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                supabaseURL = model.feedConfig.supabaseURL
                anonKey = model.feedConfig.anonKey
            }
        }
    }

    private var serverChoice: String {
        switch model.stream.serverURL {
        case StreamConfig.youtubeRTMPS: return "rtmps"
        case StreamConfig.youtubeRTMP: return "rtmp"
        default: return "custom"
        }
    }
}
