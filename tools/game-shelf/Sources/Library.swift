import AppKit
import Foundation

/// Where everything lives. All paths hang off one base folder, the one that holds run-game.sh.
struct Places: Equatable {
    var base: URL

    var runner: URL { base.appending(path: "run-game.sh") }
    var steamScript: URL { base.appending(path: "launch-steam.sh") }
    var libraryFile: URL { base.appending(path: "library.json") }
    var logs: URL { base.appending(path: "logs") }
    var victoria: URL { base.appending(path: "game/Victoria 2") }
    var steamRoot: URL { prefix(.compatible).appending(path: "drive_c/Program Files (x86)/Steam") }
    var steamApps: URL { steamRoot.appending(path: "steamapps") }

    func engine(_ engine: Engine) -> URL {
        base.appending(path: engine == .fast ? "wine-mach9-0.8.1" : "wine-cx26.3")
    }

    func prefix(_ engine: Engine) -> URL {
        base.appending(path: engine == .fast ? "prefix-mach9" : "prefix-cx")
    }

    func program(of game: Game) -> URL {
        switch game.kind {
        case .steam: steamRoot.appending(path: "steam.exe")
        case .steamGame: steamApps.appending(path: "common/\(game.steamFolder ?? "")")
        case .program:
            game.program.hasPrefix("/") ? URL(fileURLWithPath: game.program) : base.appending(path: game.program)
        }
    }

    func log(of game: Game) -> URL {
        game.kind == .program ? logs.appending(path: "\(game.id).log") : logs.appending(path: "steam-last-run.log")
    }

    /// The folder next to the app if it is the right one, or else the usual place.
    static func find() -> Places {
        let beside = Bundle.main.bundleURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: beside.appending(path: "run-game.sh").path) {
            return Places(base: beside)
        }
        return Places(base: URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Documents/Game Shelf"))
    }
}

@MainActor
final class Library: ObservableObject {
    enum Access: Equatable { case checking, ready, denied, missing }

    @Published private(set) var access = Access.checking
    @Published private(set) var games: [Game] = []
    @Published private(set) var covers: [String: CGImage] = [:]
    @Published private(set) var saved = SavedLibrary()
    @Published var selection: String?
    @Published var draft: Draft?
    @Published var problem: Problem?

    private(set) var places = Places(base: URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Documents/Game Shelf"))
    private var loading = false
    private var steamFiles: [String: Date] = [:]

    struct Problem: Identifiable {
        let id = UUID()
        var title: String
        var message: String
        var game: Game?
    }

    var selected: Game? { games.first { $0.id == selection } ?? games.first }
    func settings(_ game: Game) -> GameSettings { saved.settings[game.id] ?? GameSettings() }

    // MARK: Loading

    private struct Scan {
        var access: Access
        var places: Places
        var saved: SavedLibrary?
        var games: [Game]
        var covers: [String: CGImage]
        var steamFiles: [String: Date] = [:]
    }

    /// Reloads if Steam has installed, updated or removed a game.
    func checkSteam() async {
        guard access == .ready else { return }
        let places = places
        let files = await Task.detached(priority: .utility) { SteamLibrary.manifests(places) }.value
        if files != steamFiles { await load() }
    }

    /// Reads the folder off the main thread. The first time, macOS may hold that read until the
    /// person has answered its question about the Documents folder.
    func load() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let known = covers
        let scan = await Task.detached(priority: .userInitiated) { Self.scan(known: known) }.value
        // Publishing redraws the window, so only publish what is different.
        places = scan.places
        if access != scan.access { access = scan.access }
        guard scan.access == .ready else { return }
        steamFiles = scan.steamFiles
        if let file = scan.saved, file != saved { saved = file }
        if games != scan.games { games = scan.games }
        if covers.keys != scan.covers.keys { covers = scan.covers }
        if selection == nil || !games.contains(where: { $0.id == selection }) {
            selection = games
                .compactMap { g in saved.settings[g.id]?.lastPlayed.map { (g.id, $0) } }
                .max { $0.1 < $1.1 }?.0 ?? games.first?.id
        }
    }

    nonisolated private static func scan(known: [String: CGImage]) -> Scan {
        let places = Places.find()
        var scan = Scan(access: .ready, places: places, saved: nil, games: [], covers: known)
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: places.base.path)
        } catch let error as NSError {
            let posix = (error.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
            scan.access = error.code == NSFileReadNoPermissionError || posix == Int(EPERM) || posix == Int(EACCES)
                ? .denied : .missing
            return scan
        }
        guard FileManager.default.fileExists(atPath: places.runner.path) else {
            scan.access = .missing
            return scan
        }

        var saved = SavedLibrary()
        if let data = try? Data(contentsOf: places.libraryFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let file = try? decoder.decode(SavedLibrary.self, from: data) {
                saved = file
            } else {
                // Keep a file we cannot read instead of writing over it.
                try? data.write(to: places.base.appending(path: "library-unreadable.json"))
            }
        }
        scan.saved = saved

        scan.steamFiles = SteamLibrary.manifests(places)
        var games = builtIn(places) + SteamLibrary.installed(places) + saved.custom
        for i in games.indices {
            if let engine = saved.settings[games[i].id]?.engine { games[i].engine = engine }
        }
        scan.games = games
        for game in games where scan.covers[game.id] == nil {
            scan.covers[game.id] = Artwork.cover(for: game, custom: saved.settings[game.id]?.cover, places: places)
        }
        return scan
    }

    nonisolated private static func builtIn(_ places: Places) -> [Game] {
        var result: [Game] = []
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        if exists(places.victoria.appending(path: "v2game.exe")) {
            var base = Game(id: "victoria2", title: "Victoria II")
            base.subtitle = "Without mods"
            base.program = "game/Victoria 2/v2game.exe"
            base.steamID = "42960"
            base.loadNote = "Victoria II takes about 20 seconds to load."
            if exists(places.victoria.appending(path: "mod/GFM.mod")) {
                var mod = base
                mod.id = "victoria2-gfm"
                mod.subtitle = "Greater Flavor Mod"
                mod.arguments = ["-mod=mod/GFM.mod"]
                result.append(mod)
            }
            result.append(base)
        }
        if exists(places.steamRoot.appending(path: "steam.exe")) {
            var steam = Game(id: "steam", title: "Steam")
            steam.subtitle = "Store and downloads"
            steam.kind = .steam
            steam.engine = .compatible
            result.append(steam)
        }
        return result
    }

    // MARK: Changes

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(saved).write(to: places.libraryFile, options: .atomic)
        } catch {
            problem = Problem(title: "Your library couldn’t be saved", message: error.localizedDescription)
        }
    }

    private func change(_ game: Game, _ edit: (inout GameSettings) -> Void) {
        var s = settings(game)
        edit(&s)
        saved.settings[game.id] = s
        save()
    }

    func setEngine(_ engine: Engine, for game: Game) {
        change(game) { $0.engine = engine }
        if let i = games.firstIndex(where: { $0.id == game.id }) { games[i].engine = engine }
    }

    func markPlayed(_ game: Game) { change(game) { $0.lastPlayed = Date() } }

    func setCover(_ url: URL, for game: Game) {
        guard let image = Artwork.load(url, maxPixels: 900) else {
            problem = Problem(title: "That picture couldn’t be opened", message: "Choose a JPEG or PNG file.")
            return
        }
        change(game) { $0.cover = url.path }
        covers[game.id] = image
    }

    func add(_ draft: Draft) {
        var game = Game(id: "custom-" + UUID().uuidString.prefix(8).lowercased(), title: draft.title)
        game.program = draft.program.path
        game.arguments = splitArguments(draft.options)
        game.engine = draft.engine
        game.isCustom = true
        saved.custom.append(game)
        save()
        games.append(game)
        covers[game.id] = Artwork.cover(for: game, custom: nil, places: places)
        selection = game.id
    }

    func remove(_ game: Game) {
        saved.custom.removeAll { $0.id == game.id }
        saved.settings[game.id] = nil
        save()
        games.removeAll { $0.id == game.id }
        covers[game.id] = nil
        if selection == game.id { selection = games.first?.id }
    }
}

/// A game being added, before it is in the library.
struct Draft: Identifiable {
    let id = UUID()
    var program: URL
    var title: String
    var engine = Engine.fast
    var options = ""

    init(program: URL) {
        self.program = program
        // "WarInTheEast2.exe" reads better as "War In The East 2"
        let name = program.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "([a-z])([A-Z0-9])", with: "$1 $2", options: .regularExpression)
        title = name.prefix(1).uppercased() + name.dropFirst()
    }
}

/// Games Steam has installed in the free setup, read from its own manifests.
enum SteamLibrary {
    static func installed(_ places: Places) -> [Game] {
        files(places).compactMap(game)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// The manifests and when each last changed.
    static func manifests(_ places: Places) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: files(places).map { file in
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return (file.lastPathComponent, changed ?? .distantPast)
        })
    }

    private static func files(_ places: Places) -> [URL] {
        let all = try? FileManager.default.contentsOfDirectory(at: places.steamApps, includingPropertiesForKeys: [.contentModificationDateKey])
        return (all ?? []).filter { $0.lastPathComponent.hasPrefix("appmanifest_") && $0.pathExtension == "acf" }
    }

    private static func game(from manifest: URL) -> Game? {
        guard let text = try? String(contentsOf: manifest, encoding: .utf8),
              let id = value("appid", in: text), let name = value("name", in: text),
              let folder = value("installdir", in: text),
              let flags = Int(value("StateFlags", in: text) ?? ""), flags & 4 != 0,  // fully installed
              id != "228980"  // Steam's shared components, not a game
        else { return nil }
        var game = Game(id: "steam-\(id)", title: name)
        game.kind = .steamGame
        game.engine = .compatible
        game.steamID = id
        game.steamFolder = folder
        game.subtitle = "Installed with Steam"
        game.loadNote = "Steam opens first and then starts the game."
        return game
    }

    /// The first `"key" "value"` pair in a manifest.
    static func value(_ key: String, in text: String) -> String? {
        let pattern = "\"\(key)\"\\s+\"((?:\\\\.|[^\"\\\\])*)\""
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return text[range].replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}
