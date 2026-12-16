import Foundation
import Intents
import SwiftUI
import UIKit
import UserNotifications

/// Manages reply alerts: Mist's own in-app banner while the app is open, native iOS
/// Communication Notifications (with sender profile pictures) while it's in the background,
/// inline replies, notification taps, per-character mute state, and the background keep-alive
/// that holds the gateway connection open so alerts arrive instantly.
@MainActor
@Observable
final class NotificationManager {
    static let messageCategoryID = "MIST_MESSAGE"
    static let replyActionID = "MIST_REPLY"

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Keys.enabled)
            Task { await bark.sync() }
        }
    }

    /// How replies reach you while Mist is closed: one or the other, never both.
    enum BackgroundDelivery: String, CaseIterable {
        case stayConnected, bark
        var title: String { self == .bark ? "Bark" : "Stay connected" }
    }

    var backgroundDelivery: BackgroundDelivery {
        get { bark.enabled ? .bark : .stayConnected }
        set {
            stayConnected = newValue == .stayConnected
            bark.enabled = newValue == .bark
        }
    }
    /// Keep the gateway connection open in the background so replies notify instantly.
    var stayConnected: Bool {
        didSet {
            UserDefaults.standard.set(stayConnected, forKey: Keys.stayConnected)
            if !stayConnected { keepAlive.stop() }
        }
    }
    private(set) var mutedCharacterIDs: Set<UUID> = []
    /// The in-app banner currently on screen.
    private(set) var banner: InAppBanner?

    private weak var model: AppModel?
    private let center = UNUserNotificationCenter.current()
    private var delegateProxy: DelegateProxy?
    private var isAppActive = true
    private var unreadCount = 0
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private let keepAlive = BackgroundKeepAlive.shared
    /// Optional Bark pushes from the gateway, for when Mist isn't running at all.
    let bark = BarkPush()

    private enum Keys {
        static let enabled = "notifications.enabled"
        static let muted = "notifications.mutedCharacters"
        static let stayConnected = "notifications.stayConnected"
    }

    init() {
        if UserDefaults.standard.object(forKey: Keys.enabled) == nil {
            isEnabled = true
        } else {
            isEnabled = UserDefaults.standard.bool(forKey: Keys.enabled)
        }
        stayConnected = UserDefaults.standard.object(forKey: Keys.stayConnected) as? Bool ?? true
        // Older builds let both be on at once; Bark wins.
        if bark.enabled && stayConnected {
            stayConnected = false
            UserDefaults.standard.set(false, forKey: Keys.stayConnected)
        }
        let rawMuted = UserDefaults.standard.stringArray(forKey: Keys.muted) ?? []
        mutedCharacterIDs = Set(rawMuted.compactMap(UUID.init(uuidString:)))

        let proxy = DelegateProxy(manager: self)
        delegateProxy = proxy
        center.delegate = proxy
        registerCategories()
        Task { await refreshAuthorizationStatus() }
    }

    func bind(to model: AppModel) {
        self.model = model
        bark.bind(to: model)
    }

    // MARK: - Authorization & Settings

    func refreshAuthorizationStatus() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            return granted
        } catch {
            await refreshAuthorizationStatus()
            return false
        }
    }

    func requestAuthorizationIfNeeded() {
        guard isEnabled, authorizationStatus == .notDetermined else { return }
        Task { await requestAuthorization() }
    }

    var isAuthorized: Bool {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: true
        default: false
        }
    }

    func isMuted(_ characterID: UUID) -> Bool {
        mutedCharacterIDs.contains(characterID)
    }

    func setMuted(_ muted: Bool, for characterID: UUID) {
        if muted { mutedCharacterIDs.insert(characterID) }
        else { mutedCharacterIDs.remove(characterID) }
        UserDefaults.standard.set(mutedCharacterIDs.map(\.uuidString), forKey: Keys.muted)
        if bark.enabled { Task { await bark.sync() } }
    }

    func toggleMute(for characterID: UUID) {
        setMuted(!isMuted(characterID), for: characterID)
    }

    // MARK: - Scene Lifecycle & Badge

    func handleScenePhase(_ phase: ScenePhase, hasRunningChat: Bool) {
        switch phase {
        case .active:
            isAppActive = true
            bark.sceneChanged(active: true)
            keepAlive.stop()
            endBackgroundTask()
            clearBadge()
            if let id = model?.activeCharacter?.id {
                clearDelivered(for: id)
            }
            Task { await refreshAuthorizationStatus() }
        case .inactive:
            isAppActive = false
        case .background:
            isAppActive = false
            banner = nil
            bark.sceneChanged(active: false)
            if isEnabled, stayConnected, isAuthorized {
                keepAlive.start()
            } else if hasRunningChat {
                beginBackgroundTaskIfNeeded()
            }
        @unknown default:
            break
        }
    }

    func clearDelivered(for characterID: UUID) {
        let prefix = characterID.uuidString
        Task {
            let delivered = await center.deliveredNotifications()
            let ids = delivered
                .filter { ($0.request.content.userInfo["characterID"] as? String) == prefix }
                .map(\.request.identifier)
            if !ids.isEmpty {
                center.removeDeliveredNotifications(withIdentifiers: ids)
            }
        }
    }

    func clearBadge() {
        unreadCount = 0
        Task { try? await center.setBadgeCount(0) }
    }

    private func beginBackgroundTaskIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "MistReplyWait") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    // MARK: - Posting Notifications

    /// Called when an assistant reply finishes on any character's chat.
    func notifyAssistantReply(
        characterID: UUID,
        rawText: String,
        reaction: String?,
        sessionKey: String?,
        sessionTitle: String?
    ) {
        guard isEnabled, !isMuted(characterID) else { return }
        guard let model, !model.characters.isHidden(characterID),
              let character = model.characters.character(characterID) else { return }
        guard let body = Self.formatNotificationBody(rawText: rawText, reaction: reaction) else { return }

        // Suppress if the user is actively looking at this exact conversation right now.
        if isViewingConversation(characterID: characterID, sessionKey: sessionKey) {
            return
        }

        let photo = model.characters.photos[characterID]
        let subtitle = (sessionTitle != nil && sessionTitle != "Main chat") ? sessionTitle : nil

        // While the app is open, use Mist's own banner instead of an iOS notification.
        if isAppActive && UIApplication.shared.applicationState == .active {
            showBanner(InAppBanner(characterID: characterID, title: character.displayName,
                                   subtitle: subtitle, body: body, sessionKey: sessionKey))
            return
        }

        // The gateway is already sending this one through Bark.
        if bark.isDelivering {
            endBackgroundTask()
            return
        }

        Task {
            await postCommunicationNotification(
                character: character,
                photo: photo,
                body: body,
                subtitle: subtitle,
                sessionKey: sessionKey,
                delay: nil,
                incrementBadge: !isAppActive
            )
            if !isAppActive {
                endBackgroundTask()
            }
        }
    }

    // MARK: - In-App Banner

    func showBanner(_ banner: InAppBanner) {
        Haptics.impact(.medium)
        self.banner = banner
    }

    func dismissBanner() {
        banner = nil
    }

    /// Shows the in-app banner as a reply from the active character would look.
    func sendTestBanner() {
        guard let character = model?.activeCharacter ?? model?.characters.visible.first else { return }
        showBanner(InAppBanner(characterID: character.id, title: character.displayName, subtitle: nil,
                               body: "This is how replies look while Mist is open.", sessionKey: nil))
    }

    /// Opens a conversation from a banner or notification tap.
    func openConversation(characterID: UUID, sessionKey: String?) {
        // Old notifications and `mist://` links can still name a hidden character.
        guard let model, !model.characters.isHidden(characterID),
              let character = model.characters.character(characterID) else { return }
        model.drawerOpen = false
        model.showingContact = false
        model.showingSettings = false
        model.activate(character)
        clearDelivered(for: characterID)
        guard let sessionKey, let chat = model.chat(for: character) else { return }
        // Gateway keys can be fully qualified (`agent:main:main`) where the app's are short.
        let key = chat.sessions.first {
            $0.key == sessionKey || sessionKey.hasSuffix(":" + $0.key) || $0.key.hasSuffix(":" + sessionKey)
        }?.key ?? sessionKey
        if chat.selectedKey != key {
            Task { await chat.open(key) }
        }
    }

    /// Sends a real native Communication Notification so the user can preview
    /// how alerts with profile pictures look on their device. Only shows once the app is
    /// in the background, so the delay leaves time to leave the app or lock the phone.
    @discardableResult
    func sendTestNotification(delay: TimeInterval = 5) async -> Bool {
        if authorizationStatus == .notDetermined {
            let granted = await requestAuthorization()
            guard granted else { return false }
        }
        guard isAuthorized else { return false }

        let character = model?.activeCharacter
            ?? model?.characters.visible.first
            ?? Character(name: "Mist", about: "Your OpenClaw companion")
        let photo = model?.characters.photos[character.id]

        await postCommunicationNotification(
            character: character,
            photo: photo,
            body: "Notifications are ready — replies from \(character.displayName) will appear like this.",
            subtitle: nil,
            sessionKey: nil,
            delay: delay,
            incrementBadge: false
        )
        return true
    }

    private func isViewingConversation(characterID: UUID, sessionKey: String?) -> Bool {
        guard let model else { return false }
        let appActive = isAppActive && UIApplication.shared.applicationState == .active
        guard appActive else { return false }
        guard model.activeCharacter?.id == characterID else { return false }
        guard !model.drawerOpen, !model.showingContact, !model.showingSettings else { return false }
        if let sessionKey, let currentKey = model.activeChat?.selectedKey, sessionKey != currentKey {
            return false
        }
        return true
    }

    private func postCommunicationNotification(
        character: Character,
        photo: UIImage?,
        body: String,
        subtitle: String?,
        sessionKey: String?,
        delay: TimeInterval?,
        incrementBadge: Bool
    ) async {
        await refreshAuthorizationStatus()
        guard isAuthorized else { return }

        let conversationID = sessionKey.map { "\(character.id.uuidString)|\($0)" } ?? character.id.uuidString
        let avatarData = Self.makeAvatarPNGData(photo: photo, color: character.color)

        let base = UNMutableNotificationContent()
        base.title = character.displayName
        if let subtitle, !subtitle.isEmpty { base.subtitle = subtitle }
        base.body = body
        base.sound = .default
        base.categoryIdentifier = Self.messageCategoryID
        base.threadIdentifier = conversationID
        base.interruptionLevel = .active
        base.userInfo = [
            "characterID": character.id.uuidString,
            "sessionKey": sessionKey ?? "",
        ]
        if incrementBadge {
            unreadCount += 1
            base.badge = NSNumber(value: unreadCount)
        }

        let finalContent: UNNotificationContent
        let handle = INPersonHandle(value: character.id.uuidString, type: .unknown)
        let avatar = avatarData.map { INImage(imageData: $0) }
        let sender = INPerson(
            personHandle: handle,
            nameComponents: nil,
            displayName: character.displayName,
            image: avatar,
            contactIdentifier: nil,
            customIdentifier: character.id.uuidString,
            isMe: false,
            suggestionType: .instantMessageAddress
        )
        let intent = INSendMessageIntent(
            recipients: nil,
            outgoingMessageType: .outgoingMessageText,
            content: body,
            speakableGroupName: nil,
            conversationIdentifier: conversationID,
            serviceName: "Mist",
            sender: sender,
            attachments: nil
        )
        if let avatar {
            intent.setImage(avatar, forParameterNamed: \.sender)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()

        if let updated = try? base.updating(from: intent) {
            finalContent = updated
        } else {
            if let avatarData, let attachment = Self.makeImageAttachment(data: avatarData, id: character.id.uuidString) {
                base.attachments = [attachment]
            }
            finalContent = base
        }

        let trigger = delay.flatMap { $0 > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false) : nil }
        let requestID = "mist-\(character.id.uuidString)-\(UUID().uuidString)"
        let request = UNNotificationRequest(identifier: requestID, content: finalContent, trigger: trigger)
        try? await center.add(request)
    }

    // MARK: - Categories & Actions

    private func registerCategories() {
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyActionID,
            title: "Reply",
            options: [],
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Message"
        )
        let category = UNNotificationCategory(
            identifier: Self.messageCategoryID,
            actions: [reply],
            intentIdentifiers: ["INSendMessageIntent"],
            options: [.customDismissAction]
        )
        center.setNotificationCategories([category])
    }

    fileprivate func handleNotificationResponse(_ response: UNNotificationResponse) {
        let info = response.notification.request.content.userInfo
        guard let idString = info["characterID"] as? String,
              let characterID = UUID(uuidString: idString),
              let model,
              let character = model.characters.character(characterID) else { return }

        let sessionKey = (info["sessionKey"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        if response.actionIdentifier == Self.replyActionID,
           let textResponse = response as? UNTextInputNotificationResponse {
            let replyText = textResponse.userText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !replyText.isEmpty else { return }
            beginBackgroundTaskIfNeeded()
            if let chat = model.chat(for: character) {
                chat.connection.start()
                Task {
                    if let sessionKey, chat.selectedKey != sessionKey {
                        await chat.open(sessionKey)
                    }
                    await chat.send(replyText, attachments: [])
                    endBackgroundTask()
                }
            }
            return
        }

        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            openConversation(characterID: characterID, sessionKey: sessionKey)
        }
    }

    // MARK: - Formatting

    /// Produces clean, readable notification text from a raw assistant reply:
    /// strips agent directives, removes `mist-ui` JSON blocks (summarizing them if
    /// no prose accompanied them), and strips common markdown punctuation.
    static func formatNotificationBody(rawText: String, reaction: String?) -> String? {
        let (cleaned, extractedReaction) = MessageText.cleanAssistant(rawText)
        let effectiveReaction = reaction ?? extractedReaction

        var textChunks: [String] = []
        var firstComponentType: String?
        var firstComponentTitle: String?

        for seg in ReplySegmenter.split(cleaned, baseID: "notif") {
            switch seg {
            case .text(_, let t):
                let plain = stripMarkdown(t).trimmingCharacters(in: .whitespacesAndNewlines)
                if !plain.isEmpty { textChunks.append(plain) }
            case .voice(_, let payload):
                if firstComponentType == nil {
                    firstComponentType = "voice"
                    firstComponentTitle = payload.caption
                }
            case .component(_, let node):
                if firstComponentType == nil {
                    firstComponentType = node.type
                    firstComponentTitle = node.str("title")
                }
            default:
                break
            }
        }

        if !textChunks.isEmpty {
            let joined = textChunks.joined(separator: " ")
            return joined.count > 240 ? String(joined.prefix(239)) + "…" : joined
        }
        if let type = firstComponentType {
            if let title = firstComponentTitle, !title.isEmpty {
                return title
            }
            return componentSummary(for: type)
        }
        if let emoji = effectiveReaction, !emoji.isEmpty {
            return "Reacted \(emoji)"
        }
        return nil
    }

    private static func stripMarkdown(_ s: String) -> String {
        var out = s
        // [label](url) -> label
        out = out.replacing(#/\[([^\]]+)\]\([^\)]+\)/#, with: { String($0.output.1) })
        // Bold / italic / inline code markers
        out = out.replacingOccurrences(of: "**", with: "")
        out = out.replacingOccurrences(of: "__", with: "")
        out = out.replacingOccurrences(of: "`", with: "")
        // Collapse newlines and repeated spaces
        out = out.replacing(#/\s+/#, with: " ")
        return out
    }

    private static func componentSummary(for type: String) -> String {
        switch type {
        case "poll": "Sent a poll"
        case "chart", "sparkline": "Sent a chart"
        case "song", "track", "album": "Shared music"
        case "voice", "audio": "Sent a voice message"
        case "video": "Shared a video"
        case "map": "Shared a location"
        case "checklist": "Sent a checklist"
        case "image": "Sent an image"
        case "ticker": "Sent a price update"
        default: "Sent a card"
        }
    }

    // MARK: - Avatar Rendering

    /// Returns square PNG data suitable for `INImage(imageData:)`.
    /// Uses the character's photo when present, or renders their tinted Mist crystal
    /// so every character has a distinct profile picture in notifications.
    static func makeAvatarPNGData(photo: UIImage?, color: Color) -> Data? {
        let side: CGFloat = 256
        let size = CGSize(width: side, height: side)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            if let photo {
                let scale = max(side / max(photo.size.width, 1), side / max(photo.size.height, 1))
                let drawSize = CGSize(width: photo.size.width * scale, height: photo.size.height * scale)
                let origin = CGPoint(x: (side - drawSize.width) / 2, y: (side - drawSize.height) / 2)
                photo.draw(in: CGRect(origin: origin, size: drawSize))
            } else {
                drawCrystalAvatar(in: ctx.cgContext, size: size, color: UIColor(color))
            }
        }
        return image.pngData()
    }

    private static func drawCrystalAvatar(in cg: CGContext, size: CGSize, color: UIColor) {
        let bg = UIColor(Theme.background)
        cg.setFillColor(bg.cgColor)
        cg.fill(CGRect(origin: .zero, size: size))

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let unit = size.height / 3.4

        // Soft halo
        let haloColors = [color.withAlphaComponent(0.45).cgColor, UIColor.clear.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: haloColors, locations: [0, 1]) {
            cg.drawRadialGradient(grad, startCenter: center, startRadius: 0,
                                  endCenter: center, endRadius: unit * 1.65, options: [])
        }

        // Static octahedron matching MistAvatar
        let spin = Double.pi / 5
        func project(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: center.x + CGFloat(x) * unit, y: center.y - CGFloat(y) * unit)
        }
        let eq = (0..<4).map { k -> (x: Double, z: Double) in
            let a = spin + Double(k) * .pi / 2
            return (0.8 * cos(a), 0.8 * sin(a))
        }
        let light = (x: -0.55, y: 0.75, z: 0.65)

        struct Face { let pts: [CGPoint]; let depth: Double; let shade: Double }
        var faces: [Face] = []
        for k in 0..<4 {
            let a = eq[k], b = eq[(k + 1) % 4]
            for apexY in [1.3, -1.3] {
                let u = (x: a.x, y: -apexY, z: a.z), v = (x: b.x, y: -apexY, z: b.z)
                var n = (x: u.y * v.z - u.z * v.y, y: u.z * v.x - u.x * v.z, z: u.x * v.y - u.y * v.x)
                if n.y * apexY < 0 { n = (-n.x, -n.y, -n.z) }
                let len = sqrt(n.x * n.x + n.y * n.y + n.z * n.z)
                let nz = n.z / len
                let diff = max(0, (n.x * light.x + n.y * light.y + n.z * light.z) / len)
                faces.append(Face(pts: [project(0, apexY), project(a.x, 0), project(b.x, 0)], depth: nz, shade: diff))
            }
        }

        func fillFace(_ pts: [CGPoint], fill: UIColor, stroke: UIColor? = nil) {
            cg.beginPath()
            cg.move(to: pts[0])
            cg.addLine(to: pts[1])
            cg.addLine(to: pts[2])
            cg.closePath()
            cg.setFillColor(fill.cgColor)
            if let stroke {
                cg.setStrokeColor(stroke.cgColor)
                cg.setLineWidth(max(1.2, unit * 0.03))
                cg.drawPath(using: .fillStroke)
            } else {
                cg.fillPath()
            }
        }

        for f in faces where f.depth <= 0 {
            fillFace(f.pts, fill: color.withAlphaComponent(0.22 + 0.1 * f.shade))
        }

        let coreColors = [UIColor.white.withAlphaComponent(0.95).cgColor,
                          color.withAlphaComponent(0.55).cgColor,
                          UIColor.clear.cgColor] as CFArray
        if let coreGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: coreColors, locations: [0, 0.55, 1]) {
            cg.drawRadialGradient(coreGrad, startCenter: center, startRadius: 0,
                                  endCenter: center, endRadius: unit * 0.65, options: [])
        }

        let edgeColor = UIColor(red: 0.9, green: 0.98, blue: 1, alpha: 0.85)
        for f in faces where f.depth > 0 {
            let alpha = 0.55 + 0.35 * (0.3 + 0.7 * f.shade)
            fillFace(f.pts, fill: color.withAlphaComponent(alpha), stroke: edgeColor)
        }
    }

    private static func makeImageAttachment(data: Data, id: String) -> UNNotificationAttachment? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mist-avatar-\(id)-\(UUID().uuidString).png")
        do {
            try data.write(to: url)
            return try UNNotificationAttachment(identifier: "avatar", url: url)
        } catch {
            return nil
        }
    }
}

// MARK: - UNUserNotificationCenterDelegate Proxy

private final class DelegateProxy: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private weak var manager: NotificationManager?

    init(manager: NotificationManager) {
        self.manager = manager
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // In the app, replies show as Mist's own banner instead.
        []
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        await MainActor.run {
            manager?.handleNotificationResponse(response)
        }
    }
}
