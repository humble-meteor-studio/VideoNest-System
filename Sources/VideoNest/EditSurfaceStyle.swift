// Copyright © 2026 Humble Meteor Studio
// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI
import Combine

/// Amber Gold 04-AG. Values already incorporate the chosen 80% strength.
/// Always-dark image surrounds have separate roles from adaptive panels.
enum EditSurfaceStyle {
    private static func rgb(_ value: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
    private static func adaptive(_ dark: Int, _ system: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua, .accessibilityHighContrastDarkAqua,
                                        .accessibilityHighContrastAqua]) == .darkAqua ? rgb(dark) : system
        })
    }

    static let base = adaptive(0x0E1014, .windowBackgroundColor)
    static let toolbar = adaptive(0x212328, .windowBackgroundColor)
    static let panel = adaptive(0x191B20, .controlBackgroundColor)
    static let aboutTitle = adaptive(0xF6F7FA, .labelColor)
    static let aboutMetadata = adaptive(0xB1B5BF, .labelColor)
    static let aboutSubtitle = adaptive(0xD3D5DB, .labelColor)
    static let aboutDisclosure = adaptive(0x26292F, .windowBackgroundColor)
    static let nav = adaptive(0x111317, .windowBackgroundColor)
    static let monitor = Color(nsColor: rgb(0x090A0C))
    static let text = adaptive(0xF0F0EE, .labelColor)
    static let secondary = Color(nsColor: NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
                                            .darkAqua, .aqua]) {
        case .darkAqua: return rgb(0xA5A9B0)
        case .aqua: return rgb(0x54565B)
        default: return .labelColor
        }
    })
    static let icon = adaptive(0xC9CAD0, .labelColor)
    static let inactiveTab = adaptive(0xBCC0C8, .labelColor)
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        switch appearance.bestMatch(from: [.accessibilityHighContrastDarkAqua, .accessibilityHighContrastAqua,
                                            .darkAqua, .aqua]) {
        case .darkAqua: return rgb(0xF8BB3F)
        case .accessibilityHighContrastDarkAqua: return rgb(0xFFE1A0)
        case .accessibilityHighContrastAqua: return rgb(0x472800)
        default: return rgb(0x774500)
        }
    })
    static let overlayAccent = Color(nsColor: rgb(0xF8BB3F))
    static let primaryButton = Color(nsColor: rgb(0xF8B32E))
    static let ink = Color(nsColor: rgb(0x07111C))
    static let playhead = Color(nsColor: rgb(0xFF7356))
    static let videoTrack = Color(nsColor: rgb(0x305676))
    static let audioTrack = Color(nsColor: rgb(0x305D4C))
    static let meter = Color(nsColor: rgb(0x65E4CD))
    static let key = Color(nsColor: rgb(0xFFCD7A))
    static let activeTabFill = 0.12
    static let activeControlFill = 0.19
    static let corner: CGFloat = 6
    static let title = Font.system(size: 14, weight: .semibold)
    static let command = Font.system(size: 13, weight: .medium)
    static let metadata = Font.system(size: 12)
    static let clock = Font.system(size: 12, weight: .medium).monospacedDigit()

    static func time(_ tick: Int64) -> String {
        let ms = tick / (NLETime.scale / 1_000)
        return String(format: "%02lld:%02lld:%02lld.%03lld", ms / 3_600_000, ms / 60_000 % 60,
                      ms / 1_000 % 60, ms % 1_000)
    }
}

/// Player supplies a dark environment. Follow macOS here without changing Player or Review.
struct EditSystemAppearance: ViewModifier {
    @State private var scheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? .dark : .light

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, scheme)
            .onReceive(NSApp.publisher(for: \.effectiveAppearance, options: [.new])) { appearance in
                scheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
            }
    }
}

/// Keep the native Button for keyboard activation, disabled state and accessibility.
struct AmberPrimaryStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.controlSize) private var size
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isFocused) private var focused
    @State private var hovering = false
    var emphasized = true
    var inset = true

    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && emphasized
        let shape = RoundedRectangle(cornerRadius: EditSurfaceStyle.corner)
        let compact = size == .mini || size == .small
        configuration.label
            .foregroundStyle(active ? EditSurfaceStyle.ink : enabled ? EditSurfaceStyle.icon : .secondary)
            .padding(.horizontal, inset ? (compact ? 8 : 11) : 0)
            .padding(.vertical, inset ? (compact ? 3 : 5) : 0)
            .background {
                shape.fill(active ? EditSurfaceStyle.primaryButton : Color.primary.opacity(0.09))
                if enabled && (configuration.isPressed || hovering) {
                    shape.fill(configuration.isPressed ? Color.black.opacity(0.14) : Color.white.opacity(0.10))
                }
            }
            .overlay {
                if focused || contrast == .increased {
                    shape.inset(by: focused ? -3 : 0).stroke(Color.primary, lineWidth: focused ? 2 : 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
    }
}

extension View {
    func amberPrimary(emphasized: Bool = true, inset: Bool = true) -> some View {
        buttonStyle(AmberPrimaryStyle(emphasized: emphasized, inset: inset))
    }
    func amberControl() -> some View { tint(EditSurfaceStyle.accent) }
}

/// The toggle still owns the binding and accessible on/off value.
struct AmberPanelStyle: ToggleStyle {
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let active = enabled && configuration.isOn
        let fill = active ? EditSurfaceStyle.accent.opacity(EditSurfaceStyle.activeControlFill)
                          : Color.primary.opacity(hovered && enabled ? 0.13 : 0.055)
        Button { configuration.isOn.toggle() } label: {
            configuration.label
                .foregroundStyle(active ? EditSurfaceStyle.accent : EditSurfaceStyle.icon)
                .padding(.horizontal, compact ? 6 : 9)
                .frame(minWidth: compact ? 32 : 36, minHeight: 21)
                .background(fill, in: .rect(cornerRadius: 5))
                .overlay {
                    if active { RoundedRectangle(cornerRadius: 5).strokeBorder(EditSurfaceStyle.accent, lineWidth: 1) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}
