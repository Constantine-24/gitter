import AppKit
import SwiftUI

/// Two corners linking the native selections that supply the displayed detail.
struct SignatureSelectionCorners: Shape {
    /// Leaves the first glyph clear of the leading corner across both selection states.
    static let contentInset: CGFloat = 9

    func path(in rect: CGRect) -> Path {
        let bounds = rect.insetBy(dx: 2.5, dy: 2.5)
        guard bounds.width > 0, bounds.height > 0 else { return Path() }
        let length = min(7, bounds.width / 2, bounds.height / 2)

        var path = Path()
        path.move(to: CGPoint(x: bounds.minX, y: bounds.minY + length))
        path.addLine(to: CGPoint(x: bounds.minX, y: bounds.minY))
        path.addLine(to: CGPoint(x: bounds.minX + length, y: bounds.minY))
        path.move(to: CGPoint(x: bounds.maxX - length, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.maxY - length))
        return path
    }

    static func color(dark: Bool, increasedContrast: Bool) -> NSColor {
        let rgb = switch (dark, increasedContrast) {
        case (false, false): (40.0, 71.0, 214.0)
        case (true, false): (158.0, 173.0, 255.0)
        case (false, true): (24.0, 53.0, 169.0)
        case (true, true): (197.0, 206.0, 255.0)
        }
        return NSColor(srgbRed: rgb.0 / 255, green: rgb.1 / 255, blue: rgb.2 / 255, alpha: 1)
    }

    static func lineWidth(increasedContrast: Bool) -> CGFloat {
        increasedContrast ? 2 : 1.5
    }
}

private struct SignatureSelection: ViewModifier {
    let isSelected: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if isSelected {
                let corners = SignatureSelectionCorners()
                let increasedContrast = contrast == .increased
                let width = SignatureSelectionCorners.lineWidth(increasedContrast: increasedContrast)
                let color = SignatureSelectionCorners.color(dark: colorScheme == .dark, increasedContrast: increasedContrast)
                // The narrow backing keeps the stroke legible over the system's selection tint.
                corners.stroke(Color(nsColor: .textBackgroundColor), lineWidth: width + 1.5)
                    .overlay { corners.stroke(Color(nsColor: color), lineWidth: width) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    func signatureSelection(_ isSelected: Bool) -> some View {
        modifier(SignatureSelection(isSelected: isSelected))
    }
}
