import AppKit
import SwiftUI

// MARK: - GlassPaneResizeHandle

/// Leading-edge drag handle for floating trailing side panes, showing a subtle
/// vertical pill indicator only while hovered.
struct GlassPaneResizeHandle: View {
    @Binding var paneWidth: Double
    var onDarkCanvas = false

    @State private var resizeDragStart: Double?
    @State private var isHovered = false

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.clear)
                .frame(width: 8)
                .contentShape(Rectangle())

            Capsule(style: .continuous)
                .fill((self.onDarkCanvas ? Color.white : Color.primary).opacity(self.isHovered ? 0.28 : 0))
                .frame(width: 3, height: 36)
                .padding(.leading, 3)
                .allowsHitTesting(false)
                .animation(.easeInOut(duration: 0.14), value: self.isHovered)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if self.resizeDragStart == nil {
                        self.resizeDragStart = self.paneWidth
                    }
                    let newWidth = (self.resizeDragStart ?? self.paneWidth) - value.translation.width
                    self.paneWidth = max(220, min(600, newWidth))
                }
                .onEnded { _ in self.resizeDragStart = nil }
        )
        .onHover { hovering in
            self.isHovered = hovering
            if hovering {
                NSCursor.resizeLeftRight.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

// MARK: - GlassPaneIconButtonStyle

/// Circular translucent icon button used in floating side-pane headers.
struct GlassPaneIconButtonStyle: ButtonStyle {
    var isActive = false
    var onDarkCanvas = false

    func makeBody(configuration: Configuration) -> some View {
        GlassPaneIconButtonBody(
            configuration: configuration,
            isActive: self.isActive,
            onDarkCanvas: self.onDarkCanvas
        )
    }
}

private struct GlassPaneIconButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isActive: Bool
    let onDarkCanvas: Bool

    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var foregroundColor: Color {
        if self.isActive {
            return .accentColor
        }
        if self.onDarkCanvas {
            return .white
        }
        return self.isHovered ? .primary : .secondary
    }

    private var fillColor: Color {
        if self.isActive {
            return Color.accentColor.opacity(0.18)
        }
        let base: Color = self.onDarkCanvas ? .white : .primary
        if self.isHovered {
            return base.opacity(0.14)
        }
        return self.onDarkCanvas ? base.opacity(0.08) : .clear
    }

    var body: some View {
        self.configuration.label
            .scaledSystemFont(size: 12, weight: .medium)
            .frame(width: 26, height: 26)
            .foregroundStyle(self.foregroundColor)
            .background(Circle().fill(self.fillColor))
            .scaleEffect(!self.reduceMotion && self.configuration.isPressed ? 0.92 : 1.0)
            .contentShape(Circle())
            .onHover { self.isHovered = $0 }
            .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.12), value: self.isHovered)
            .animation(self.reduceMotion ? nil : .easeInOut(duration: 0.08), value: self.configuration.isPressed)
    }
}

// MARK: - GlassPaneHairline

/// Soft inset hairline divider for floating Liquid Glass side panes.
struct GlassPaneHairline: View {
    var body: some View {
        Rectangle()
            .fill(Color.separatorAdaptive.opacity(0.6))
            .frame(height: 1)
            .padding(.horizontal, 12)
    }
}
