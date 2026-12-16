import SwiftUI
import UIKit

/// A contact you chat with: a persona on top of a gateway (and optionally a specific OpenClaw agent).
struct Character: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var gatewayID: UUID?
    /// OpenClaw agent id (`agents.list`). nil uses the gateway's default agent.
    var agentId: String?
    var colorHex: UInt32 = Character.palette[0]
    var about: String = ""
    var hasPhoto = false

    var color: Color { Color(hex: colorHex) }
    var displayName: String {
        let n = name.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Untitled" : n
    }

    static let palette: [UInt32] = [0x4FD8FF, 0xB69CFF, 0xFF8AD8, 0xFF9E7A, 0xFFD166, 0x6EE7B7, 0xB8F06A, 0x8AB4FF]
}

@MainActor
@Observable
final class CharacterStore {
    private(set) var characters: [Character] = []
    private(set) var photos: [UUID: UIImage] = [:]
    /// Characters kept out of the app until unhidden with Face ID or the passcode.
    private(set) var hiddenIDs: Set<UUID> = []
    var activeID: UUID? {
        didSet { UserDefaults.standard.set(activeID?.uuidString, forKey: "activeCharacter") }
    }

    init(gateways: GatewayStore) {
        if let data = UserDefaults.standard.data(forKey: "characters"),
           let list = try? JSONDecoder().decode([Character].self, from: data) {
            characters = list
        }
        for c in characters where c.hasPhoto {
            if let img = UIImage(contentsOfFile: Self.photoURL(c.id).path) { photos[c.id] = img }
        }
        hiddenIDs = Set((UserDefaults.standard.stringArray(forKey: "hiddenCharacters") ?? []).compactMap(UUID.init))
        if let gateway = gateways.active ?? gateways.profiles.first { applySeed(gatewayID: gateway.id) }
        activeID = UserDefaults.standard.string(forKey: "activeCharacter").flatMap(UUID.init) ?? visible.first?.id
        if let id = activeID, !visible.contains(where: { $0.id == id }) { activeID = visible.first?.id }
    }

    /// Never a hidden character.
    var active: Character? { visible.first { $0.id == activeID } }

    /// Everyone but hidden characters. Anything the user can see should list these.
    var visible: [Character] { hiddenIDs.isEmpty ? characters : characters.filter { !hiddenIDs.contains($0.id) } }
    var hidden: [Character] { characters.filter { hiddenIDs.contains($0.id) } }

    func isHidden(_ id: UUID) -> Bool { hiddenIDs.contains(id) }

    func setHidden(_ hide: Bool, for id: UUID) {
        if hide { hiddenIDs.insert(id) } else { hiddenIDs.remove(id) }
        UserDefaults.standard.set(hiddenIDs.map(\.uuidString), forKey: "hiddenCharacters")
        if hide, activeID == id { activeID = visible.first?.id }
    }

    /// Applies the bundled seed (see `Personal.example/`), if there is one. Without a seed,
    /// characters come from agent setup after a gateway is added.
    func applySeed(gatewayID: UUID) {
        if let seed = CharacterSeed.load() { apply(seed, gatewayID: gatewayID) }
    }

    /// Each seed entry is applied once, matched to an existing character by agent id: it fills
    /// in a missing photo or bio, or adds the character. Deleted seed characters stay deleted.
    private func apply(_ seed: CharacterSeed, gatewayID: UUID) {
        var applied = Set(UserDefaults.standard.stringArray(forKey: "seed.applied") ?? [])
        for entry in seed.characters where !applied.contains(entry.key) {
            applied.insert(entry.key)
            if let i = characters.firstIndex(where: { CharacterSeed.key(for: $0.agentId) == entry.key }) {
                if !characters[i].hasPhoto, let img = entry.image {
                    setPhoto(img, for: characters[i].id)
                    characters[i].hasPhoto = true
                }
                if characters[i].about.isEmpty, let about = entry.about { characters[i].about = about }
            } else {
                var c = Character(name: entry.name, gatewayID: gatewayID, agentId: entry.agentId,
                                  colorHex: entry.colorHex ?? Character.palette[characters.count % Character.palette.count],
                                  about: entry.about ?? "")
                if let img = entry.image {
                    setPhoto(img, for: c.id)
                    c.hasPhoto = true
                }
                characters.append(c)
            }
        }
        UserDefaults.standard.set(Array(applied), forKey: "seed.applied")
        if activeID == nil { activeID = visible.first?.id }
        save()
    }

    func character(_ id: UUID) -> Character? { characters.first { $0.id == id } }

    func upsert(_ character: Character) {
        if let i = characters.firstIndex(where: { $0.id == character.id }) { characters[i] = character }
        else { characters.append(character) }
        if activeID == nil { activeID = character.id }
        save()
    }

    func remove(_ character: Character) {
        setPhoto(nil, for: character.id)
        characters.removeAll { $0.id == character.id }
        if hiddenIDs.contains(character.id) { setHidden(false, for: character.id) }
        if activeID == character.id { activeID = visible.first?.id }
        save()
    }

    /// Stores a square-ish, downscaled JPEG so avatars stay small on disk.
    func setPhoto(_ image: UIImage?, for id: UUID) {
        let url = Self.photoURL(id)
        guard let image else {
            try? FileManager.default.removeItem(at: url)
            photos[id] = nil
            return
        }
        let side: CGFloat = 512
        let scale = side / min(image.size.width, image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let resized = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
            image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? resized.jpegData(compressionQuality: 0.85)?.write(to: url)
        photos[id] = resized
    }

    private func save() {
        if let data = try? JSONEncoder().encode(characters) { UserDefaults.standard.set(data, forKey: "characters") }
    }

    private static func photoURL(_ id: UUID) -> URL {
        URL.applicationSupportDirectory.appending(path: "avatars/\(id.uuidString).jpg")
    }
}

/// Tapback-style reactions. The gateway has no reaction API, so these stay on this device.
@MainActor
@Observable
final class ReactionStore {
    private(set) var values: [String: String] = [:]

    init() {
        values = UserDefaults.standard.dictionary(forKey: "reactions") as? [String: String] ?? [:]
    }

    func value(for key: String) -> String? { values[key] }

    func set(_ emoji: String?, for key: String) {
        values[key] = emoji
        UserDefaults.standard.set(values, forKey: "reactions")
    }

    var count: Int { values.count }

    func removeAll() {
        values = [:]
        UserDefaults.standard.removeObject(forKey: "reactions")
    }

    static let choices = ["❤️", "👍", "👎", "😂", "‼️", "❓"]
}

/// Optional starting characters, read from `seed-characters.json` in the app bundle.
/// Put yours (and their photos) in `Personal/`, which is gitignored; see `Personal.example/`.
struct CharacterSeed: Decodable {
    struct Entry: Decodable {
        var name: String
        /// OpenClaw agent id; omit for the gateway's default agent.
        var agentId: String?
        /// `#RRGGBB`
        var color: String?
        var about: String?
        /// Image file name in the bundle, e.g. `mist.png`.
        var photo: String?

        var key: String { CharacterSeed.key(for: agentId) }
        var colorHex: UInt32? { color.flatMap { UInt32($0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")), radix: 16) } }
        var image: UIImage? {
            guard let photo else { return nil }
            let url = Bundle.main.url(forResource: (photo as NSString).deletingPathExtension,
                                      withExtension: (photo as NSString).pathExtension)
            return url.flatMap { UIImage(contentsOfFile: $0.path) }
        }
    }

    var characters: [Entry]

    static func key(for agentId: String?) -> String { agentId ?? "default" }

    static func load() -> CharacterSeed? {
        guard let url = Bundle.main.url(forResource: "seed-characters", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CharacterSeed.self, from: data)
    }
}
