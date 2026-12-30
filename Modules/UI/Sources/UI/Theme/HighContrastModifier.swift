import SwiftUI

extension EnvironmentValues {
    /// Snapshot-test override for `colorSchemeContrast == .increased`.
    ///
    /// When `nil` (the default), views fall back to the system
    /// `colorSchemeContrast` environment value.
    @Entry var bocanHighContrast: Bool?

    /// Snapshot-test override for `accessibilityReduceTransparency`.
    ///
    /// When `nil` (the default), views fall back to the system value.
    @Entry var bocanReduceTransparency: Bool?
}

// MARK: - AdaptiveMaterialBackground

/// Applies `.ultraThinMaterial` normally and upgrades to `.regularMaterial`
/// when `colorSchemeContrast == .increased` (i.e. the user has enabled
/// "Increase Contrast" in Accessibility settings) or its test override is set.
/// When `accessibilityReduceTransparency` is on the surface becomes fully
/// opaque (`windowBackgroundColor`) overriding both material variants.
///
/// The more opaque material keeps chrome panels readable for users who need
/// stronger visual contrast between UI surfaces and background content.
private struct AdaptiveMaterialBackground: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.bocanHighContrast) private var overrideHighContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.bocanReduceTransparency) private var overrideReduceTransparency

    private var reduceTransparency: Bool {
        self.overrideReduceTransparency ?? self.systemReduceTransparency
    }

    private var highContrast: Bool {
        self.overrideHighContrast ?? (self.colorSchemeContrast == .increased)
    }

    func body(content: Content) -> some View {
        if self.reduceTransparency {
            content.background(Color(nsColor: .windowBackgroundColor))
        } else if self.highContrast {
            content.background(.regularMaterial)
        } else {
            content.background(.ultraThinMaterial)
        }
    }
}

// MARK: - LiquidGlassSurfaceModifier

/// Applies macOS 26 Liquid Glass (`.glassEffect(.regular, in:)`) with a
/// material fallback on macOS 15, honouring Increase Contrast and Reduce
/// Transparency.
private struct LiquidGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.bocanHighContrast) private var overrideHighContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.bocanReduceTransparency) private var overrideReduceTransparency

    private var reduceTransparency: Bool {
        self.overrideReduceTransparency ?? self.systemReduceTransparency
    }

    private var highContrast: Bool {
        self.overrideHighContrast ?? (self.colorSchemeContrast == .increased)
    }

    func body(content: Content) -> some View {
        if self.reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: self.shape)
                .overlay {
                    self.shape.strokeBorder(Color.separatorAdaptive, lineWidth: self.highContrast ? 1 : 0.5)
                }
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: self.shape)
                .overlay {
                    if self.highContrast {
                        self.shape.strokeBorder(Color.separatorAdaptive, lineWidth: 1)
                    }
                }
        } else {
            content
                .background(self.highContrast ? .regularMaterial : .ultraThinMaterial, in: self.shape)
                .overlay {
                    self.shape.strokeBorder(Color.separatorAdaptive, lineWidth: self.highContrast ? 1 : 0.5)
                }
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        }
    }
}

// MARK: - LiquidGlassHeaderBackgroundModifier

/// Translucent header strip for album, artist, and playlist detail pages with
/// a subtle bottom hairline separator.
private struct LiquidGlassHeaderBackgroundModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.bocanHighContrast) private var overrideHighContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.bocanReduceTransparency) private var overrideReduceTransparency

    private var reduceTransparency: Bool {
        self.overrideReduceTransparency ?? self.systemReduceTransparency
    }

    private var highContrast: Bool {
        self.overrideHighContrast ?? (self.colorSchemeContrast == .increased)
    }

    func body(content: Content) -> some View {
        if self.reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.separatorAdaptive.opacity(self.highContrast ? 0.9 : 0.55))
                        .frame(height: 1)
                }
        } else {
            content
                .background(Color.primary.opacity(self.highContrast ? 0.06 : 0.03))
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.separatorAdaptive.opacity(self.highContrast ? 0.9 : 0.55))
                        .frame(height: 1)
                }
        }
    }
}

// MARK: - LiquidGlassInsetSurfaceModifier

/// Soft translucent inset card/control surface for embedded cards and pickers.
private struct LiquidGlassInsetSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.bocanHighContrast) private var overrideHighContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.bocanReduceTransparency) private var overrideReduceTransparency

    private var reduceTransparency: Bool {
        self.overrideReduceTransparency ?? self.systemReduceTransparency
    }

    private var highContrast: Bool {
        self.overrideHighContrast ?? (self.colorSchemeContrast == .increased)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
        let fill: Color = self.reduceTransparency
            ? Color.bgSecondary
            : Color.primary.opacity(self.highContrast ? 0.09 : 0.055)
        content
            .background(fill, in: shape)
            .overlay {
                shape.strokeBorder(Color.separatorAdaptive, lineWidth: self.highContrast ? 1 : 0.5)
            }
    }
}

// MARK: - LiquidGlassInspectorPanelModifier

/// Floating inspector surface matching the cool translucent tone of the window
/// sidebar and detail headers, rather than the brighter foreground reflection
/// of `.glassEffect(.regular)`.
private struct LiquidGlassInspectorPanelModifier: ViewModifier {
    let cornerRadius: CGFloat

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.bocanHighContrast) private var overrideHighContrast
    @Environment(\.accessibilityReduceTransparency) private var systemReduceTransparency
    @Environment(\.bocanReduceTransparency) private var overrideReduceTransparency

    private var reduceTransparency: Bool {
        self.overrideReduceTransparency ?? self.systemReduceTransparency
    }

    private var highContrast: Bool {
        self.overrideHighContrast ?? (self.colorSchemeContrast == .increased)
    }

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: self.cornerRadius, style: .continuous)
        if self.reduceTransparency {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .overlay {
                    shape.strokeBorder(Color.separatorAdaptive, lineWidth: self.highContrast ? 1 : 0.5)
                }
                .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
        } else {
            content
                .background(self.highContrast ? .regularMaterial : .ultraThinMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(Color.separatorAdaptive, lineWidth: self.highContrast ? 1 : 0.5)
                }
                .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
        }
    }
}

// MARK: - View extension

extension View {
    /// Applies `.ultraThinMaterial` background normally, upgrading to
    /// `.regularMaterial` when "Increase Contrast" is enabled in Accessibility
    /// settings (or the test override is set via `\.bocanHighContrast`), and
    /// switching to a solid `windowBackgroundColor` when "Reduce Transparency"
    /// is on so no translucent surface remains.
    func adaptiveMaterial() -> some View {
        modifier(AdaptiveMaterialBackground())
    }

    /// Styles a floating rounded card with macOS 26 Liquid Glass, falling back
    /// to material on macOS 15 and opaque `windowBackgroundColor` when Reduce
    /// Transparency is enabled.
    func liquidGlassCard(cornerRadius: CGFloat = 16) -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)))
    }

    /// Styles a floating capsule with macOS 26 Liquid Glass, falling back to
    /// material on macOS 15 and opaque `windowBackgroundColor` when Reduce
    /// Transparency is enabled.
    func liquidGlassCapsule() -> some View {
        modifier(LiquidGlassSurfaceModifier(shape: Capsule(style: .continuous)))
    }

    /// Styles a detail-page header band with a translucent tint and subtle
    /// bottom hairline, falling back to `windowBackgroundColor` when Reduce
    /// Transparency is enabled.
    func liquidGlassHeaderBackground() -> some View {
        modifier(LiquidGlassHeaderBackgroundModifier())
    }

    /// Styles an inset card or control surface with a soft translucent fill
    /// and hairline stroke, falling back to `Color.bgSecondary` when Reduce
    /// Transparency is enabled.
    func liquidGlassInsetSurface(cornerRadius: CGFloat = 10) -> some View {
        modifier(LiquidGlassInsetSurfaceModifier(cornerRadius: cornerRadius))
    }

    /// Styles a floating inspector panel with cool translucent vibrancy that
    /// matches the sidebar and album header, falling back to opaque
    /// `windowBackgroundColor` when Reduce Transparency is enabled.
    func liquidGlassInspectorPanel(cornerRadius: CGFloat = 16) -> some View {
        modifier(LiquidGlassInspectorPanelModifier(cornerRadius: cornerRadius))
    }
}
