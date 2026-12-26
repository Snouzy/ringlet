import RingletCore
import SwiftUI

/// Commandes de l'utilisateur : une ligne de shell par tranche, dans l'anneau du Finder et dans celui des autres apps.
struct CommandsTab: View {
    @Bindable var prefs: Preferences

    var body: some View {
        Form {
            Section {
                Text("A slice of your own in every ring: Ringlet runs the command and shows its answer in a bubble. In the Finder, \"$@\" stands for the selected files.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            ForEach($prefs.commands) { $command in
                Section {
                    CommandEditor(command: $command) { prefs.removeCommand(command) }
                }
            }
            Section {
                Button("Add a command", systemImage: "plus") { prefs.addCommand() }
                    .disabled(prefs.commands.count >= CommandCatalog.maxCount)
                if !prefs.commands.isEmpty {
                    Text("Move it on the dial in Actions, once for the Finder and once for the other apps.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct CommandEditor: View {
    @Binding var command: CustomCommand
    let onDelete: () -> Void
    @State private var outcome: CommandRunner.Outcome?
    @State private var isRunning = false

    /// Quelques symboles qui se lisent bien en petit.
    private static let symbols = ["drop.fill", "cup.and.saucer.fill", "timer", "moon.fill", "lock.fill", "bolt.fill", "play.fill",
                                  "music.note", "house.fill", "paperplane.fill", "hammer.fill", "wand.and.stars", "star.fill",
                                  "bookmark.fill", "note.text", "arrow.triangle.2.circlepath"]

    var body: some View {
        TextField("Name", text: $command.name, prompt: Text("Keep awake"))
        TextField("Command", text: $command.line, prompt: Text(verbatim: "caffeinate -t 3600 &"), axis: .vertical)
            .lineLimit(1...4)
            .font(.body.monospaced())
        HStack {
            Picker("Icon", selection: $command.symbol) {
                Text("Name").tag("")
                ForEach(Self.symbols + (Self.symbols.contains(command.symbol) || command.symbol.isEmpty ? [] : [command.symbol]), id: \.self) {
                    Image(systemName: $0).tag($0)
                }
            }
            .fixedSize()
            Spacer()
            Button("Try") { run() }.disabled(!command.isReady || isRunning)
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(String(localized: "Delete this command"))
                .accessibilityLabel(String(localized: "Delete this command"))
        }
        if let outcome {
            Label(outcome.text, systemImage: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(outcome.failed ? .orange : .secondary).font(.callout)
        }
    }

    private func run() {
        isRunning = true
        outcome = nil
        Task {
            outcome = await CommandRunner.run(command)
            isRunning = false
        }
    }
}
