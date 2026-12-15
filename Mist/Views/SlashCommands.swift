import SwiftUI

/// A gateway slash command from `commands.list` (OpenClaw built-ins, skills and plugins).
struct SlashCommand: Identifiable, Hashable {
    struct Choice: Hashable { let value: String; let label: String }
    struct Arg: Hashable {
        let name: String
        let description: String
        let required: Bool
        let choices: [Choice]
    }

    let name: String
    let trigger: String
    let aliases: [String]
    let description: String
    let category: String
    let source: String
    let acceptsArgs: Bool
    let args: [Arg]
    var id: String { trigger }

    init?(_ v: JSONValue) {
        guard let name = v["name"]?.string, v["scope"]?.string != "native" else { return nil }
        let aliases = (v["textAliases"]?.array ?? []).compactMap(\.string).map { $0.hasPrefix("/") ? $0 : "/" + $0 }
        self.name = name
        self.aliases = aliases
        trigger = aliases.first ?? "/" + name
        description = v["description"]?.string ?? ""
        source = v["source"]?.string ?? "native"
        category = v["category"]?.string ?? (source == "skill" ? "skills" : source == "plugin" ? "plugins" : "other")
        acceptsArgs = v["acceptsArgs"]?.bool ?? false
        args = (v["args"]?.array ?? []).compactMap { a in
            guard let n = a["name"]?.string else { return nil }
            return Arg(name: n, description: a["description"]?.string ?? "", required: a["required"]?.bool ?? false,
                       choices: (a["choices"]?.array ?? []).compactMap { c in
                           c["value"]?.string.map { Choice(value: $0, label: c["label"]?.string ?? $0) }
                       })
        }
    }

    var argHint: String {
        args.map { $0.required ? "<\($0.name)>" : "[\($0.name)]" }.joined(separator: " ")
    }

    var symbol: String {
        switch category {
        case "session": "bubble.left.and.text.bubble.right"
        case "options": "slider.horizontal.3"
        case "status": "info.circle"
        case "management": "gearshape.2"
        case "media": "photo.on.rectangle"
        case "tools": "wrench.and.screwdriver"
        case "skills": "sparkles"
        case "plugins": "puzzlepiece.extension"
        default: "command"
        }
    }

    static let categoryOrder = ["session", "options", "status", "tools", "media", "skills", "plugins", "management", "other"]
    static func title(for category: String) -> String {
        switch category {
        case "session": "Conversation"
        case "options": "Options"
        case "status": "Status"
        case "management": "Management"
        case "media": "Media"
        case "tools": "Tools"
        case "skills": "Skills"
        case "plugins": "Plugins"
        default: "Other"
        }
    }

    /// Prefix matches first, then substring, then description, then loose subsequence.
    func score(_ query: String) -> Int {
        let q = query.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        if q.isEmpty { return 1 }
        var names: [String] = [String(trigger.dropFirst()).lowercased()]
        for a in aliases { names.append(String(a.dropFirst()).lowercased()) }
        if names.contains(where: { $0.hasPrefix(q) }) { return 100 - min(names[0].count, 50) }
        if names.contains(where: { $0.contains(q) }) { return 40 }
        if description.lowercased().contains(q) { return 20 }
        return Self.isSubsequence(q, of: names[0]) ? 5 : 0
    }

    private static func isSubsequence(_ q: String, of s: String) -> Bool {
        var it = s.makeIterator()
        for ch in q {
            var found = false
            while !found, let c = it.next() { found = c == ch }
            if !found { return false }
        }
        return true
    }

    static func search(_ commands: [SlashCommand], _ query: String) -> [SlashCommand] {
        if query.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).isEmpty {
            // Nothing typed yet: conversation and options commands first.
            let rank = { (c: SlashCommand) in categoryOrder.firstIndex(of: c.category) ?? categoryOrder.count }
            return commands.sorted { rank($0) != rank($1) ? rank($0) < rank($1) : $0.trigger < $1.trigger }
        }
        let scored: [(cmd: SlashCommand, score: Int)] = commands.map { ($0, $0.score(query)) }.filter { $0.score > 0 }
        let sorted = scored.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            return a.cmd.trigger < b.cmd.trigger
        }
        return sorted.map { $0.cmd }
    }
}

/// Floating list above the composer while typing `/…`, then the argument choices once a
/// command with choices is typed.
struct CommandSuggestions: View {
    @Environment(\.characterColor) private var accent
    let commands: [SlashCommand]
    @Binding var text: String
    var onSend: (String) -> Void

    var body: some View {
        let state = parse()
        if !state.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch state {
                    case .commands(let list):
                        ForEach(list.prefix(30)) { c in
                            row(icon: c.symbol, title: c.trigger, hint: c.argHint, detail: c.description) { pick(c) }
                        }
                    case .choices(let cmd, let choices):
                        Text(cmd.args.first?.description ?? cmd.description)
                            .font(.caption).foregroundStyle(Theme.secondaryText)
                            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
                        ForEach(choices, id: \.self) { ch in
                            row(icon: "arrow.turn.down.right", title: ch.label, hint: ch.label == ch.value ? "" : ch.value, detail: nil) {
                                onSend("\(cmd.trigger) \(ch.value)")
                                text = ""
                            }
                        }
                    case .none: EmptyView()
                    }
                }
                .padding(.vertical, 4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 280)
            .fixedSize(horizontal: false, vertical: true)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private enum State {
        case none
        case commands([SlashCommand])
        case choices(SlashCommand, [SlashCommand.Choice])
        var isEmpty: Bool {
            switch self {
            case .none: true
            case .commands(let l): l.isEmpty
            case .choices(_, let c): c.isEmpty
            }
        }
    }

    private func parse() -> State {
        guard text.hasPrefix("/"), !text.contains("\n") else { return .none }
        if let space = text.firstIndex(of: " ") {
            let head = String(text[..<space]).lowercased()
            let rest = text[text.index(after: space)...].lowercased()
            guard !rest.contains(" "),
                  let cmd = commands.first(where: { ([$0.trigger] + $0.aliases).map { $0.lowercased() }.contains(head) }),
                  let arg = cmd.args.first, !arg.choices.isEmpty else { return .none }
            let matches = arg.choices.filter { rest.isEmpty || $0.value.lowercased().hasPrefix(rest) || $0.label.lowercased().contains(rest) }
            return .choices(cmd, matches)
        }
        return .commands(SlashCommand.search(commands, text))
    }

    private func pick(_ c: SlashCommand) {
        UISelectionFeedbackGenerator().selectionChanged()
        if c.acceptsArgs || !c.args.isEmpty {
            text = c.trigger + " "
        } else {
            onSend(c.trigger)
            text = ""
        }
    }

    private func row(icon: String, title: String, hint: String, detail: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 28, height: 28)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title).font(.system(size: 15, weight: .semibold, design: .monospaced))
                        if !hint.isEmpty {
                            Text(hint).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.system(size: 12)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Full searchable list of commands, grouped by category.
struct CommandBrowser: View {
    private var dismiss = SheetDismiss()
    @Environment(\.characterColor) private var accent
    let commands: [SlashCommand]
    var onPick: (SlashCommand) -> Void
    @State private var query = ""

    init(commands: [SlashCommand], onPick: @escaping (SlashCommand) -> Void) {
        self.commands = commands
        self.onPick = onPick
    }

    var body: some View {
        KitPage(title: "Commands") {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.secondaryText)
                TextField("", text: $query, prompt: Text("Search commands").foregroundStyle(Theme.secondaryText))
                    .textFieldStyle(.plain)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)

            if commands.isEmpty {
                empty("No commands", "Connect to load this agent's commands.")
            } else if query.isEmpty {
                let groups = Dictionary(grouping: commands, by: \.category)
                ForEach(SlashCommand.categoryOrder.filter { groups[$0] != nil } +
                        groups.keys.filter { !SlashCommand.categoryOrder.contains($0) }.sorted(), id: \.self) { cat in
                    KitSection(SlashCommand.title(for: cat)) {
                        ForEach(groups[cat]!.sorted { $0.trigger < $1.trigger }) { row($0) }
                    }
                }
            } else {
                let found = SlashCommand.search(commands, query)
                if found.isEmpty {
                    empty("No results", "Nothing matches “\(query)”.")
                } else {
                    KitCard { ForEach(found) { row($0) } }
                }
            }
        }
    }

    private func empty(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "command").font(.system(size: 28)).foregroundStyle(Theme.secondaryText)
            Text(title).font(.headline).foregroundStyle(Theme.text)
            Text(detail).font(.footnote).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private func row(_ c: SlashCommand) -> some View {
        Button {
            onPick(c)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: c.symbol)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(width: 30, height: 30)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(c.trigger).font(.system(size: 15, weight: .semibold, design: .monospaced)).foregroundStyle(Theme.text)
                        if !c.argHint.isEmpty {
                            Text(c.argHint).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    if !c.description.isEmpty {
                        Text(c.description).font(.subheadline).foregroundStyle(Theme.secondaryText)
                    }
                    if c.aliases.count > 1 {
                        Text("Also " + c.aliases.dropFirst().joined(separator: ", "))
                            .font(.caption).foregroundStyle(Theme.secondaryText.opacity(0.8))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowButtonStyle())
    }
}
