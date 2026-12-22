import AppKit
import Darwin

/// A Windows program that is running, and where its file is on the Mac.
struct WindowsProgram: Sendable {
    let pid: pid_t
    let path: String
    let arguments: [String]
}

enum ProcessList {
    /// The Windows programs the two engines are running. This runs every few seconds, so it asks
    /// the kernel directly and only looks closely at processes that belong to an engine.
    static func windowsPrograms(_ places: Places) -> [WindowsProgram] {
        let engines = Engine.allCases.map { (folder: places.engine($0).path + "/", prefix: places.prefix($0).path) }
        var pids = [pid_t](repeating: 0, count: 8192)
        let size = proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        var file = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return pids.prefix(max(0, Int(size)) / MemoryLayout<pid_t>.stride).compactMap { pid in
            guard pid > 0, proc_pidpath(pid, &file, UInt32(file.count)) > 0 else { return nil }
            let executable = String(cString: file)
            guard let engine = engines.first(where: { executable.hasPrefix($0.folder) }) else { return nil }
            // Wine shows a program under its Windows path, such as `Z:\Users\…\game.exe`.
            let command = arguments(of: pid)
            guard let program = command.first, program.lowercased().hasSuffix(".exe"),
                  let path = macPath(program, prefix: engine.prefix, pid: pid) else { return nil }
            return WindowsProgram(pid: pid, path: path, arguments: Array(command.dropFirst()))
        }
    }

    private static func macPath(_ program: String, prefix: String, pid: pid_t) -> String? {
        let slashed = program.replacingOccurrences(of: "\\", with: "/")
        guard slashed.dropFirst().first == ":" else {
            return slashed.hasPrefix("/") ? slashed : workingFolder(pid).map { "\($0)/\(slashed)" }
        }
        switch slashed.first {
        case "Z", "z": return String(slashed.dropFirst(2))
        case "C", "c": return prefix + "/drive_c" + slashed.dropFirst(2)
        default: return nil
        }
    }

    private static func arguments(of pid: pid_t) -> [String] {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return [] }
        // The count, then the executable's path, padding, and the arguments, each ending in a zero.
        let count = Int(bytes.withUnsafeBytes { $0.load(as: Int32.self) })
        var at = 4
        while at < size, bytes[at] != 0 { at += 1 }
        while at < size, bytes[at] == 0 { at += 1 }
        var result: [String] = []
        while result.count < count, at < size {
            let end = bytes[at ..< size].firstIndex(of: 0) ?? size
            result.append(String(decoding: bytes[at ..< end], as: UTF8.self))
            at = end + 1
        }
        return result
    }

    private static func workingFolder(_ pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// The processes that have a window of some size on screen.
    static func pidsWithWindows() -> Set<pid_t> {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { window in
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let box = window[kCGWindowBounds as String] as? [String: CGFloat],
                  box["Width"] ?? 0 >= 320, box["Height"] ?? 0 >= 200 else { return nil }
            return pid
        })
    }
}

@MainActor
final class Runner: ObservableObject {
    enum Phase { case idle, starting, running, closing }

    struct State: Equatable {
        var phase = Phase.idle
        var pids: [pid_t] = []
        var since = Date.distantPast
    }

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var installer: String?
    @Published var installed: Engine?

    private var scripts: [String: Process] = [:]
    private let library: Library

    init(library: Library) { self.library = library }

    func phase(_ game: Game) -> Phase { states[game.id]?.phase ?? .idle }

    // MARK: Starting

    func play(_ game: Game) {
        guard phase(game) == .idle, library.access == .ready else { return }
        let places = library.places
        var arguments: [String]
        switch game.kind {
        case .program:
            let program = places.program(of: game)
            guard FileManager.default.fileExists(atPath: program.path) else {
                library.problem = .init(title: "\(game.title) can’t be found", message: "Its file has moved or been deleted:\n\(program.path)")
                return
            }
            arguments = [places.runner.path, game.engine.rawValue, places.log(of: game).path, program.path] + game.arguments
        case .steam: arguments = [places.steamScript.path]
        case .steamGame: arguments = [places.steamScript.path, "-applaunch", game.steamID ?? ""]
        }
        states[game.id] = State(phase: .starting, since: Date())
        if game.kind != .steam { library.markPlayed(game) }
        run(arguments, id: game.id) { [weak self] status in self?.scriptEnded(game, status) }
    }

    private func run(_ arguments: [String], id: String, ended: @escaping @MainActor (Int32) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { finished in
            let status = finished.terminationStatus
            Task { @MainActor in ended(status) }
        }
        do {
            try process.run()
            scripts[id] = process
        } catch {
            states[id] = nil
            library.problem = .init(title: "The launch script couldn’t run", message: error.localizedDescription)
        }
    }

    /// The script of a normal program ends when the program does. If that happens before a window
    /// showed up, the program did not really start.
    private func scriptEnded(_ game: Game, _ status: Int32) {
        scripts[game.id] = nil
        guard game.kind == .program else { return }
        Task {
            try? await Task.sleep(for: .seconds(3))  // a launcher may just have handed over to the game
            await refresh()
            guard phase(game) == .starting, states[game.id]?.pids.isEmpty == true else { return }
            states[game.id] = nil
            library.problem = .init(
                title: "\(game.title) didn’t start",
                message: game.engine == .fast
                    ? "It closed before showing a window (code \(status)). Some games only run with the Compatible engine."
                    : "It closed before showing a window (code \(status)). The log may say why.",
                game: game)
        }
    }

    // MARK: Watching

    /// Keeps the shelf up to date: every second while a game starts or closes, every few seconds
    /// while the shelf can be seen, and not at all while it is covered, such as during a game.
    func watch() async {
        while !Task.isCancelled {
            let isBusy = states.values.contains { $0.phase == .starting || $0.phase == .closing }
            let isVisible = NSApp.occlusionState.contains(.visible)
            if isBusy || isVisible { await refresh() }
            if isVisible { await library.checkSteam() }
            try? await Task.sleep(for: .seconds(isBusy ? 1 : isVisible ? 3 : 15), tolerance: .seconds(isBusy ? 0.1 : 1))
        }
    }

    func refresh() async {
        guard library.access == .ready else { return }
        let games = library.games, places = library.places
        let isStarting = states.values.contains { $0.phase == .starting }
        let (owners, windows) = await Task.detached(priority: .utility) {
            (Self.match(ProcessList.windowsPrograms(places), to: games, places), isStarting ? ProcessList.pidsWithWindows() : [])
        }.value
        for game in games {
            var state = states[game.id] ?? State()
            let age = Date().timeIntervalSince(state.since)
            state.pids = owners[game.id] ?? []
            let gone = state.pids.isEmpty
            switch state.phase {
            case .idle: if !gone { state.phase = .running }
            case .starting:
                if !gone, age > 45 || !windows.isDisjoint(with: state.pids) {
                    state.phase = .running
                    states[game.id] = state
                    if NSApp.isActive { bringForward(game) }
                } else if gone, game.kind != .program, age > 150 {
                    // Steam may be updating, or asking something in its own window.
                    state.phase = .idle
                }
            case .running: if gone { state.phase = .idle }
            case .closing:
                // If it will not close, such as Steam with a game still open, say so by going back.
                if gone { state.phase = .idle } else if age > 45 { state.phase = .running }
            }
            if state != states[game.id] ?? State() { states[game.id] = state }
        }
    }

    nonisolated static func match(_ programs: [WindowsProgram], to games: [Game], _ places: Places) -> [String: [pid_t]] {
        var owners: [String: [pid_t]] = [:]
        let steamRoot = places.steamRoot.path.lowercased() + "/"
        let steamGames = places.steamApps.appending(path: "common").path.lowercased() + "/"
        for program in programs {
            let path = program.path.lowercased()
            var owner: Game?
            if path.hasPrefix(steamGames) {
                owner = games.first { $0.kind == .steamGame && path.hasPrefix(steamGames + ($0.steamFolder ?? "").lowercased() + "/") }
            } else if path.hasPrefix(steamRoot) {
                owner = games.first { $0.kind == .steam }
            }
            if owner == nil {
                let own = games.filter { $0.kind == .program }
                // Two tiles can share a program, like Victoria II with and without the mod. The one
                // whose options all appear, and that has the most of them, is the one running.
                owner = own
                    .filter { g in places.program(of: g).path.lowercased() == path && g.arguments.allSatisfy(program.arguments.contains) }
                    .max { $0.arguments.count < $1.arguments.count }
                // Or a launcher started the real game from the same folder.
                ?? own.first { g in
                    g.isCustom && path.hasPrefix(places.program(of: g).deletingLastPathComponent().path.lowercased() + "/")
                }
            }
            if let owner { owners[owner.id, default: []].append(program.pid) }
        }
        return owners
    }

    // MARK: Running games

    func show(_ game: Game) {
        if bringForward(game) { return }
        guard game.kind == .steam else { return }
        // Steam runs without a window once its window was closed. Ask for a new one.
        run([library.places.steamScript.path, "steam://open/main"], id: "steam-show") { _ in }
        Task {
            for _ in 0 ..< 20 {
                try? await Task.sleep(for: .milliseconds(500))
                if bringForward(game) { return }
            }
        }
    }

    /// Puts the game's window in front. False if it has none on screen.
    @discardableResult
    private func bringForward(_ game: Game) -> Bool {
        let windows = ProcessList.pidsWithWindows()
        guard let pid = states[game.id]?.pids.first(where: windows.contains),
              let app = NSRunningApplication(processIdentifier: pid) else { return false }
        // macOS lets an app in front hand that place to another one.
        NSApp.yieldActivation(to: app)
        app.activate(from: .current, options: [])
        return true
    }

    func quitSteam(_ game: Game) {
        states[game.id]?.phase = .closing
        states[game.id]?.since = Date()
        run([library.places.steamScript.path, "-shutdown"], id: "steam-quit") { _ in }
    }

    func forceQuit(_ game: Game) {
        let pids = Set(states[game.id]?.pids ?? [])
        states[game.id]?.phase = .closing
        states[game.id]?.since = Date()
        for pid in pids { kill(pid, SIGTERM) }
        Task {
            try? await Task.sleep(for: .seconds(4))
            await refresh()
            for pid in states[game.id]?.pids ?? [] where pids.contains(pid) { kill(pid, SIGKILL) }
            try? await Task.sleep(for: .seconds(1))
            await refresh()
        }
    }

    // MARK: Installers

    func install(_ file: URL, engine: Engine) {
        guard installer == nil else { return }
        installer = file.lastPathComponent
        let log = library.places.logs.appending(path: "installer.log")
        run([library.places.runner.path, engine.rawValue, log.path, file.path], id: "installer") { [weak self] _ in
            self?.installer = nil
            self?.installed = engine
        }
    }
}
