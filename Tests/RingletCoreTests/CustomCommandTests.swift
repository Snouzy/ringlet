import Foundation
import Testing
@testable import RingletCore

@Test func eachReadyCommandIsASliceUpToFour() {
    let water = CustomCommand(name: "Water", symbol: "drop.fill", line: "log-water")
    let unnamed = CustomCommand(line: "  caffeinate -t 60 &")
    let actions = CommandCatalog.actions(for: [water, CustomCommand(name: "Empty", line: "  "), unnamed])
    #expect(actions.map(\.kind) == [.runCommand, .runCommand])
    #expect(actions.map(\.label) == ["Water", "caffeinate"])
    #expect(actions.map(\.symbol) == ["drop.fill", nil])
    #expect(actions.map(\.id) == [water.id.uuidString, unnamed.id.uuidString])
    #expect(CommandCatalog.actions(for: (0..<6).map { CustomCommand(line: "echo \($0)") }).count == CommandCatalog.maxCount)
}

@Test func commandsSurviveSaving() throws {
    let command = CustomCommand(name: "Water", symbol: "drop.fill", line: "log-water")
    #expect(try JSONDecoder().decode([CustomCommand].self, from: JSONEncoder().encode([command])) == [command])
}

/// Une nouvelle commande a la même direction dans le Finder et ailleurs, sans déplacer personne.
@Test func aNewCommandTakesTheSameFreeHourInBothRings() {
    #expect(RingHours.freeHour(in: [RingHours.fileDefaults, RingHours.textDefaults]) == 11)
    #expect(RingHours.freeHour(in: [RingHours.fileDefaults.merging(["a": 11]) { $1 }]) == nil)
    #expect(RingHours.freeHour(in: [["a": 11, "b": 0]]) == 10)
}

/// Dans l'anneau le plus chargé (photos HEIC, « Redescendre » compris), tout reste à son heure exacte.
@Test func aCommandLeavesTheFinderRingInPlace() {
    let water = CustomCommand(name: "Water", line: "log-water")
    let photo = [URL(fileURLWithPath: "/tmp/IMG.HEIC")]
    let actions = ActionCatalog.actions(for: photo, terminal: "Terminal", editor: "Code", canGoUp: true)
        + CommandCatalog.actions(for: [water]) + [ActionCatalog.revealCopiedPath, ActionCatalog.goDown]
    let hours = RingHours.fileDefaults.merging([water.id.uuidString: 11]) { $1 }
    let laid = RingHours.layout(actions, hours: hours)
    #expect(laid.actions.count == actions.count)
    #expect(laid.actions.last?.command == water)
    #expect(laid.angles.last == RingHours.angle(of: 11))
}

/// Même geste partout : en haut à gauche dans l'anneau des textes (trois textes, Coller, chemin copié) comme dans
/// celui d'un fichier ordinaire, où les voisines s'écartent un peu.
@Test func aCommandKeepsItsDirectionFromOneRingToTheOther() throws {
    let water = CustomCommand(name: "Water", line: "log-water")
    let texts = ["OK", "Commit", "Wiki"].map { TextSnippet(label: $0, text: $0) }
    let inApps = SnippetCatalog.actions(for: texts, paste: true) + CommandCatalog.actions(for: [water]) + [ActionCatalog.revealCopiedPath]
    let onFile = ActionCatalog.actions(for: [URL(fileURLWithPath: "/tmp/notes.txt")], terminal: "Terminal", editor: "Code", canGoUp: true)
        + CommandCatalog.actions(for: [water]) + [ActionCatalog.revealCopiedPath]
    func direction(_ actions: [FileAction], _ hours: [String: Int]) throws -> Double {
        let laid = RingHours.layout(actions, hours: hours.merging([water.id.uuidString: 11]) { $1 })
        return RingGeometry.normalized(laid.angles[try #require(laid.actions.firstIndex { $0.command == water })] - RingHours.angle(of: 11))
    }
    let textHours = RingHours.textDefaults.merging([texts[0].id.uuidString: 0, ActionKind.paste.rawValue: 1]) { $1 }
    for turn in [try direction(inApps, textHours), try direction(onFile, RingHours.fileDefaults)] {
        #expect(min(turn, 360 - turn) <= 30)
    }
}

@Test func theBubbleShowsTheAnswer() async {
    #expect(await CommandRunner.run(CustomCommand(name: "Eau", line: "echo '+20 ml, 0,42 L'")) == .init(text: "+20 ml, 0,42 L", failed: false))
    #expect(await CommandRunner.run(CustomCommand(line: "printf 'a\\n\\n b \\nc\\n'")).text == "a\nb")
    #expect(await CommandRunner.run(CustomCommand(name: "Quiet", line: "true")).text.contains("Quiet"))
}

@Test func aFailureSaysWhy() async {
    let missing = await CommandRunner.run(CustomCommand(name: "Oops", line: "ringlet-no-such-program"))
    #expect(missing.failed && missing.text.contains("ringlet-no-such-program"))
    let silent = await CommandRunner.run(CustomCommand(name: "Oops", line: "exit 3"))
    #expect(silent.failed && silent.text.contains("Oops") && silent.text.contains("3"))
}

@Test func filesArriveAsArgumentsWhateverTheirName() async {
    let files = ["/tmp/un fichier.txt", "/tmp/$(touch pirate);'\".txt"].map { URL(fileURLWithPath: $0) }
    let outcome = await CommandRunner.run(CustomCommand(line: #"printf '%s\n' "$@""#), on: files)
    #expect(outcome == .init(text: files.map(\.path).joined(separator: "\n"), failed: false))
}

/// `… &` laisse un programme derrière : la bulle n'attend pas qu'il finisse.
@Test func aProgramLeftBehindDoesNotHoldTheBubble() async {
    let start = Date()
    let outcome = await CommandRunner.run(CustomCommand(name: "Awake", line: "sleep 5 & echo started"))
    #expect(outcome.text == "started")
    #expect(Date().timeIntervalSince(start) < 3)
}

@Test func homebrewAndLocalProgramsAreFound() async {
    let path = await CommandRunner.run(CustomCommand(line: "echo $PATH | tr ':' '\\n' | grep -c -e '/.local/bin' -e '/opt/homebrew/bin'"))
    #expect(!path.failed)
}
