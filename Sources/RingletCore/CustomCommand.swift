import Foundation

/// Une commande de l'utilisateur, une tranche de chaque anneau : une ligne de shell, lancée d'un geste.
public struct CustomCommand: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    /// SF Symbol montré dans la tranche ; vide, on y écrit le nom.
    public var symbol: String
    /// Ligne pour zsh. `"$@"` : les fichiers choisis dans le Finder, ou le dossier de la fenêtre.
    public var line: String

    public init(id: UUID = UUID(), name: String = "", symbol: String = "", line: String = "") {
        self.id = id; self.name = name; self.symbol = symbol; self.line = line
    }

    public var isReady: Bool { !trimmed(line).isEmpty }

    /// Le nom, sinon le premier mot de la ligne.
    public var label: String {
        let name = trimmed(name)
        return name.isEmpty ? String(trimmed(line).split(separator: " ").first ?? "") : name
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

public enum CommandCatalog {
    /// Au-delà, l'anneau du Finder, déjà fourni, n'a plus d'heure libre à donner.
    public static let maxCount = 4

    /// Les commandes prêtes, chacune sa tranche, dans tous les anneaux.
    public static func actions(for commands: [CustomCommand]) -> [FileAction] {
        commands.filter(\.isReady).prefix(maxCount).map {
            FileAction(kind: .runCommand, shortLabel: $0.label, symbol: $0.symbol.isEmpty ? nil : $0.symbol, label: $0.label, command: $0)
        }
    }
}

public enum CommandRunner {
    /// Ce que montre la bulle.
    public struct Outcome: Sendable, Equatable {
        public var text: String
        public var failed: Bool
    }

    /// Dossiers où chercher les programmes, en plus du PATH court que macOS donne aux apps. Pas de shell de connexion
    /// (`zsh -l`) : il relirait tout le profil à chaque geste.
    static let searchPath = ["~/.local/bin", "~/bin", "/opt/homebrew/bin", "/usr/local/bin"].map { ($0 as NSString).expandingTildeInPath }

    /// Lance la ligne et attend sa fin. La sortie passe par un fichier : un programme laissé en arrière-plan (`… &`)
    /// garderait un tube ouvert, et on l'attendrait pour toujours.
    public static func run(_ command: CustomCommand, on urls: [URL] = []) async -> Outcome {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ringlet-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let status: Int32
        do {
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            status = try await launch(command.line, arguments: urls.map(\.path), output: output)
        } catch {
            return Outcome(text: error.localizedDescription, failed: true)
        }
        let text = (try? Data(contentsOf: file)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return outcome(name: command.label, status: status, output: text)
    }

    private static func launch(_ line: String, arguments: [String], output: FileHandle) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", line, "ringlet"] + arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = (searchPath + [environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = output
        return try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    /// Réussite : les deux premières lignes. Échec : la dernière, où les programmes disent pourquoi.
    static func outcome(name: String, status: Int32, output: String) -> Outcome {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if status == 0 {
            let text = lines.prefix(2).map { TextSnippet.truncated($0, to: 60) }.joined(separator: "\n")
            return Outcome(text: text.isEmpty ? String(localized: "\(name): done") : text, failed: false)
        }
        return Outcome(text: lines.last.map { TextSnippet.truncated($0, to: 120) } ?? String(localized: "\(name) failed (code \(Int(status)))"), failed: true)
    }
}
