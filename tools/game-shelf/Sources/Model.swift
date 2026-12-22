import Foundation

/// The two Wine engines in the folder. `run-game.sh` takes the raw value.
enum Engine: String, Codable, CaseIterable, Identifiable {
    case fast, compatible

    var id: String { rawValue }
    var label: String { self == .fast ? "Fast" : "Compatible" }
    var explanation: String {
        self == .fast
            ? "Built for Apple chips. Try this one first."
            : "Runs through Rosetta. Use it if a game won’t start with Fast."
    }
}

enum Kind: String, Codable { case program, steam, steamGame }

struct Game: Identifiable, Codable, Equatable {
    var id: String
    var title: String
    var subtitle = ""
    var kind = Kind.program
    /// Path of the .exe. A relative path starts at the base folder.
    var program = ""
    var arguments: [String] = []
    var engine = Engine.fast
    /// Steam's number for the game, also used to find its artwork.
    var steamID: String?
    /// The folder name in steamapps/common, for games Steam installed.
    var steamFolder: String?
    /// Shown while the game loads.
    var loadNote: String?
    var isCustom = false

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    /// Reads what is there and keeps defaults for the rest, so a library file from an older
    /// version still opens.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .program
        program = try c.decodeIfPresent(String.self, forKey: .program) ?? ""
        arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        engine = try c.decodeIfPresent(Engine.self, forKey: .engine) ?? .fast
        steamID = try c.decodeIfPresent(String.self, forKey: .steamID)
        steamFolder = try c.decodeIfPresent(String.self, forKey: .steamFolder)
        loadNote = try c.decodeIfPresent(String.self, forKey: .loadNote)
        isCustom = try c.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }
}

struct GameSettings: Codable, Equatable {
    var engine: Engine?
    var lastPlayed: Date?
    var cover: String?
}

/// What `library.json` holds: the games added by hand, and the choices made for any game.
struct SavedLibrary: Codable, Equatable {
    var custom: [Game] = []
    var settings: [String: GameSettings] = [:]
}

/// Splits a line of launch options the way a shell would: spaces separate, quotes group.
func splitArguments(_ line: String) -> [String] {
    var result: [String] = [], current = "", quoted = false, started = false
    for ch in line {
        if ch == "\"" { quoted.toggle(); started = true }
        else if ch == " " && !quoted {
            if started { result.append(current) }
            current = ""; started = false
        } else { current.append(ch); started = true }
    }
    if started { result.append(current) }
    return result
}
