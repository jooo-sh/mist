import Foundation

/// Per-conversation state that only lives on this device: drafts, pinned messages, and
/// messages deleted "for me". The gateway has no API for any of these.
@MainActor
@Observable
final class ChatLocalStore {
    static let shared = ChatLocalStore()

    struct Pin: Codable, Equatable, Identifiable {
        var partID: String
        var text: String
        var isUser: Bool
        var id: String { partID }
    }

    private struct Saved: Codable {
        var drafts: [String: String] = [:]
        var pins: [String: [Pin]] = [:]
        var deleted: [String: Set<String>] = [:]
    }

    private var saved: Saved
    private static let defaultsKey = "chatLocalStore"

    private init() {
        saved = UserDefaults.standard.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: Self.defaultsKey) }
    }

    // MARK: Drafts (keyed by `GatewayChat.draftKey`)

    func draft(_ key: String) -> String { saved.drafts[key] ?? "" }

    func setDraft(_ text: String, for key: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        guard saved.drafts[key] != t else { return }
        saved.drafts[key] = t
        persist()
    }

    // MARK: Pins and deletions (keyed by `GatewayChat.conversationKey`)

    func pins(_ key: String) -> [Pin] { saved.pins[key] ?? [] }

    func isPinned(_ partID: String, in key: String) -> Bool { pins(key).contains { $0.partID == partID } }

    func togglePin(_ pin: Pin, in key: String) {
        var list = pins(key)
        if let i = list.firstIndex(where: { $0.partID == pin.partID }) { list.remove(at: i) } else { list.append(pin) }
        saved.pins[key] = list.isEmpty ? nil : list
        persist()
    }

    func isDeleted(_ partID: String, in key: String) -> Bool { saved.deleted[key]?.contains(partID) ?? false }

    func delete(_ partIDs: Set<String>, in key: String) {
        saved.deleted[key, default: []].formUnion(partIDs)
        if var list = saved.pins[key] {
            list.removeAll { partIDs.contains($0.partID) }
            saved.pins[key] = list.isEmpty ? nil : list
        }
        persist()
    }

    /// Forgets pins and deletions after a conversation is cleared.
    func clear(_ key: String) {
        saved.pins[key] = nil
        saved.deleted[key] = nil
        persist()
    }
}
