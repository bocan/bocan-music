import SwiftUI

// MARK: - SubsonicStatusDot

/// Compact connection-status indicator rendered next to each source-server
/// row in the sidebar. The dot itself is `accessibilityHidden(true)`; the
/// enclosing row carries the spoken label and value (ADR-035 step 17).
struct SubsonicStatusDot: View {
    let state: SubsonicSidebarConnectionState
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    var body: some View {
        Group {
            if case .connecting = self.state {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.6)
                    .frame(width: 8, height: 8)
            } else if self.differentiateWithoutColor {
                // Per-status glyph so colourblind users can tell states apart by
                // shape rather than the green/orange/red hue alone (WCAG 1.4.1).
                Image(systemName: Self.glyph(for: self.state))
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(self.color)
                    .frame(width: 10, height: 10)
            } else {
                Circle()
                    .fill(self.color)
                    .frame(width: 8, height: 8)
            }
        }
        .accessibilityHidden(true)
    }

    /// SF Symbol shown in place of the plain dot when "Differentiate Without
    /// Color" is enabled. `.connecting` is handled separately by the spinner.
    /// Each state maps to a distinct shape so the status is conveyed without
    /// relying on hue.
    static func glyph(for state: SubsonicSidebarConnectionState) -> String {
        switch state {
        case .online:
            "checkmark.circle.fill"

        case .connecting:
            "circle.dotted"

        case .authFailed:
            "lock.fill"

        case .unreachable, .serverError:
            "exclamationmark.triangle.fill"

        case .unknown:
            "questionmark"
        }
    }

    private var color: Color {
        switch self.state {
        case .online:
            .green

        case .connecting:
            .yellow

        case .authFailed:
            .orange

        case .unreachable, .serverError:
            .red

        case .unknown:
            .secondary
        }
    }
}

// MARK: - SourceServerShortcut

/// Binds `\u{2318}\u{21E7}1`–`\u{2318}\u{21E7}9` to the first nine source-server
/// disclosure rows so keyboard users can jump straight to a server. Indices
/// beyond 8 are silently skipped (the spec only reserves nine slots).
struct SourceServerShortcut: ViewModifier {
    let index: Int

    func body(content: Content) -> some View {
        if let key = Self.key(for: self.index) {
            content.keyboardShortcut(key, modifiers: [.command, .shift])
        } else {
            content
        }
    }

    private static func key(for index: Int) -> KeyEquivalent? {
        switch index {
        case 0:
            "1"

        case 1:
            "2"

        case 2:
            "3"

        case 3:
            "4"

        case 4:
            "5"

        case 5:
            "6"

        case 6:
            "7"

        case 7:
            "8"

        case 8:
            "9"

        default:
            nil
        }
    }
}
