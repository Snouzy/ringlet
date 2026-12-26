import Combine
import RingletCore
import ServiceManagement
import SwiftUI

/// Fenêtre des réglages à la manière de macOS (Safari, Mail…) : une rubrique par icône dans la barre d'outils,
/// le titre suit la rubrique et la fenêtre prend la hauteur de chacune.
enum SettingsWindow {
    static let width: CGFloat = 560

    /// Rubriques, dans l'ordre de la barre d'outils.
    static let sections: [(title: String, symbol: String)] = [
        (String(localized: "General"), "gearshape"),
        (String(localized: "Appearance"), "paintpalette"),
        (String(localized: "Triggers"), "cursorarrow.click.2"),
        (String(localized: "Actions"), "circle.grid.cross"),
        (String(localized: "Texts"), "text.bubble"),
        (String(localized: "Commands"), "apple.terminal"),
        (String(localized: "Permissions"), "lock.shield"),
    ]

    @MainActor static func make(prefs: Preferences, shortcutTaken: @escaping () -> Bool,
                                onRecordingShortcut: @escaping (Bool) -> Void) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true
        let views: [AnyView] = [
            AnyView(GeneralTab(prefs: prefs)),
            AnyView(AppearanceTab(prefs: prefs)),
            AnyView(TriggersTab(prefs: prefs, shortcutTaken: shortcutTaken, onRecordingShortcut: onRecordingShortcut)),
            AnyView(ActionsTab(prefs: prefs)),
            AnyView(TextsTab(prefs: prefs)),
            AnyView(CommandsTab(prefs: prefs)),
            AnyView(PermissionsTab()),
        ]
        for (section, view) in zip(sections, views) {
            // Chaque rubrique prend la hauteur de son contenu ; la fenêtre suit quand on change de rubrique.
            // Les textes et les commandes, dont la liste s'allonge, défilent dans une hauteur fixe.
            let sized = [String(localized: "Texts"), String(localized: "Commands")].contains(section.title)
                ? AnyView(view.frame(width: width, height: 560))
                : AnyView(view.scrollDisabled(true).fixedSize(horizontal: false, vertical: true).frame(width: width))
            let host = NSHostingController(rootView: sized)
            host.sizingOptions = [.preferredContentSize]
            host.title = section.title
            let item = NSTabViewItem(viewController: host)
            item.label = section.title
            item.image = NSImage(systemSymbolName: section.symbol, accessibilityDescription: section.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        return window
    }
}

private struct GeneralTab: View {
    @Bindable var prefs: Preferences
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    private let isBundled = Bundle.main.bundleURL.pathExtension == "app"

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    if let shortcut = prefs.shortcut {
                        Text("Select files in the Finder, hold \(shortcut.title), move toward an action and let go.")
                    } else {
                        Text("Select files in the Finder, hold the shortcut or the mouse button chosen in Triggers, move toward an action and let go.")
                    }
                    Text("Let go without aiming and the ring stays open: click to choose, Esc to close.")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .padding(.vertical, 4)
                if prefs.shortcut == nil && prefs.mouseTriggers.isEmpty {
                    Label("No shortcut or mouse button yet: choose one in Triggers.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
            Section {
                Toggle("Open Ringlet at login", isOn: Binding(get: { launchAtLogin }, set: setLaunchAtLogin))
                    .disabled(!isBundled)
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Style, taille et couleurs de l'anneau, avec un anneau d'exemple à viser à la souris.
struct AppearanceTab: View {
    @Bindable var prefs: Preferences
    @State private var hot: Int?
    @State private var cancelHot = false

    /// `hot` : secteur allumé d'entrée, pour les captures du README.
    init(prefs: Preferences, hot: Int? = nil) {
        self.prefs = prefs
        _hot = State(initialValue: hot)
    }
    @State private var isOpen = true
    private let sample = ActionCatalog.actions(for: [URL(fileURLWithPath: "/Users/exemple/IMG_8271.HEIC")],
                                               terminal: "Terminal", editor: "VS Code", canGoUp: true)

    var body: some View {
        VStack(spacing: 0) {
            preview
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .padding([.horizontal, .top], 20)
            Form {
                Section("Ring") {
                    Picker("Style", selection: $prefs.ringStyle) {
                        ForEach(RingStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Picker("Size", selection: $prefs.ringSize) {
                        ForEach(RingSize.allCases) { Text($0.label).tag($0) }
                    }
                    LabeledContent("Color") { AccentPicker(accent: $prefs.accent) }
                    if prefs.ringStyle == .glass {
                        LabeledContent("Glass opacity") {
                            HStack {
                                Slider(value: $prefs.glassOpacity, in: GlassOpacity.range, step: 0.01).frame(width: 110)
                                Text("\(Int((prefs.glassOpacity * 100).rounded()))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                            }
                        }
                    }
                }
                Section {
                    Toggle("Reduce motion", isOn: $prefs.reduceMotion)
                    Button("Replay opening", action: replay)
                }
            }
            .formStyle(.grouped)
        }
    }

    private var preview: some View {
        GeometryReader { proxy in
            let (actions, geometry) = RingHours.ring(sample, hours: prefs.resolvedFileHours, size: prefs.ringSize)
            let center = CGPoint(x: proxy.size.width / 2, y: proxy.size.height / 2 - 18)
            ZStack {
                Wallpaper()
                RingFace(actions: actions, geometry: geometry, hot: hot, cancelHot: cancelHot, isOpen: isOpen, look: prefs.look)
                    .position(center)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hot = geometry.sector(dx: point.x - center.x, dy: point.y - center.y)
                    cancelHot = hot == nil
                case .ended:
                    hot = nil
                    cancelHot = false
                }
            }
        }
        .clipped()
        .accessibilityLabel("Ring preview")
    }

    private func replay() {
        isOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { isOpen = true }
    }
}

/// Fond d'écran d'exemple derrière l'aperçu, pour juger le verre et le flou.
private struct Wallpaper: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors: [Color] = scheme == .dark
            ? [Color(red: 0.12, green: 0.24, blue: 0.47), Color(red: 0.05, green: 0.06, blue: 0.11), Color(red: 0.29, green: 0.12, blue: 0.37)]
            : [Color(red: 0.79, green: 0.87, blue: 0.99), Color(red: 0.95, green: 0.93, blue: 0.96), Color(red: 1, green: 0.84, blue: 0.76)]
        ZStack {
            LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
            // Quelques lignes de fichiers, comme une fenêtre du Finder derrière l'anneau.
            VStack(alignment: .leading, spacing: 7) {
                ForEach(["IMG_8271\(String(localized: "-no-gps")).HEIC", "IMG_8271.HEIC", "IMG_8271.jpg", "IMG_8271.png",
                         String(localized: "beach-summer.HEIC")], id: \.self) { name in
                    Text(name)
                        .font(.system(size: 11))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(name == "IMG_8271.HEIC" ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(name == "IMG_8271.HEIC" ? Color.white : Color.primary.opacity(0.75))
                }
            }
            .padding(12)
            .frame(width: 210, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(16)
        }
    }
}

/// Pastilles des couleurs d'accent de macOS ; la première suit le réglage du système.
private struct AccentPicker: View {
    @Binding var accent: RingAccent

    var body: some View {
        HStack(spacing: 6) {
            ForEach(RingAccent.allCases) { option in
                Button { accent = option } label: {
                    Circle()
                        .fill(option == .system
                              ? AnyShapeStyle(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .pink, .red], center: .center))
                              : AnyShapeStyle(option.color))
                        .frame(width: 14, height: 14)
                        .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
                        .padding(2)
                        .overlay(Circle().strokeBorder(option == accent ? option.color : .clear, lineWidth: 1.5))
                }
                .buttonStyle(.plain)
                .help(option.label)
                .accessibilityLabel(option.label)
                .accessibilityAddTraits(option == accent ? .isSelected : [])
            }
        }
    }
}

private struct TriggersTab: View {
    @Bindable var prefs: Preferences
    let shortcutTaken: () -> Bool
    let onRecordingShortcut: (Bool) -> Void
    @State private var trusted = Permissions.accessibility == .granted
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section("Keyboard") {
                LabeledContent("Shortcut to hold") {
                    ShortcutRecorder(combo: $prefs.shortcut, onRecording: onRecordingShortcut)
                }
                if prefs.shortcut != nil && shortcutTaken() {
                    Text("macOS or another app already uses this shortcut: pick another one.")
                        .foregroundStyle(.orange).font(.callout)
                }
            }
            Section("Mouse") {
                Toggle("Right-click hold (in the Finder)", isOn: $prefs.holdRightInFinder)
                if prefs.holdRightInFinder {
                    LabeledContent("Delay before the ring") {
                        HStack {
                            Slider(value: $prefs.holdDelay, in: 0.15...0.6, step: 0.01).frame(width: 160)
                            Text("\(Int(prefs.holdDelay * 1000)) ms").monospacedDigit().frame(width: 56, alignment: .trailing)
                        }
                    }
                    Text("A quick right-click still opens the usual Finder menu.").foregroundStyle(.secondary).font(.callout)
                }
                Picker("Button, anywhere", selection: $prefs.mouseButton) {
                    ForEach(MouseButton.allCases) { Text($0.label).tag($0) }
                }
                if prefs.mouseButton != .none {
                    Text("Hold it, move toward a slice and let go: the slice runs. Its usual click no longer reaches the apps.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                if !prefs.mouseTriggers.isEmpty && !trusted {
                    HStack {
                        Label("The mouse needs the Accessibility permission.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") {
                            Permissions.requestAccessibility()
                            Permissions.openAccessibilitySettings()
                        }
                    }
                    .font(.callout)
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = Permissions.accessibility == .granted }
    }
}

struct ActionsTab: View {
    @Bindable var prefs: Preferences
    @State private var dial = DialRing.files

    /// Les deux anneaux dont on règle les heures : celui du Finder (fichiers et dossier), celui des textes.
    private enum DialRing { case files, texts }

    var body: some View {
        Form {
            Section("Apps") {
                AppPicker(title: "Terminal", choice: $prefs.terminal, candidates: AppChoice.terminals)
                AppPicker(title: "Editor", choice: $prefs.editor, candidates: AppChoice.editors)
            }
            Section("Positions in the ring") {
                Picker("Ring", selection: $dial) {
                    Text("Files and folders").tag(DialRing.files)
                    Text("Texts").tag(DialRing.texts)
                }
                .pickerStyle(.segmented).labelsHidden()
                HourDial(actions: dialActions, hours: dial == .files ? prefs.resolvedFileHours : prefs.resolvedTextHours) { action, hour in
                    if dial == .files { prefs.fileHours[action.id] = hour } else { prefs.textHours[action.id] = hour }
                }
                .frame(maxWidth: .infinity)
                HStack(alignment: .firstTextBaseline) {
                    Text("Drag an action to its hour. The ring keeps these directions; when few actions apply, they spread out so they don’t crowd.")
                        .foregroundStyle(.secondary).font(.callout)
                    Spacer()
                    Button("Reset") { if dial == .files { prefs.fileHours = [:] } else { prefs.textHours = [:] } }
                        .disabled(dial == .files ? prefs.fileHours.isEmpty : prefs.textHours.isEmpty)
                }
            }
            Section("Photos") {
                LabeledContent("JPG quality") {
                    HStack {
                        Slider(value: $prefs.jpegQuality, in: 0.5...1, step: 0.05).frame(width: 180)
                        Text("\(Int((prefs.jpegQuality * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Text("Created files (JPG, PNG, copies without GPS, videos) go next to the originals, which are never modified.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
        .formStyle(.grouped)
    }

    private var dialActions: [FileAction] {
        switch dial {
        case .files:
            ActionCatalog.everyFileAction(terminal: prefs.terminal.name, editor: prefs.editor.name)
                + CommandCatalog.actions(for: prefs.commands)
        case .texts:
            SnippetCatalog.actions(for: prefs.snippets.filter { !$0.text.isEmpty }, paste: prefs.pasteInTextsRing)
                + CommandCatalog.actions(for: prefs.commands) + [ActionCatalog.revealCopiedPath]
        }
    }
}

/// Textes que l'anneau tape hors du Finder : un par tranche, dans les apps choisies.
struct TextsTab: View {
    @Bindable var prefs: Preferences
    @State private var trusted = Permissions.accessibility == .granted
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                Text("Outside the Finder, the ring shows the texts of the app in front (up to \(SnippetCatalog.maxPerRing)) and types the one you pick where your cursor is.")
                    .foregroundStyle(.secondary).font(.callout)
                Toggle("Offer Paste (⌘V) in the ring", isOn: $prefs.pasteInTextsRing)
                if !trusted {
                    HStack {
                        Label("Typing needs the Accessibility permission.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Allow…") {
                            Permissions.requestAccessibility()
                            Permissions.openAccessibilitySettings()
                        }
                    }
                    .font(.callout)
                }
            }
            ForEach($prefs.snippets) { $snippet in
                Section {
                    SnippetEditor(snippet: $snippet) { prefs.snippets.removeAll { $0.id == snippet.id } }
                }
            }
            Section {
                Button("Add a text", systemImage: "plus") { prefs.snippets.append(TextSnippet()) }
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in trusted = Permissions.accessibility == .granted }
    }
}

private struct SnippetEditor: View {
    @Binding var snippet: TextSnippet
    let onDelete: () -> Void

    var body: some View {
        TextField("Text", text: $snippet.text, prompt: Text("OK, yes go ahead."), axis: .vertical)
            .lineLimit(1...4)
        TextField("Label in the ring", text: $snippet.label, prompt: Text(snippet.shortLabel.isEmpty ? "OK go" : snippet.shortLabel))
        HStack {
            Toggle("Press Return after", isOn: $snippet.pressReturn).toggleStyle(.checkbox)
            Spacer()
            SnippetApps(apps: $snippet.apps)
            Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help(String(localized: "Delete this text"))
                .accessibilityLabel(String(localized: "Delete this text"))
        }
    }
}

/// Apps où le texte apparaît : toutes, ou celles de la liste.
private struct SnippetApps: View {
    @Binding var apps: [String]

    var body: some View {
        HStack(spacing: 6) {
            if apps.isEmpty {
                Text("All apps").foregroundStyle(.secondary)
            }
            ForEach(apps, id: \.self) { id in
                HStack(spacing: 3) {
                    Text(AppChoice(bundleID: id).name)
                    Button { apps.removeAll { $0 == id } } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel(String(localized: "Remove \(AppChoice(bundleID: id).name)"))
                }
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(Color.primary.opacity(0.08), in: Capsule())
            }
            Menu {
                ForEach(Self.runningApps.filter { !apps.contains($0.bundleID) }) { app in
                    Button(app.name) { apps.append(app.bundleID) }
                }
                Divider()
                Button("Other…") { if let app = AppChoice.pick(), !apps.contains(app.bundleID) { apps.append(app.bundleID) } }
                if !apps.isEmpty {
                    Divider()
                    Button("All apps") { apps.removeAll() }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(String(localized: "Add an app"))
        }
    }

    /// Apps ouvertes, sauf le Finder et Ringlet : celles où l'on tape le plus souvent.
    private static var runningApps: [AppChoice] {
        let ids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap(\.bundleIdentifier)
            .filter { $0 != "com.apple.finder" && $0 != Bundle.main.bundleIdentifier }
        return Array(Set(ids)).map(AppChoice.init).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Liste des apps installées connues, plus « Autre… » pour en choisir une dans /Applications.
private struct AppPicker: View {
    let title: LocalizedStringKey
    @Binding var choice: AppChoice
    let candidates: [AppChoice]

    var body: some View {
        let options = candidates.filter(\.isInstalled) + (candidates.contains(choice) ? [] : [choice])
        Picker(title, selection: Binding(get: { choice.bundleID }, set: { id in
            if id == "autre" { choice = AppChoice.pick() ?? choice } else { choice = AppChoice(bundleID: id) }
        })) {
            ForEach(options) { Text($0.name).tag($0.bundleID) }
            Divider()
            Text("Other…").tag("autre")
        }
    }
}

private struct PermissionsTab: View {
    @State private var finder = Permissions.finder
    @State private var accessibility = Permissions.accessibility
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        Form {
            Section {
                row("Finder (Automation)", "Reads the selected files. Asked the first time you open the ring.",
                    state: finder, action: Permissions.openAutomationSettings)
                row("Accessibility", "Only to open the ring with the mouse (right-click hold, buttons).",
                    state: accessibility) {
                    Permissions.requestAccessibility()
                    Permissions.openAccessibilitySettings()
                }
            }
            Section {
                Text("Ringlet connects to nothing: everything happens on your Mac.").foregroundStyle(.secondary).font(.callout)
            }
        }
        .formStyle(.grouped)
        .onReceive(timer) { _ in
            finder = Permissions.finder
            accessibility = Permissions.accessibility
        }
    }

    private func row(_ title: LocalizedStringKey, _ detail: LocalizedStringKey, state: Permissions.State, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).foregroundStyle(.secondary).font(.callout)
            }
            Spacer()
            switch state {
            case .granted: Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .denied: Button("Denied — open System Settings", action: action)
            case .notAsked, .unknown: Button("Open System Settings", action: action)
            }
        }
    }
}
