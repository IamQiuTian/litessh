import AppKit
import SwiftUI

enum WorkspaceTheme {
    static let chrome = color(0x111B27)
    static let sidebar = color(0x141F2D)
    static let panel = color(0x192737)
    static let field = color(0x0F1925)
    static let divider = color(0x2A394A)
    static let text = color(0xE5EDF4)
    static let secondary = color(0x9CAEBD)
    static let accent = color(0x74DFCB)
    static let progress = color(0x8EC5FF)
    static let warning = color(0xF1C378)
    static let terminal = nativeColor(0x0D1620)

    private static func color(_ rgb: UInt32) -> Color { Color(nsColor: nativeColor(rgb)) }

    private static func nativeColor(_ rgb: UInt32) -> NSColor {
        NSColor(
            srgbRed: CGFloat((rgb >> 16) & 255) / 255,
            green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255,
            alpha: 1
        )
    }
}

struct ShortcutHint: View {
    let keys: String

    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(WorkspaceTheme.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(WorkspaceTheme.field, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(WorkspaceTheme.divider))
            .accessibilityHidden(true)
    }
}

struct IconButton: View {
    let icon: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 27, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(WorkspaceTheme.secondary)
        .help(title)
        .accessibilityLabel(title)
    }
}
