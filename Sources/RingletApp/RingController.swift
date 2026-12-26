import AppKit
import OSLog
import RingletCore
import SwiftUI

private let log = Logger(subsystem: "io.snouzy.ringlet", category: "anneau")

/// Panneau transparent, non activant : il couvre l'écran du curseur pendant que l'anneau est ouvert,
/// pour recevoir la souris et Échap sans voler le premier plan au Finder.
final class RingPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { true }
}

/// Ouverture, suivi et choix de l'anneau. Raccourci maintenu : relâcher sur un secteur l'exécute ;
/// relâcher sans avoir visé laisse l'anneau ouvert, un clic choisit, Échap ou un clic au centre ferme.
/// D'où vient l'ouverture : le raccourci (sélection du Finder), un fichier sous le curseur, ou le vide d'une fenêtre.
enum TriggerContext: Equatable {
    case selection
    case file(URL)
    case emptyArea(isDesktop: Bool)
}

/// Sur quoi portent les actions de l'anneau ouvert : des fichiers, un dossier, ou l'app au premier plan (ses textes).
enum RingTarget: Equatable {
    case files([URL])
    case folder(URL, isDesktop: Bool)
    case app(String)
}

@MainActor final class RingController {
    var jpegQuality = 0.9
    var ringSize = RingSize.medium
    var look = RingLook()
    var terminal = AppChoice(bundleID: "com.apple.Terminal")
    var editor = AppChoice(bundleID: "com.microsoft.VSCode")
    var snippets: [TextSnippet] = []
    var pasteInTextsRing = false
    var commands: [CustomCommand] = []
    /// Heure de chaque action (réglages), pour l'anneau du Finder et pour celui des textes.
    var fileHours = RingHours.fileDefaults
    var textHours = RingHours.textDefaults

    private let model = RingModel()
    private let panel = RingPanel()
    private var target = RingTarget.files([])
    /// Chemin du presse-papiers montré par « Afficher le chemin copié », lu à l'ouverture de l'anneau.
    private var copiedPath: (url: URL, reveal: ClipboardPath.Reveal)?
    private let copiedPaths = CopiedPathMemory()
    /// Remontées faites depuis l'anneau, pour proposer « Redescendre ».
    private var descent = Descent()
    private var isHolding = false
    private var hasAimed = false
    private var monitors: [Any] = []
    private var hideTask: Task<Void, Never>?

    init() {
        let host = NSHostingView(rootView: RingView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        copiedPaths.start()
    }

    var isOpen: Bool { model.showsRing }

    // MARK: - Déclencheurs

    /// Fichier sous le curseur : s'il fait partie de la sélection du Finder, l'action porte sur toute la sélection,
    /// sinon sur lui seul. Vide d'une fenêtre, ou raccourci sans sélection : anneau du dossier.
    func triggerPressed(_ context: TriggerContext = .selection) {
        guard !isOpen else { return log.notice("Déclencheur ignoré : anneau déjà ouvert") }
        isHolding = true
        open(context)
    }

    func triggerReleased() {
        guard isHolding else { return }
        isHolding = false
        guard isOpen, hasAimed else { return }
        if model.hot != nil { runHot() } else { close() }   // sur la croix ou hors de l'anneau : annuler
    }

    /// Lance une action sans anneau (Services du clic droit) et montre le résultat sous le curseur.
    func run(_ kind: ActionKind, on files: [URL]) {
        guard let point = placeUnderMouse() else { return }
        perform(kind, on: .files(files), messageAt: point)
    }

    // MARK: - Ouverture

    private func placeUnderMouse() -> CGPoint? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return nil }
        place(on: screen)
        return viewPoint(mouse)
    }

    private func open(_ context: TriggerContext) {
        guard let point = placeUnderMouse() else { return }
        let resolved = resolve(context)
        log.notice("Ouverture \(String(describing: context), privacy: .public) → \(String(describing: resolved), privacy: .public)")
        switch resolved {
        case .success(let resolved): show(resolved, at: point)
        case .failure(.notAuthorized):
            showMessage(String(localized: "Allow Ringlet in System Settings › Privacy & Security › Automation › Finder"),
                        isError: true, at: point, duration: 4)
        case .failure(.failed):
            showMessage(String(localized: "Can’t read the Finder"), isError: true, at: point)
        }
    }

    private func resolve(_ context: TriggerContext) -> Result<RingTarget, FinderScript.Failure> {
        // Hors du Finder (et de Ringlet), l'anneau montre les textes de l'app au premier plan et les commandes, s'il y en a.
        if context == .selection, let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           app != "com.apple.finder", app != Bundle.main.bundleIdentifier,
           !SnippetCatalog.snippets(snippets, forApp: app).isEmpty || !CommandCatalog.actions(for: commands).isEmpty {
            return .success(.app(app))
        }
        switch context {
        case .emptyArea(isDesktop: true):
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
            return .success(.folder(desktop, isDesktop: true))
        case .emptyArea(isDesktop: false):
            return FinderScript.frontFolder().map { .folder($0.url, isDesktop: $0.isDesktop) }
        case .file(let url):
            let selection = (try? FinderSelection.read().get()) ?? []
            let inSelection = selection.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path }
            return .success(.files(inSelection ? selection : [url]))
        case .selection:
            switch FinderSelection.read() {
            case .success(let selection) where !selection.isEmpty: return .success(.files(selection))
            case .success: return FinderScript.frontFolder().map { .folder($0.url, isDesktop: $0.isDesktop) }
            case .failure(.notAuthorized): return .failure(.notAuthorized)
            case .failure: return .failure(.failed)
            }
        }
    }

    private func show(_ resolved: RingTarget, at point: CGPoint) {
        log.notice("Anneau en \(point.x), \(point.y) dans un panneau de \(self.panel.frame.width)×\(self.panel.frame.height)")
        var actions: [FileAction]
        switch resolved {
        case .files(let urls):
            let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.standardizedFileURL.path
            let onDesktop = FolderTargets.containing(urls)?.standardizedFileURL.path == desktop
            actions = ActionCatalog.actions(for: urls, terminal: terminal.name, editor: editor.name, canGoUp: !onDesktop)
        case .folder(_, let isDesktop):
            actions = ActionCatalog.folderActions(isDesktop: isDesktop, terminal: terminal.name, editor: editor.name)
        case .app(let app):
            actions = SnippetCatalog.actions(for: SnippetCatalog.snippets(snippets, forApp: app), paste: pasteInTextsRing)
        }
        actions += CommandCatalog.actions(for: commands)
        copiedPath = readCopiedPath()
        if let copied = copiedPath {
            actions.append(ClipboardPath.action(for: copied.url, opensFolder: copied.reveal == .openFolder))
        }
        if let folder = Self.shownFolder(of: resolved) {
            descent.sync(showing: folder)
            if let step = descent.step(showing: folder) { actions.append(Descent.action(for: step)) }
        }
        guard !actions.isEmpty else { return showMessage(String(localized: "No action here"), isError: true, at: point) }

        target = resolved
        hasAimed = false
        hideTask?.cancel()
        model.message = nil
        let isTexts = if case .app = resolved { true } else { false }
        let ring = RingHours.ring(actions, hours: isTexts ? textHours : fileHours, size: ringSize)
        model.actions = ring.actions
        model.geometry = ring.geometry
        model.look = look
        model.center = RingGeometry.clampedCenter(point, outerRadius: model.geometry.radius + 40,
                                                  in: CGRect(origin: .zero, size: panel.frame.size))
        model.hot = nil
        model.cancelHot = false
        model.isOpen = false
        model.showsRing = true
        panel.ignoresMouseEvents = false
        panel.orderFrontRegardless()
        panel.makeKey()
        startMonitoring()
        DispatchQueue.main.async { [model] in model.isOpen = true }
    }

    /// Dossier que montre la fenêtre de l'anneau : celui des fichiers, ou le dossier lui-même.
    private static func shownFolder(of target: RingTarget) -> String? {
        switch target {
        case .files(let urls): FolderTargets.containing(urls)?.path
        case .folder(let folder, _): folder.path
        case .app: nil
        }
    }

    private func place(on screen: NSScreen) {
        if panel.frame != screen.frame { panel.setFrame(screen.frame, display: false) }
    }

    /// Point écran AppKit (origine en bas à gauche de l'écran principal) → point de la vue (origine en haut à gauche).
    private func viewPoint(_ screenPoint: NSPoint) -> CGPoint {
        CGPoint(x: screenPoint.x - panel.frame.minX, y: panel.frame.maxY - screenPoint.y)
    }

    // MARK: - Suivi

    private func startMonitoring() {
        stopMonitoring()
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: moves.union([.leftMouseDown, .keyDown])) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        } as Any)
        // Souris au-dessus d'une autre fenêtre ou d'un autre écran : le moniteur global prend le relais.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.track() }
        }) { monitors.append(global) }
    }

    private func stopMonitoring() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
    }

    /// true si l'évènement est consommé.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .keyDown:
            if event.keyCode == 53 { close(); return true }                       // Échap
            if event.keyCode == 36 || event.keyCode == 76 { runHot(); return true } // Entrée
            return false
        case .leftMouseDown:
            track()
            // Hors de l'anneau ou sur la croix, rien n'est visé : le clic ferme.
            if model.hot != nil { runHot() } else { close() }
            return true
        default:
            track()
            return false
        }
    }

    private func track() {
        guard isOpen else { return }
        let point = viewPoint(NSEvent.mouseLocation)
        let dx = point.x - model.center.x, dy = point.y - model.center.y
        let hot = model.geometry.sector(dx: dx, dy: dy)
        if model.geometry.isAiming(dx: dx, dy: dy) { hasAimed = true }
        if hot != model.hot { model.hot = hot }
        let cancel = hasAimed && hot == nil
        if cancel != model.cancelHot { model.cancelHot = cancel }
    }

    // MARK: - Choix

    private func runHot() {
        guard let hot = model.hot, model.actions.indices.contains(hot) else { return }
        let action = model.actions[hot], center = model.center
        close()
        if let snippet = action.snippet { return type(snippet, messageAt: center) }
        if let command = action.command { return run(command, messageAt: center) }
        perform(action.kind, on: target, messageAt: center)
    }

    /// Fichiers visés par l'anneau ouvert ; le dossier pour l'anneau du dossier, rien hors du Finder.
    private static func urls(of target: RingTarget) -> [URL] {
        switch target {
        case .files(let files): files
        case .folder(let folder, _): [folder]
        case .app: []
        }
    }

    /// La bulle montre ce que répond la commande ; une roue d'abord si elle dure, pas plus de dix secondes.
    private func run(_ command: CustomCommand, messageAt center: CGPoint) {
        let urls = Self.urls(of: target)
        // Un anneau rouvert entre-temps garde sa place : pas de bulle par-dessus.
        let waiting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.3))
            guard let self, !Task.isCancelled, !self.isOpen else { return }
            self.showMessage(command.label, isError: false, at: center, duration: 10, busy: true)
        }
        Task { [weak self] in
            let outcome = await CommandRunner.run(command, on: urls)
            waiting.cancel()
            guard let self, !self.isOpen else { return }
            self.showMessage(outcome.text, isError: outcome.failed, at: center, duration: outcome.failed ? 3 : 1.6)
        }
    }

    private func perform(_ kind: ActionKind, on target: RingTarget, messageAt center: CGPoint) {
        let urls = Self.urls(of: target)
        switch kind {
        case .copyPath:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(PathCopy.text(for: urls), forType: .string)
            showMessage(PathCopy.summary(count: urls.count), isError: false, at: center)
        case .openTerminal:
            open(FolderTargets.folders(for: urls), with: terminal, messageAt: center)
        case .openEditor:
            open(urls, with: editor, messageAt: center)
        case .quickLook:
            QuickLook.shared.show(urls)
        case .paste:
            afterPanelLeaves(messageAt: center) { TextTyper.paste() }
        case .revealCopiedPath:
            if let copied = copiedPath { reveal(copied.url, copied.reveal, messageAt: center) }
        case .goUp:
            // Comme ⌘↑ dans la fenêtre qui montre l'élément, fichier ou dossier ; pour l'anneau d'un dossier,
            // l'élément est ce dossier, que montre sa propre fenêtre.
            let result: Result<(from: String, to: String)?, FinderScript.Failure>
            var item: String?
            if case .folder(let folder, _) = target {
                result = FinderScript.goUp(showing: folder.path + "/", fallback: folder)
            } else if let first = urls.first, let shown = FolderTargets.containing(urls) {
                result = FinderScript.goUp(showing: first.path, fallback: shown)
                item = first.path
            } else { return }
            if case .success(let moved?) = result { descent.wentUp(from: moved.from, to: moved.to, item: item) }
            report(result.map { _ in }, at: center)
        case .goDown:
            guard let folder = Self.shownFolder(of: target), let step = descent.step(showing: folder) else { return }
            let result = FinderScript.goDown(from: step.parent, into: step.child, select: step.item)
            if case .success = result { descent.wentDown() }
            report(result, at: center)
        case .newFolder:
            report(FinderScript.newFolder(in: urls[0]), at: center)
            // Avec l'Accessibilité, on entre directement dans le renommage, comme ⇧⌘N.
            if AXIsProcessTrusted() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { Self.pressReturn() }
            }
        default:
            createFiles(kind, from: urls, messageAt: center)
        }
    }

    private func type(_ snippet: TextSnippet, messageAt center: CGPoint) {
        afterPanelLeaves(messageAt: center) { TextTyper.type(snippet.text, pressReturn: snippet.pressReturn) }
    }

    /// Frappe dans l'app au premier plan (texte, ⌘V) : demande l'Accessibilité, et attend que le panneau soit parti
    /// pour que le clavier soit revenu à l'app.
    private func afterPanelLeaves(messageAt center: CGPoint, _ keystrokes: @escaping @MainActor () -> Void) {
        guard TextTyper.canType else {
            Permissions.requestAccessibility()
            return showMessage(String(localized: "Typing a text needs the Accessibility permission"), isError: true, at: center, duration: 3)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: keystrokes)
    }

    private func createFiles(_ kind: ActionKind, from files: [URL], messageAt center: CGPoint) {
        let quality = jpegQuality
        if kind.videoPreset != nil {
            showMessage(files.count == 1 ? String(localized: "Exporting \(files[0].lastPathComponent)…")
                                       : String(localized: "Exporting \(files.count) videos…"),
                        isError: false, at: center, busy: true)
        }
        Task { [weak self] in
            let results = await Task.detached(priority: .userInitiated) {
                await ActionRunner.run(kind, on: files, jpegQuality: quality)
            }.value
            let summary = ResultSummary(results: results)
            self?.showMessage(summary.text, isError: summary.hasFailures, at: center)
        }
    }

    private func open(_ folders: [URL], with app: AppChoice, messageAt center: CGPoint) {
        guard let appURL = app.url else {
            return showMessage(String(localized: "\(app.name) not found: pick another app in Settings"), isError: true, at: center)
        }
        NSWorkspace.shared.open(folders, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Chemin à montrer (presse-papiers, sinon le dernier copié) et ce qu'en fait le Finder.
    private func readCopiedPath() -> (url: URL, reveal: ClipboardPath.Reveal)? {
        guard let url = copiedPaths.latest else { return nil }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
        let reveal = ClipboardPath.reveal(url, isFolder: isFolder.boolValue,
                                          isPackage: NSWorkspace.shared.isFilePackage(atPath: url.path))
        return (url, reveal)
    }

    /// Jamais `open` sur l'élément lui-même : un fichier lancerait l'aperçu, une app se lancerait.
    private func reveal(_ url: URL, _ reveal: ClipboardPath.Reveal, messageAt center: CGPoint) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return showMessage(String(localized: "The copied path no longer exists"), isError: true, at: center)
        }
        switch reveal {
        case .selectInFolder:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .openFolder:
            guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder") else { return }
            NSWorkspace.shared.open([url], withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func report(_ result: Result<Void, FinderScript.Failure>, at center: CGPoint) {
        guard case .failure(let failure) = result else { return }
        showMessage(failure == .notAuthorized ? String(localized: "Allow Ringlet to control the Finder in System Settings")
                                              : String(localized: "The Finder couldn’t do it"), isError: true, at: center)
    }

    private static func pressReturn() {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    /// Retire toujours le panneau : resté devant, ce calque plein écran prendrait les clics et le clavier
    /// (aperçu, terminal…). La bulle d'un résultat le remet devant, sans clics.
    private func close() {
        stopMonitoring()
        isHolding = false
        model.isOpen = false
        model.hot = nil
        model.cancelHot = false
        model.showsRing = false
        panel.ignoresMouseEvents = true
        panel.orderOut(nil)
    }

    /// Bulle sous le curseur, le temps de `duration`. `busy` : action longue, une roue ; sans `duration`, la bulle reste
    /// jusqu'au message suivant.
    private func showMessage(_ text: String, isError: Bool, at point: CGPoint, duration: Double? = nil, busy: Bool = false) {
        withAnimation(.easeOut(duration: 0.15)) {
            model.message = text
            model.messageIsError = isError
            model.messageIsBusy = busy
        }
        model.center = point
        panel.ignoresMouseEvents = true
        panel.orderFrontRegardless()
        hideTask?.cancel()
        guard duration != nil || !busy else { return }
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration ?? 1.6))
            guard let self, !Task.isCancelled, !self.isOpen else { return }
            self.model.message = nil
            self.panel.orderOut(nil)
        }
    }
}
