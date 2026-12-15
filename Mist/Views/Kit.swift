import SwiftUI
import UIKit

// Mist's own controls: cards, rows, toggles, choice pills, headers and action sheets.
// They replace Form/List/Menu/Toggle/Picker/confirmationDialog so screens look the same on
// iPhone and Mac Catalyst (where the system versions turn into checkboxes, popup menus and alerts).

// MARK: - Page

/// A scrolling page of cards under a themed header. Use inside an `appSheet`.
struct KitPage<Content: View, Trailing: View>: View {
    let title: String
    var leading: KitHeader<Trailing>.Leading = .close
    var maxWidth: CGFloat = 640
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var pop

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content() }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            KitHeader(title: title, leading: leading, trailing: trailing)
        }
        .background(Theme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        // The hidden navigation bar's swipe-back only works on touch screens.
        .trackpadSwipeBack(enabled: leading == .back) { pop() }
    }
}

extension KitPage where Trailing == EmptyView {
    init(title: String, leading: KitHeader<EmptyView>.Leading = .close, maxWidth: CGFloat = 640,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, leading: leading, maxWidth: maxWidth, trailing: { EmptyView() }, content: content)
    }
}

/// Glass buttons on either side of a centered title, like the profile and chat headers.
struct KitHeader<Trailing: View>: View {
    enum Leading { case close, back, cancel, none }

    let title: String
    var leading: Leading = .close
    @ViewBuilder var trailing: () -> Trailing
    private var sheetDismiss = SheetDismiss()
    @Environment(\.dismiss) private var pop

    init(title: String, leading: Leading = .close, @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.leading = leading
        self.trailing = trailing
    }

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .padding(.horizontal, 110)
            HStack {
                switch leading {
                case .close: GlassIconButton(systemName: "xmark") { sheetDismiss() }
                case .back: GlassIconButton(systemName: "chevron.left") { pop() }
                case .cancel: KitGlassButton("Cancel") { sheetDismiss() }
                case .none: EmptyView()
                }
                Spacer()
                trailing()
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .background {
            LinearGradient(colors: [Theme.background, Theme.background.opacity(0.85), Theme.background.opacity(0)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
                .allowsHitTesting(false)
        }
    }
}

extension KitHeader where Trailing == EmptyView {
    init(title: String, leading: Leading = .close) {
        self.init(title: title, leading: leading, trailing: { EmptyView() })
    }
}

/// Text button in a glass capsule, for header actions like Done and Save.
struct KitGlassButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(prominent && enabled ? Theme.accentText : Theme.text)
                .padding(.horizontal, 16)
                .frame(height: 44)
        }
        .buttonStyle(.plain)
        .glassEffect(prominent && enabled ? .regular.tint(Theme.accent).interactive() : .regular.interactive(), in: .capsule)
        .opacity(enabled ? 1 : 0.45)
    }
}

// MARK: - Sections

/// A titled card. Rows inside get hairline dividers between them.
struct KitSection<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: () -> Content

    init(_ title: String? = nil, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title.uppercased())
                    .font(.system(size: 12, weight: .semibold))
                    .tracking(0.4)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 6)
            }
            KitCard(content: content)
            if let footer {
                Text(LocalizedStringKey(footer))
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Rounded card with dividers between its children.
struct KitCard<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content()) { subviews in
                ForEach(Array(subviews.enumerated()), id: \.element.id) { i, sub in
                    if i > 0 { Theme.hairline.frame(height: 1).padding(.leading, 14) }
                    sub
                }
            }
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.hairline))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

// MARK: - Rows

/// Icon, title, optional subtitle and a trailing view. Tappable when given an action.
struct KitRow<Trailing: View>: View {
    var icon: String?
    var iconColor: Color?
    let title: String
    var subtitle: String?
    var role: ButtonRole?
    var chevron = false
    var action: (() -> Void)?
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, icon: String? = nil, iconColor: Color? = nil, subtitle: String? = nil,
         role: ButtonRole? = nil, chevron: Bool = false, action: (() -> Void)? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
        self.subtitle = subtitle
        self.role = role
        self.chevron = chevron
        self.action = action
        self.trailing = trailing
    }

    var body: some View {
        if let action {
            Button(action: action) { label }
                .buttonStyle(KitRowButtonStyle())
        } else {
            label
        }
    }

    private var tint: Color { role == .destructive ? Theme.danger : Theme.text }

    private var label: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(role == .destructive ? Theme.danger : (iconColor ?? Theme.accent))
                    .frame(width: 24)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(tint)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing()
                .foregroundStyle(Theme.secondaryText)
            if chevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
        .opacity(enabled ? 1 : 0.45)
    }
}

extension KitRow where Trailing == EmptyView {
    init(_ title: String, icon: String? = nil, iconColor: Color? = nil, subtitle: String? = nil,
         role: ButtonRole? = nil, chevron: Bool = false, action: (() -> Void)? = nil) {
        self.init(title, icon: icon, iconColor: iconColor, subtitle: subtitle, role: role, chevron: chevron,
                  action: action, trailing: { EmptyView() })
    }
}

extension KitRow where Trailing == Text {
    init(_ title: String, icon: String? = nil, iconColor: Color? = nil, subtitle: String? = nil, value: String,
         chevron: Bool = false, action: (() -> Void)? = nil) {
        self.init(title, icon: icon, iconColor: iconColor, subtitle: subtitle, chevron: chevron,
                  action: action, trailing: { Text(value) })
    }
}

/// Highlights a row while pressed.
struct KitRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.08 : 0))
            .contentShape(Rectangle())
    }
}

/// A row with a themed switch.
struct KitToggleRow: View {
    let title: String
    var icon: String?
    var subtitle: String?
    @Binding var isOn: Bool

    init(_ title: String, icon: String? = nil, subtitle: String? = nil, isOn: Binding<Bool>) {
        self.title = title
        self.icon = icon
        self.subtitle = subtitle
        self._isOn = isOn
    }

    var body: some View {
        KitRow(title, icon: icon, subtitle: subtitle, action: { isOn.toggle() }) {
            KitSwitch(isOn: isOn)
        }
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// The switch itself. The same on iPhone and Mac (Catalyst's own Toggle is a checkbox).
struct KitSwitch: View {
    let isOn: Bool
    @Environment(\.characterColor) private var characterColor

    var body: some View {
        Capsule()
            .fill(isOn ? Theme.accent : Color.white.opacity(0.14))
            .frame(width: 50, height: 30)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .padding(3)
            }
            .animation(.snappy(duration: 0.2), value: isOn)
    }
}

/// Toggle style for any remaining `Toggle`s.
struct KitToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label.foregroundStyle(Theme.text)
                Spacer()
                KitSwitch(isOn: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A row of pills for picking one of a few options, with a sliding highlight.
struct KitSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { v in
                Button {
                    withAnimation(.snappy) { selection = v }
                } label: {
                    Text(label(v))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(selection == v ? Theme.text : Theme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background {
                            if selection == v {
                                Capsule().fill(Color.white.opacity(0.14))
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == v ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.06), in: Capsule())
    }
}

/// A title above a segmented control, as one card row.
struct KitSegmentedRow<Value: Hashable>: View {
    let title: String
    var icon: String?
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 24)
                }
                Text(title).foregroundStyle(Theme.text)
            }
            KitSegmented(options: options, selection: $selection, label: label)
        }
        .padding(14)
    }
}

/// A row that opens an action sheet of options and shows the current one.
struct KitChoiceRow<Value: Hashable>: View {
    let title: String
    var icon: String?
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @State private var open = false

    var body: some View {
        KitRow(title, icon: icon, action: { open = true }) {
            HStack(spacing: 4) {
                Text(label(selection)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
            }
        }
        .optionsSheet(isPresented: $open, title: title) {
            ForEach(options, id: \.self) { v in
                KitAction(label(v), systemImage: v == selection ? "checkmark" : nil) { selection = v }
            }
        }
    }
}

/// A themed text field row.
struct KitTextField: View {
    let placeholder: String
    @Binding var text: String
    var axis: Axis = .horizontal
    var secure = false
    var monospaced = false

    init(_ placeholder: String, text: Binding<String>, axis: Axis = .horizontal, secure: Bool = false, monospaced: Bool = false) {
        self.placeholder = placeholder
        self._text = text
        self.axis = axis
        self.secure = secure
        self.monospaced = monospaced
    }

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: prompt)
            } else {
                TextField("", text: $text, prompt: prompt, axis: axis)
                    .lineLimit(axis == .vertical ? 2...6 : 1...1)
            }
        }
        .font(monospaced ? .system(.body, design: .monospaced) : .body)
        .foregroundStyle(Theme.text)
        .textFieldStyle(.plain)
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(minHeight: 50)
    }

    private var prompt: Text { Text(placeholder).foregroundStyle(Theme.secondaryText.opacity(0.8)) }
}

/// Full-width button for the bottom of a page.
struct KitPrimaryButton: View {
    let title: String
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.accentText)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(Theme.accent).interactive(), in: .capsule)
        .opacity(enabled ? 1 : 0.45)
    }
}

/// The look of `KitPillButton`, for controls that take a label (like PhotosPicker).
struct KitPillLabel: View {
    let title: String
    var role: ButtonRole?

    init(_ title: String, role: ButtonRole? = nil) {
        self.title = title
        self.role = role
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(role == .destructive ? Theme.danger : Theme.text)
            .padding(.horizontal, 16)
            .frame(height: 36)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// Small capsule button, for inline actions like "Try again" and "Change photo".
struct KitPillButton: View {
    let title: String
    var role: ButtonRole?
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(action: action) { KitPillLabel(title, role: role) }
            .buttonStyle(.plain)
    }
}

// MARK: - Action sheet

/// One option in a Mist action sheet.
struct KitAction: View {
    let title: String
    var systemImage: String?
    var role: ButtonRole?
    let action: () -> Void
    @Environment(\.kitActionDone) private var done

    init(_ title: String, systemImage: String? = nil, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button {
            done?()
            // Run after the sheet starts closing, so follow-up sheets don't collide with it.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                action()
            }
        } label: {
            HStack(spacing: 12) {
                Text(title).foregroundStyle(role == .destructive ? Theme.danger : Theme.text)
                Spacer()
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(role == .destructive ? Theme.danger : Theme.accent)
                }
            }
            .font(.system(size: 17))
            .padding(.horizontal, 18)
            .frame(height: 52)
            .contentShape(Rectangle())
        }
        .buttonStyle(KitRowButtonStyle())
    }
}

extension EnvironmentValues {
    @Entry var kitActionDone: (() -> Void)? = nil
    @Entry var kitSheetHost: KitSheetHost? = nil
}

extension View {
    /// A themed action sheet sliding up from the bottom, in place of `Menu` and `confirmationDialog`.
    /// Shows over the nearest `kitSheetHost()` (the window or the sheet this view is in).
    func optionsSheet<Actions: View>(isPresented: Binding<Bool>, title: String? = nil, message: String? = nil,
                                     @ViewBuilder actions: @escaping () -> Actions) -> some View {
        modifier(KitSheetTrigger(isPresented: isPresented, title: title, message: message, actions: actions))
    }

    /// A themed confirmation for a destructive action.
    func confirm(_ title: String, isPresented: Binding<Bool>, message: String? = nil, action actionTitle: String,
                 perform: @escaping () -> Void) -> some View {
        optionsSheet(isPresented: isPresented, title: title, message: message) {
            KitAction(actionTitle, role: .destructive, action: perform)
        }
    }

    /// Where option sheets from inside this view appear. Put it at the root of each window and sheet.
    func kitSheetHost() -> some View { modifier(KitSheetHostModifier()) }
}

@Observable
final class KitSheetHost {
    struct Request {
        let id: UUID
        let title: String?
        let message: String?
        let actions: AnyView
        let close: () -> Void
    }
    var request: Request?
}

private struct KitSheetTrigger<Actions: View>: ViewModifier {
    @Binding var isPresented: Bool
    let title: String?
    let message: String?
    @ViewBuilder let actions: () -> Actions
    @Environment(\.kitSheetHost) private var host
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, shown in
                guard let host else { return }
                if shown {
                    let binding = $isPresented
                    host.request = .init(id: id, title: title, message: message, actions: AnyView(actions()),
                                         close: { binding.wrappedValue = false })
                } else if host.request?.id == id {
                    host.request = nil
                }
            }
    }
}

private struct KitSheetHostModifier: ViewModifier {
    @State private var host = KitSheetHost()

    func body(content: Content) -> some View {
        content
            .environment(\.kitSheetHost, host)
            .overlay {
                ZStack(alignment: .bottom) {
                    if let r = host.request {
                        Color.black.opacity(0.45)
                            .ignoresSafeArea()
                            .onTapGesture { close() }
                            .transition(.opacity)
                        KitSheetPanel(title: r.title, message: r.message, actions: r.actions, close: close)
                            .id(r.id)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .animation(.spring(response: 0.34, dampingFraction: 0.9), value: host.request?.id)
            }
    }

    private func close() {
        let r = host.request
        host.request = nil
        r?.close()
    }
}

private struct KitSheetPanel: View {
    let title: String?
    let message: String?
    let actions: AnyView
    let close: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                if title != nil || message != nil {
                    VStack(spacing: 4) {
                        if let title { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.text) }
                        if let message { Text(message).font(.footnote).foregroundStyle(Theme.secondaryText) }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    Theme.hairline.frame(height: 1)
                }
                Group(subviews: actions) { subviews in
                    ForEach(Array(subviews.enumerated()), id: \.element.id) { i, sub in
                        if i > 0 { Theme.hairline.frame(height: 1).padding(.leading, 18) }
                        sub
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.hairline))

            Button(action: close) {
                Text("Cancel")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .keyboardShortcut(.cancelAction)
        }
        .environment(\.kitActionDone, close)
        .frame(maxWidth: 440)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .shadow(color: .black.opacity(0.35), radius: 24, y: 4)
    }
}

// MARK: - Swipe back with a hidden navigation bar

extension UINavigationController: @retroactive UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        viewControllers.count > 1
    }
}
