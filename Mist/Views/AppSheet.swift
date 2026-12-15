import SwiftUI

// Full-height sheets that slide up from the bottom on every platform. iPhone uses the system
// sheet; Mac Catalyst only has centered modal dialogs, so it gets an in-window panel instead.

extension View {
    func appSheet<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        fullWidth: Bool = false,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        let themed = { (value: Item) in content(value).kitChrome() }
        #if targetEnvironment(macCatalyst)
        return modifier(BottomPanel(item: item, fullWidth: fullWidth, onDismiss: onDismiss, panel: themed))
        #else
        return sheet(item: item, onDismiss: onDismiss, content: themed)
        #endif
    }

    func appSheet<Content: View>(
        isPresented: Binding<Bool>,
        fullWidth: Bool = false,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        appSheet(item: Binding<PresentedFlag?>(
            get: { isPresented.wrappedValue ? PresentedFlag() : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        ), fullWidth: fullWidth, onDismiss: onDismiss) { _ in content() }
    }
}

extension View {
    /// Mist's controls for everything inside: option sheets and themed switches.
    func kitChrome() -> some View {
        kitSheetHost()
            .toggleStyle(KitToggleStyle())
            .tint(Theme.accent)
    }
}

private struct PresentedFlag: Identifiable { var id: Int { 0 } }

/// Closes the sheet a view sits in: the Mac panel when there is one, otherwise the system sheet.
/// Use it in place of `@Environment(\.dismiss)` in views presented with `appSheet`.
struct SheetDismiss: DynamicProperty {
    @Environment(\.dismiss) private var system
    @Environment(\.sheetClose) private var panel

    @MainActor func callAsFunction() {
        if let panel { panel() } else { system() }
    }
}

extension EnvironmentValues {
    @Entry var sheetClose: (() -> Void)? = nil
}

#if targetEnvironment(macCatalyst)
private struct BottomPanel<Item: Identifiable, Panel: View>: ViewModifier {
    @Binding var item: Item?
    /// Use the whole window width instead of a centered column.
    let fullWidth: Bool
    let onDismiss: (() -> Void)?
    let panel: (Item) -> Panel

    /// Kept through the closing animation after `item` goes nil.
    @State private var shown: Item?
    @State private var visible = false
    @State private var drag: CGFloat = 0

    private static var spring: Animation { .spring(response: 0.38, dampingFraction: 0.9) }

    func body(content: Content) -> some View {
        content
            .overlay {
                GeometryReader { geo in
                    ZStack(alignment: .bottom) {
                        if visible {
                            Color.black.opacity(0.45)
                                .ignoresSafeArea()
                                .onTapGesture { close() }
                                .transition(.opacity)
                        }
                        if visible, let shown {
                            sheet(shown, height: geo.size.height - 12)
                                .transition(.move(edge: .bottom))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                }
            }
            .onChange(of: item?.id, initial: true) { _, _ in sync() }
    }

    private func sheet(_ value: Item, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            grabber
            panel(value)
                .environment(\.sheetClose, close)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: fullWidth ? .infinity : 640)
        .frame(height: max(height, 200))
        .background(Theme.background)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous))
        .overlay(
            UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous)
                .stroke(Theme.hairline)
        )
        .shadow(color: .black.opacity(0.4), radius: 24, y: -4)
        .offset(y: drag)
        .background {
            // Escape closes the panel, like swiping a sheet down.
            Button("Close", action: close).keyboardShortcut(.cancelAction).hidden()
        }
    }

    /// Drag the handle down to dismiss.
    private var grabber: some View {
        Capsule()
            .fill(Theme.secondaryText.opacity(0.5))
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { drag = max(0, $0.translation.height) }
                    .onEnded { v in
                        if v.predictedEndTranslation.height > 160 || v.translation.height > 120 {
                            close()
                        } else {
                            withAnimation(Self.spring) { drag = 0 }
                        }
                    }
            )
    }

    private func close() {
        item = nil
    }

    private func sync() {
        if let item {
            shown = item
            drag = 0
            withAnimation(Self.spring) { visible = true }
        } else if visible {
            withAnimation(Self.spring) {
                visible = false
            } completion: {
                shown = nil
                drag = 0
                onDismiss?()
            }
        }
    }
}
#endif
