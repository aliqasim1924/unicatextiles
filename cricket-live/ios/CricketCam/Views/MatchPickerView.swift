import SwiftUI

/// Pick which match's score to put on the stream. Lists the newest matches from the scorer.
struct MatchPickerView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var matches: [MatchSummary] = []
    @State private var loading = false
    @State private var error: String?
    @State private var manualId = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Circle().fill(model.feedStatus == .live ? Color.green : Color.orange).frame(width: 8, height: 8)
                        Text(model.feedConfig.matchTitle ?? "No match selected")
                        Spacer()
                        Text(model.feedStatus.label).font(.caption).foregroundStyle(.secondary)
                    }
                    if let s = model.score {
                        Text(s.scoreLine).font(.headline.monospacedDigit())
                    }
                    if model.feedConfig.matchId != nil {
                        Button("Stop showing a match", role: .destructive) { model.selectMatch(id: nil, title: nil) }
                    }
                } header: {
                    Text("On the stream now")
                }

                Section {
                    if loading { ProgressView() }
                    if let error { Text(error).foregroundStyle(.red).font(.callout) }
                    ForEach(matches) { m in
                        Button {
                            model.selectMatch(id: m.id, title: m.title)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(m.title).font(.body.bold())
                                    if let s = m.state { Text(s.scoreLine).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                Text(m.status.replacingOccurrences(of: "_", with: " "))
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(m.status == "live" ? Color.red : Color.gray.opacity(0.4), in: Capsule())
                                if m.id == model.feedConfig.matchId { Image(systemName: "checkmark").foregroundStyle(.green) }
                            }
                        }
                        .foregroundStyle(.primary)
                    }
                } header: {
                    Text("Matches from the scorer")
                } footer: {
                    Text("Create the match on the laptop first, then pick it here. The scorebar updates on the stream within about a second of each ball.")
                }

                Section("Or paste a match ID") {
                    HStack {
                        TextField("Match ID from the scorer page", text: $manualId)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Use") {
                            model.selectMatch(id: manualId, title: "Match \(manualId.prefix(8))")
                            dismiss()
                        }
                        .disabled(manualId.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .navigationTitle("Match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button { Task { await load() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        loading = true
        error = nil
        do {
            matches = try await model.feed.listMatches()
            if matches.isEmpty { error = "No matches yet — create one in the scorer on your laptop." }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
