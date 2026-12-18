import AppKit
import SwiftUI

/// Adaptive visual design tokens for Lumare:
/// - Restrained deep indigo-violet accent
/// - Warm coral-red recording CTA
/// - Crisp light & dark mode surfaces
enum LumareTheme {
    // MARK: - Brand Accents

    static let accentNS = dynamicColor(
        light: NSColor(srgbRed: 0.255, green: 0.220, blue: 0.780, alpha: 1.0), // #4138C7
        dark: NSColor(srgbRed: 0.490, green: 0.475, blue: 0.945, alpha: 1.0)   // #7D79F1
    )

    static let accent = Color(nsColor: accentNS)

    static let accentSoft = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.255, green: 0.220, blue: 0.780, alpha: 0.10),
        dark: NSColor(srgbRed: 0.490, green: 0.475, blue: 0.945, alpha: 0.18)
    ))

    static let accentBorder = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.255, green: 0.220, blue: 0.780, alpha: 0.34),
        dark: NSColor(srgbRed: 0.490, green: 0.475, blue: 0.945, alpha: 0.48)
    ))

    static let coralNS = dynamicColor(
        light: NSColor(srgbRed: 0.894, green: 0.322, blue: 0.275, alpha: 1.0), // #E45246
        dark: NSColor(srgbRed: 0.941, green: 0.388, blue: 0.337, alpha: 1.0)   // #F06356
    )

    static let coral = Color(nsColor: coralNS)

    static let coralPressed = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.784, green: 0.255, blue: 0.212, alpha: 1.0),
        dark: NSColor(srgbRed: 0.847, green: 0.314, blue: 0.267, alpha: 1.0)
    ))

    static let coralSoft = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.894, green: 0.322, blue: 0.275, alpha: 0.11),
        dark: NSColor(srgbRed: 0.941, green: 0.388, blue: 0.337, alpha: 0.18)
    ))

    // MARK: - Adaptive Surfaces & Borders

    static let windowBackground = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.961, green: 0.963, blue: 0.976, alpha: 1.0),
        dark: NSColor(srgbRed: 0.094, green: 0.098, blue: 0.122, alpha: 1.0)
    ))

    static let cardBackground = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.92),
        dark: NSColor(srgbRed: 0.137, green: 0.141, blue: 0.176, alpha: 0.92)
    ))

    static let cardSubtle = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.941, green: 0.945, blue: 0.969, alpha: 0.85),
        dark: NSColor(srgbRed: 0.169, green: 0.176, blue: 0.220, alpha: 0.80)
    ))

    static let dockBackground = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.984, green: 0.985, blue: 0.992, alpha: 0.96),
        dark: NSColor(srgbRed: 0.114, green: 0.118, blue: 0.149, alpha: 0.96)
    ))

    static let hairline = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.14, green: 0.15, blue: 0.25, alpha: 0.09),
        dark: NSColor(srgbRed: 0.85, green: 0.87, blue: 1.0, alpha: 0.10)
    ))

    static let warningTint = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.820, green: 0.518, blue: 0.075, alpha: 1.0),
        dark: NSColor(srgbRed: 0.953, green: 0.690, blue: 0.247, alpha: 1.0)
    ))

    static let successTint = Color(nsColor: dynamicColor(
        light: NSColor(srgbRed: 0.145, green: 0.580, blue: 0.365, alpha: 1.0),
        dark: NSColor(srgbRed: 0.275, green: 0.784, blue: 0.525, alpha: 1.0)
    ))

    // MARK: - Helpers

    private static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? dark : light
        }
    }
}

struct LumareCard<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    init(padding: CGFloat = 14, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LumareTheme.cardBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(LumareTheme.hairline, lineWidth: 1)
            )
    }
}

struct LumareSectionHeader: View {
    let title: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let trailing {
                trailing
            }
        }
    }
}

struct SegmentedPillPicker<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var isDisabled: Bool = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option
                Button {
                    guard !isDisabled else { return }
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? LumareTheme.accent : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .frame(minWidth: 44)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(isSelected ? LumareTheme.accentSoft : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(isSelected ? LumareTheme.accentBorder : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(LumareTheme.cardSubtle)
        )
        .opacity(isDisabled ? 0.6 : 1.0)
    }
}

struct CoralActionButtonStyle: ButtonStyle {
    var isDisabled: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isDisabled
                            ? LumareTheme.coral.opacity(0.36)
                            : (configuration.isPressed ? LumareTheme.coralPressed : LumareTheme.coral)
                    )
            )
            .shadow(
                color: isDisabled ? .clear : LumareTheme.coral.opacity(configuration.isPressed ? 0.14 : 0.28),
                radius: configuration.isPressed ? 4 : 9,
                x: 0,
                y: configuration.isPressed ? 1 : 3
            )
            .scaleEffect(configuration.isPressed && !isDisabled ? 0.99 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct AccentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LumareTheme.accent.opacity(configuration.isPressed ? 0.84 : 1.0))
            )
    }
}

struct SubtleButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(LumareTheme.cardSubtle.opacity(configuration.isPressed ? 0.65 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(LumareTheme.hairline, lineWidth: 1)
            )
    }
}
