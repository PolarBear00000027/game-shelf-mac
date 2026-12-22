import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var runner: Runner
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch library.access {
            case .checking:
                Notice(symbol: "folder", title: "Opening your games…",
                       text: "If macOS asks, allow Game Shelf to open your Documents folder. Your games are stored there.",
                       delay: 1)
            case .denied:
                Notice(symbol: "lock", title: "Game Shelf can’t open your games",
                       text: "They’re in your Documents folder, and macOS isn’t letting Game Shelf in. Turn on Documents Folder for Game Shelf in Privacy & Security, under Files & Folders.") {
                    Button("Open Privacy Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
                    }
                    Button("Try Again") { Task { await library.load() } }
                }
            case .missing:
                Notice(symbol: "questionmark.folder", title: "The games folder is missing",
                       text: "Keep Game Shelf in the folder that holds run-game.sh, or name that folder Game Shelf and put it in Documents.") {
                    Button("Try Again") { Task { await library.load() } }
                }
            case .ready:
                Shelf()
            }
        }
        .frame(minWidth: 820, minHeight: 640)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItemGroup(placement: .primaryAction) {
                if let name = runner.installer {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Running \(name)").lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                }
                Menu {
                    AddCommands()
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help("Add a game or run an installer")
                .disabled(library.access != .ready)
            }
        }
        .sheet(item: $library.draft) { AddGameSheet(draft: $0) }
        .alert(library.problem?.title ?? "", isPresented: isShowingProblem, presenting: library.problem) { problem in
            if let game = problem.game {
                if game.kind == .program, game.engine == .fast {
                    Button("Try Compatible") {
                        library.setEngine(.compatible, for: game)
                        if let updated = library.games.first(where: { $0.id == game.id }) { runner.play(updated) }
                    }
                }
                Button("Show Log") { NSWorkspace.shared.open(library.places.log(of: game)) }
            }
            Button("OK", role: .cancel) {}
        } message: { Text($0.message) }
        .alert("The installer has finished", isPresented: isShowingInstalled) {
            Button("Add the Game…") {
                let engine = runner.installed ?? .fast
                AddCommands.choose(library, in: library.places.prefix(engine).appending(path: "drive_c/Program Files (x86)"), engine: engine)
            }
            Button("Not Now", role: .cancel) {}
        } message: { Text("If it installed a game, choose the game’s .exe file to put it on your shelf.") }
        .task { await library.load() }
        .task { await runner.watch() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeOcclusionStateNotification)) { _ in
            if NSApp.occlusionState.contains(.visible) { Task { await runner.refresh() } }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await library.load() } }
        }
    }

    private var isShowingProblem: Binding<Bool> {
        Binding { library.problem != nil } set: { if !$0 { library.problem = nil } }
    }

    private var isShowingInstalled: Binding<Bool> {
        Binding { runner.installed != nil } set: { if !$0 { runner.installed = nil } }
    }
}

/// A centred message in place of the shelf.
struct Notice<Actions: View>: View {
    let symbol: String
    let title: String
    let text: String
    var delay = 0.0
    @ViewBuilder var actions: Actions
    @State private var visible = false

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40)).foregroundStyle(.secondary)
            Text(title).font(.title2.weight(.semibold))
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack { actions }.padding(.top, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
        .opacity(visible || delay == 0 ? 1 : 0)
        .task {
            try? await Task.sleep(for: .seconds(delay))
            visible = true
        }
    }
}

extension Notice where Actions == EmptyView {
    init(symbol: String, title: String, text: String, delay: Double = 0) {
        self.init(symbol: symbol, title: title, text: text, delay: delay) { EmptyView() }
    }
}

// MARK: The shelf

struct Shelf: View {
    @EnvironmentObject private var library: Library

    var body: some View {
        GeometryReader { window in
            VStack(spacing: 0) {
                if let game = library.selected {
                    Hero(game: game).frame(height: min(460, max(330, window.size.height * 0.55)))
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Tile.width, maximum: Tile.width), spacing: 22, alignment: .top)],
                              alignment: .leading, spacing: 24) {
                        ForEach(library.games) { Tile(game: $0) }
                        AddTile()
                    }
                    .padding(28)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
    }
}

/// The selected game: its picture, its state and the button that starts it.
struct Hero: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var runner: Runner
    let game: Game

    private struct Pictures { var id = ""; var wide: CGImage?; var logo: CGImage? }
    @State private var pictures = Pictures()
    @State private var confirmingQuit = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            backdrop
            LinearGradient(stops: [.init(color: .black.opacity(0.88), location: 0), .init(color: .black.opacity(0.45), location: 0.45), .init(color: .clear, location: 0.85)],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            VStack(alignment: .leading, spacing: 0) {
                heading
                HStack(spacing: 12) { buttons }.padding(.top, 20)
                Text(statusLine)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                    .padding(.top, 14)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 26)
        }
        .clipped()
        .environment(\.colorScheme, .dark)
        .task(id: game.id) {
            let game = game, places = library.places
            let found = await Task.detached(priority: .userInitiated) {
                Pictures(id: game.id, wide: Artwork.hero(for: game, places: places), logo: Artwork.logo(for: game, places: places))
            }.value
            pictures = found
        }
        .confirmationDialog("Force quit \(game.title)?", isPresented: $confirmingQuit) {
            Button("Force Quit", role: .destructive) { runner.forceQuit(game) }
        } message: { Text("You’ll lose anything since your last save. If the game still responds, quit from its own menu instead.") }
    }

    private var isLoaded: Bool { pictures.id == game.id }

    @ViewBuilder private var backdrop: some View {
        Color(white: 0.12)
        if isLoaded, let wide = pictures.wide {
            Picture(image: wide)
        } else if let cover = library.covers[game.id] {
            Picture(image: cover).blur(radius: 50, opaque: true).overlay(.black.opacity(0.25))
        }
    }

    @ViewBuilder private var heading: some View {
        if isLoaded, let logo = pictures.logo {
            Image(decorative: logo, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 300, maxHeight: 130, alignment: .bottomLeading)
                .shadow(color: .black.opacity(0.5), radius: 12, y: 4)
                .accessibilityLabel(game.title)
        } else {
            Text(game.title)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .opacity(isLoaded ? 1 : 0)
        }
        Text(game.subtitle).font(.title3.weight(.medium)).foregroundStyle(.white.opacity(0.9)).padding(.top, 8)
    }

    @ViewBuilder private var buttons: some View {
        switch runner.phase(game) {
        case .idle:
            Button { runner.play(game) } label: {
                Label(game.kind == .steam ? "Open Steam" : "Play", systemImage: game.kind == .steam ? "arrow.up.forward.app.fill" : "play.fill")
            }
            .buttonStyle(MainButton())
            .keyboardShortcut(.defaultAction)
        case .starting:
            Button {} label: {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).environment(\.colorScheme, .light)
                    Text("Starting…")
                }
            }
            .buttonStyle(MainButton())
            .disabled(true)
        case .running:
            Button { runner.show(game) } label: {
                Label(game.kind == .steam ? "Show Steam" : "Go to Game", systemImage: "macwindow")
            }
            .buttonStyle(MainButton())
            .keyboardShortcut(.defaultAction)
            if game.kind == .steam {
                Button("Quit Steam") { runner.quitSteam(game) }.buttonStyle(SideButton())
            } else {
                Button("Force Quit…") { confirmingQuit = true }.buttonStyle(SideButton())
            }
        case .closing:
            Button("Closing…") {}.buttonStyle(MainButton()).disabled(true)
        }
        Menu { GameMenu(game: game) } label: { Image(systemName: "ellipsis") }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(SideButton())
            .fixedSize()
            .accessibilityLabel("More")
            .help("Engine, cover, log and more")
    }

    private var statusLine: String {
        switch runner.phase(game) {
        case .starting: return game.loadNote ?? "The first start of a game can take a minute."
        case .running: return game.kind == .steam ? "Steam is open. Games you install in it show up here." : "Running"
        case .closing: return "Asking it to close…"
        case .idle: break
        }
        if game.kind == .steam { return "Buy, install and update Windows games. They show up here once installed." }
        var parts: [String] = []
        if let date = library.settings(game).lastPlayed {
            let day = Calendar.current.isDateInToday(date) ? "today" : Calendar.current.isDateInYesterday(date) ? "yesterday"
                : date.formatted(.dateTime.day().month(.wide))
            parts.append("Last played \(day)")
        }
        parts.append(game.kind == .steamGame ? "Starts through Steam" : "\(game.engine.label) engine")
        return parts.joined(separator: "  ·  ")
    }
}

/// Fills its space with a picture, cropping what does not fit.
struct Picture: View {
    let image: CGImage

    var body: some View {
        Color.clear.overlay {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
        }
        .clipped()
    }
}

struct MainButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.semibold))
            .foregroundStyle(.black)
            .padding(.horizontal, 26)
            .frame(minWidth: 130, minHeight: 44)
            .background(.white.opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.7), in: .capsule)
            .contentShape(.capsule)
    }
}

struct SideButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.title3.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .background(.white.opacity(configuration.isPressed ? 0.34 : 0.22), in: .capsule)
            .contentShape(.capsule)
    }
}

// MARK: Tiles

struct Tile: View {
    static let width = 140.0, height = 210.0

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var runner: Runner
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let game: Game
    @State private var isHovered = false

    private var isSelected: Bool { library.selected?.id == game.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { library.selection = game.id } label: { cover }
                .buttonStyle(.plain)
                .simultaneousGesture(TapGesture(count: 2).onEnded { start() })
                .accessibilityLabel("\(game.title), \(game.subtitle)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .overlay(alignment: .bottomTrailing) {
                    if isHovered, runner.phase(game) == .idle {
                        Button { library.selection = game.id; start() } label: {
                            Image(systemName: "play.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.black)
                                .frame(width: 40, height: 40)
                                .background(.white, in: .circle)
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                        }
                        .buttonStyle(.plain)
                        .padding(8)
                        .accessibilityLabel(game.kind == .steam ? "Open Steam" : "Play \(game.title)")
                    }
                }
                .onHover { isHovered = $0 }
            VStack(alignment: .leading, spacing: 2) {
                Text(game.title).font(.callout.weight(.medium)).lineLimit(2)
                caption
            }
        }
        .frame(width: Self.width, alignment: .leading)
        .contextMenu { GameMenu(game: game) }
    }

    private func start() {
        if runner.phase(game) == .running { runner.show(game) } else { runner.play(game) }
    }

    private var cover: some View {
        Group {
            if let image = library.covers[game.id] { Picture(image: image) } else { Color.secondary.opacity(0.2) }
        }
        .frame(width: Self.width, height: Self.height)
        .clipShape(.rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)) }
        .padding(4)
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 3).opacity(isSelected ? 1 : 0) }
        .padding(-4)
        .shadow(color: .black.opacity(isHovered ? 0.3 : 0.15), radius: isHovered ? 12 : 5, y: isHovered ? 6 : 2)
        .offset(y: isHovered && !reduceMotion ? -3 : 0)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .contentShape(.rect)
    }

    @ViewBuilder private var caption: some View {
        switch runner.phase(game) {
        case .running:
            Label("Running", systemImage: "circle.fill").labelStyle(StatusLabel()).font(.caption)
        case .starting: Text("Starting…").font(.caption).foregroundStyle(.secondary)
        case .closing: Text("Closing…").font(.caption).foregroundStyle(.secondary)
        case .idle: Text(game.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

private struct StatusLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.system(size: 7)).foregroundStyle(.green)
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

struct AddTile: View {
    @EnvironmentObject private var library: Library
    @State private var isHovered = false

    var body: some View {
        Button { AddCommands.choose(library) } label: {
            VStack(alignment: .leading, spacing: 8) {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.secondary.opacity(isHovered ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    .overlay { Image(systemName: "plus").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary) }
                    .frame(width: Tile.width, height: Tile.height)
                Text("Add a game").font(.callout.weight(.medium))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help("Choose a Windows game’s .exe file")
    }
}

/// The choices for one game, in the hero’s menu and on a right-click.
struct GameMenu: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var runner: Runner
    let game: Game

    var body: some View {
        if runner.phase(game) == .idle {
            Button(game.kind == .steam ? "Open Steam" : "Play") { runner.play(game) }
            Divider()
        }
        if game.kind == .program {
            Picker("Engine", selection: Binding { game.engine } set: { library.setEngine($0, for: game) }) {
                ForEach(Engine.allCases) { Text($0.label).tag($0) }
            }
            .disabled(runner.phase(game) != .idle)
        }
        Button("Change Cover…") {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.message = "Choose a picture for \(game.title). Upright pictures fit best."
            if panel.runModal() == .OK, let url = panel.url { library.setCover(url, for: game) }
        }
        Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([library.places.program(of: game)])
        }
        Button("Show Log") { NSWorkspace.shared.open(library.places.log(of: game)) }
            .disabled(!FileManager.default.fileExists(atPath: library.places.log(of: game).path))
        if game.isCustom {
            Divider()
            Button("Remove from Shelf") { library.remove(game) }.disabled(runner.phase(game) != .idle)
        }
    }
}

// MARK: Adding

struct AddCommands: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var runner: Runner

    var body: some View {
        Button("Add a Game…") { Self.choose(library) }.keyboardShortcut("n")
        Button("Run an Installer…") { install() }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(runner.installer != nil)
    }

    static func choose(_ library: Library, in folder: URL? = nil, engine: Engine = .fast) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "exe") ?? .data]
        panel.message = "Choose the Windows game’s .exe file."
        panel.prompt = "Choose"
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var draft = Draft(program: url)
        draft.engine = engine
        library.draft = draft
    }

    private func install() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["exe", "msi"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a Windows installer. Only run installers you trust: Windows programs can open the files in your home folder."
        panel.prompt = "Run"
        if panel.runModal() == .OK, let url = panel.url { runner.install(url, engine: .fast) }
    }
}

struct AddGameSheet: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State var draft: Draft

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Add a Game").font(.title2.weight(.semibold))
            Form {
                TextField("Name:", text: $draft.title)
                LabeledContent("File:") {
                    Text(draft.program.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Picker("Engine:", selection: $draft.engine) {
                    ForEach(Engine.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(draft.engine.explanation).font(.callout).foregroundStyle(.secondary)
                TextField("Options:", text: $draft.options, prompt: Text("Leave empty unless the game needs them"))
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add to Shelf") {
                    library.add(draft)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
