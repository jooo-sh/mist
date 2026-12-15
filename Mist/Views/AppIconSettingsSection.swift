import SwiftUI
import UIKit

enum AppIconOption: String, CaseIterable, Identifiable {
    case liquidGlassDark
    case frostedLight
    case oceanGlass
    case adaptive

    var id: String { rawValue }

    /// Value passed to `UIApplication.setAlternateIconName(_:)`. `nil` selects the primary `AppIcon`.
    var alternateIconName: String? {
        switch self {
        case .liquidGlassDark: nil
        case .frostedLight: "AppIconFrostedLight"
        case .oceanGlass: "AppIconOceanGlass"
        case .adaptive: "AppIconAdaptive"
        }
    }

    var title: String {
        switch self {
        case .liquidGlassDark: "Dark Glass"
        case .frostedLight: "Frosted Light"
        case .oceanGlass: "Ocean Glass"
        case .adaptive: "Auto Dark"
        }
    }

    var previewAssetName: String {
        switch self {
        case .liquidGlassDark: "AppIconPreviewDark"
        case .frostedLight: "AppIconPreviewLight"
        case .oceanGlass: "AppIconPreviewOcean"
        case .adaptive: "AppIconPreviewAdaptive"
        }
    }

    static func matching(alternateIconName: String?) -> AppIconOption {
        allCases.first { $0.alternateIconName == alternateIconName } ?? .liquidGlassDark
    }
}

/// Settings section for switching Mist's Home Screen icon via iOS alternate app icons.
struct AppIconSettingsSection: View {
    @State private var selected: AppIconOption = .matching(alternateIconName: UIApplication.shared.alternateIconName)
    @State private var isUpdating = false
    @State private var errorMessage: String?

    var body: some View {
        if UIApplication.shared.supportsAlternateIcons {
            Section {
                HStack(spacing: 10) {
                    ForEach(AppIconOption.allCases) { option in
                        iconCard(for: option)
                    }
                }
                .padding(.vertical, 6)
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            } header: {
                Text("App icon")
            } footer: {
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(Theme.danger)
                } else {
                    Text("Auto Dark follows iOS Home Screen Customize (Light, Dark, and Tinted).")
                }
            }
            .onAppear {
                selected = .matching(alternateIconName: UIApplication.shared.alternateIconName)
            }
        }
    }

    private func iconCard(for option: AppIconOption) -> some View {
        let isSelected = selected == option
        return Button {
            select(option)
        } label: {
            VStack(spacing: 8) {
                Image(option.previewAssetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 60, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(isSelected ? Theme.accent : Color.white.opacity(0.14), lineWidth: isSelected ? 2.5 : 1)
                    )
                    .overlay(alignment: .topTrailing) {
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(Theme.accent, Theme.background)
                                .offset(x: 5, y: -5)
                        }
                    }

                Text(option.title)
                    .font(.caption.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .white : Theme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isUpdating)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ option: AppIconOption) {
        guard option != selected, !isUpdating else { return }
        isUpdating = true
        errorMessage = nil
        Task {
            defer { isUpdating = false }
            do {
                try await UIApplication.shared.setAlternateIconName(option.alternateIconName)
                selected = option
            } catch {
                errorMessage = "Couldn't change icon: \(error.localizedDescription)"
            }
        }
    }
}
