import SwiftUI

enum MobileKeptoraDesign {
    // MARK: – Layout Tokens
    static let pagePadding: CGFloat = 18
    static let cardRadius: CGFloat = 22
    static let actionSpacing: CGFloat = 12
    static let stackedActionSpacing: CGFloat = 8
    static let minimumTouchTarget: CGFloat = 44
    static let primaryButtonHeight: CGFloat = 52

    // MARK: – Semantic Palette (Matching macOS Keptora Aurora)
    static let ink = Color(uiColor: .label)
    // Opaque secondary text stays legible on tinted panels as well as plain system surfaces.
    static let secondaryInk = adaptive(light: (0.34, 0.34, 0.38), dark: (0.76, 0.76, 0.80))

    // Keptora aurora spectrum. Cyan and coral maintain 4.5:1 contrast against black and white;
    // filled buttons with white labels use the fixed `…Fill` colors.
    static let accent   = adaptive(light: (0.29, 0.22, 0.86), dark: (0.70, 0.67, 1.00))
    static let accentFill = Color(red: 0.34, green: 0.28, blue: 0.96)
    static let violet   = Color(red: 0.58, green: 0.25, blue: 0.94)
    static let cyan     = Color(red: 0.02, green: 0.49, blue: 0.67)
    static let coral    = Color(red: 0.83, green: 0.24, blue: 0.34)
    static let mint     = adaptive(light: (0.00, 0.42, 0.28), dark: (0.30, 0.85, 0.62))
    static let mintFill = Color(red: 0.05, green: 0.50, blue: 0.35)
    static let success  = mint
    static let amber    = adaptive(light: (0.56, 0.30, 0.00), dark: (1.00, 0.72, 0.30))
    static let warning  = amber
    static let danger   = adaptive(light: (0.70, 0.06, 0.12), dark: (1.00, 0.58, 0.58))
    static let dangerFill = Color(red: 0.75, green: 0.08, blue: 0.14)

    private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: value.0, green: value.1, blue: value.2, alpha: 1)
        })
    }

    // MARK: – Derived Glow & Subtle Accents
    static let accentGlow       = violet.opacity(0.30)

    // MARK: – Gradients
    static let brandGradient = LinearGradient(
        colors: [cyan, accent, violet, coral],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let borderGradient = LinearGradient(
        colors: [
            Color.white.opacity(0.46),
            cyan.opacity(0.32),
            violet.opacity(0.20),
            Color.white.opacity(0.10)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let pageGradient = LinearGradient(
        colors: [
            Color(uiColor: .systemGroupedBackground),
            accent.opacity(0.045),
            cyan.opacity(0.030),
            Color(uiColor: .systemGroupedBackground)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: – Typography Tokens (Rounded Design)
    static let labelFont   = Font.system(.caption2, design: .rounded).weight(.bold)

    // MARK: – Animation Presets
    static let animFast   = Animation.easeOut(duration: 0.16)
}

// MARK: – Ambient Aurora Mesh Background

struct MobileAuroraBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                MobileKeptoraDesign.pageGradient
                if !reduceTransparency {
                    glow(MobileKeptoraDesign.violet.opacity(colorScheme == .dark ? 0.18 : 0.12), max(proxy.size.width * 0.95, 340))
                        .offset(x: proxy.size.width * 0.38, y: -proxy.size.height * 0.34)
                    glow(MobileKeptoraDesign.cyan.opacity(colorScheme == .dark ? 0.15 : 0.09), max(proxy.size.width * 0.85, 300))
                        .offset(x: -proxy.size.width * 0.40, y: proxy.size.height * 0.32)
                    glow(MobileKeptoraDesign.coral.opacity(colorScheme == .dark ? 0.09 : 0.06), max(proxy.size.width * 0.65, 240))
                        .offset(x: proxy.size.width * 0.20, y: proxy.size.height * 0.15)
                }
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// Radial gradient instead of a blurred circle: same look, no offscreen blur pass behind every list.
    private func glow(_ color: Color, _ diameter: CGFloat) -> some View {
        RadialGradient(colors: [color, color.opacity(0)], center: .center, startRadius: 0, endRadius: diameter * 0.8)
            .frame(width: diameter * 1.6, height: diameter * 1.6)
    }
}

// MARK: – Liquid Glass Design System (iOS 26 / Liquid Glass Spec)

enum GlassShape: Sendable, Equatable {
    case capsule
    case circle
    case rect(cornerRadius: CGFloat)
}

struct GlassStyle: Sendable, Equatable {
    var tintColor: Color?
    var isInteractive: Bool = false
    var isProminent: Bool = false

    init(tintColor: Color? = nil, isInteractive: Bool = false, isProminent: Bool = false) {
        self.tintColor = tintColor
        self.isInteractive = isInteractive
        self.isProminent = isProminent
    }

    static var regular: GlassStyle { GlassStyle() }
    static var prominent: GlassStyle { GlassStyle(isProminent: true) }

    func tint(_ color: Color) -> GlassStyle {
        var copy = self
        copy.tintColor = color
        return copy
    }

    func interactive(_ isInteractive: Bool = true) -> GlassStyle {
        var copy = self
        copy.isInteractive = isInteractive
        return copy
    }
}

struct KeptoraGlassEffectContainer<Content: View>: View {
    var spacing: CGFloat
    let content: Content

    init(spacing: CGFloat = 16.0, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            SwiftUI.GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

typealias GlassEffectContainer = KeptoraGlassEffectContainer

struct GlassEffectModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var style: GlassStyle = .regular
    var shape: GlassShape = .capsule
    var isSelected: Bool = false

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            nativeGlass(content)
        } else {
            legacyGlass(content)
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeGlass(_ content: Content) -> some View {
        switch shape {
        case .capsule:
            nativeGlass(content, in: Capsule())
        case .circle:
            nativeGlass(content, in: Circle())
        case .rect(let radius):
            nativeGlass(content, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @available(iOS 26.0, *)
    private func nativeGlass<S: Shape>(_ content: Content, in shape: S) -> some View {
        var glass = SwiftUI.Glass.regular
        if let tint = style.tintColor {
            glass = glass.tint(tint)
        }
        if style.isInteractive {
            glass = glass.interactive()
        }

        return content
            .glassEffect(glass, in: shape)
            .overlay {
                if isSelected || colorSchemeContrast == .increased {
                    let stroke = isSelected
                        ? (style.tintColor ?? MobileKeptoraDesign.accent).opacity(0.9)
                        : Color.primary.opacity(0.7)
                    shape.stroke(stroke, lineWidth: colorSchemeContrast == .increased ? 1.5 : 1.0)
                        .allowsHitTesting(false)
                }
            }
    }

    private func legacyGlass(_ content: Content) -> some View {
        content
            .background {
                glassBackground
            }
            .overlay {
                glassBorder
            }
            .shadow(
                color: shadowColor,
                radius: isSelected ? 16 : (style.isProminent ? 12 : 8),
                x: 0,
                y: isSelected ? 5 : (style.isProminent ? 4 : 2.5)
            )
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.72), value: isSelected)
    }

    @ViewBuilder
    private var glassBackground: some View {
        switch shape {
        case .capsule:
            applyBackground(to: Capsule())
        case .circle:
            applyBackground(to: Circle())
        case .rect(let radius):
            applyBackground(to: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func applyBackground<S: Shape>(to shape: S) -> some View {
        if reduceTransparency {
            shape.fill(isSelected ? (style.tintColor ?? MobileKeptoraDesign.accent).opacity(0.18) : Color(uiColor: .secondarySystemGroupedBackground))
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)

                // Specular Light Diffusion Layer
                shape.fill(
                    LinearGradient(
                        colors: [
                            colorScheme == .dark
                                ? Color.white.opacity(isSelected ? 0.09 : 0.04)
                                : Color.white.opacity(isSelected ? 0.55 : 0.38),
                            colorScheme == .dark
                                ? Color.white.opacity(0.01)
                                : Color.white.opacity(0.12)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                // Fluid Chromatic Tint Layer
                if let tint = style.tintColor {
                    shape.fill(
                        RadialGradient(
                            colors: [
                                tint.opacity(isSelected ? 0.22 : (style.isProminent ? 0.26 : 0.08)),
                                tint.opacity(isSelected ? 0.08 : 0.02)
                            ],
                            center: .topLeading,
                            startRadius: 0,
                            endRadius: 280
                        )
                    )
                } else if isSelected {
                    shape.fill(MobileKeptoraDesign.accent.opacity(0.14))
                }
            }
        }
    }

    @ViewBuilder
    private var glassBorder: some View {
        switch shape {
        case .capsule:
            applyBorder(to: Capsule())
        case .circle:
            applyBorder(to: Circle())
        case .rect(let radius):
            applyBorder(to: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func applyBorder<S: InsettableShape>(to shape: S) -> some View {
        shape.strokeBorder(
            borderShapeStyle,
            lineWidth: colorSchemeContrast == .increased ? 1.5 : (isSelected ? 1.5 : 1.0)
        )
        .allowsHitTesting(false)
    }

    private var borderShapeStyle: AnyShapeStyle {
        if colorSchemeContrast == .increased {
            return AnyShapeStyle(isSelected ? (style.tintColor ?? MobileKeptoraDesign.accent) : Color.primary.opacity(0.7))
        }
        if reduceTransparency {
            if isSelected {
                return AnyShapeStyle(style.tintColor ?? MobileKeptoraDesign.accent)
            }
            return AnyShapeStyle(colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.18))
        }
        return AnyShapeStyle(specularGradient)
    }

    private var specularGradient: LinearGradient {
        if isSelected {
            return LinearGradient(
                colors: [
                    (style.tintColor ?? MobileKeptoraDesign.accent).opacity(0.95),
                    MobileKeptoraDesign.violet.opacity(0.78),
                    (style.tintColor ?? MobileKeptoraDesign.cyan).opacity(0.55)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }

        if colorScheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.32),
                    (style.tintColor ?? MobileKeptoraDesign.cyan).opacity(0.18),
                    Color.white.opacity(0.03),
                    Color.white.opacity(0.09)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.85),
                    (style.tintColor ?? MobileKeptoraDesign.accent).opacity(0.20),
                    Color.white.opacity(0.18),
                    Color.black.opacity(0.03)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    private var shadowColor: Color {
        if reduceTransparency {
            return .clear
        }
        if isSelected {
            return (style.tintColor ?? MobileKeptoraDesign.accent).opacity(colorScheme == .dark ? 0.30 : 0.18)
        }
        if let tint = style.tintColor, style.isProminent {
            return tint.opacity(colorScheme == .dark ? 0.25 : 0.14)
        }
        return Color.black.opacity(colorScheme == .dark ? 0.18 : 0.04)
    }
}

struct GlassButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var shape: GlassShape = .capsule
    var fillsWidth: Bool = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tint: Color? = nil, shape: GlassShape = .capsule, fillsWidth: Bool = false) {
        self.tint = tint
        self.shape = shape
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(isEnabled ? Color.primary : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .glassEffect(
                .regular.tint(tint ?? MobileKeptoraDesign.accent).interactive(),
                in: shape
            )
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1.0)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.975 : 1.0))
            .animation(.spring(response: 0.28, dampingFraction: 0.75), value: configuration.isPressed)
    }
}

struct GlassProminentButtonStyle: ButtonStyle {
    var tint: Color = MobileKeptoraDesign.accentFill
    var shape: GlassShape = .capsule
    var fillsWidth: Bool = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tint: Color = MobileKeptoraDesign.accentFill, shape: GlassShape = .capsule, fillsWidth: Bool = false) {
        self.tint = tint
        self.shape = shape
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded).weight(.semibold))
            .foregroundStyle(isEnabled ? Color.white : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .frame(minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background {
                prominentBackground(isPressed: configuration.isPressed)
            }
            .overlay {
                prominentBorder
            }
            .shadow(
                color: tint.opacity(colorScheme == .dark ? 0.40 : 0.25),
                radius: configuration.isPressed ? 8 : 12,
                y: configuration.isPressed ? 2 : 4
            )
            .opacity(isEnabled && configuration.isPressed ? 0.90 : 1.0)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.975 : 1.0))
            .animation(.spring(response: 0.28, dampingFraction: 0.75), value: configuration.isPressed)
    }

    @ViewBuilder
    private func prominentBackground(isPressed: Bool) -> some View {
        switch shape {
        case .capsule:
            applyProminentBackground(to: Capsule(), isPressed: isPressed)
        case .circle:
            applyProminentBackground(to: Circle(), isPressed: isPressed)
        case .rect(let radius):
            applyProminentBackground(to: RoundedRectangle(cornerRadius: radius, style: .continuous), isPressed: isPressed)
        }
    }

    @ViewBuilder
    private func applyProminentBackground<S: Shape>(to shape: S, isPressed: Bool) -> some View {
        if !isEnabled {
            shape.fill(Color(uiColor: .secondarySystemGroupedBackground))
        } else if reduceTransparency {
            shape.fill(tint)
        } else {
            ZStack {
                shape.fill(.ultraThinMaterial)
                shape.fill(
                    LinearGradient(
                        colors: [
                            tint.opacity(isPressed ? 0.92 : 0.85),
                            tint.opacity(isPressed ? 0.80 : 0.72)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                // Specular sheen
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.35),
                            Color.clear
                        ],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            }
        }
    }

    @ViewBuilder
    private var prominentBorder: some View {
        switch shape {
        case .capsule:
            applyProminentBorder(to: Capsule())
        case .circle:
            applyProminentBorder(to: Circle())
        case .rect(let radius):
            applyProminentBorder(to: RoundedRectangle(cornerRadius: radius, style: .continuous))
        }
    }

    @ViewBuilder
    private func applyProminentBorder<S: InsettableShape>(to shape: S) -> some View {
        shape.strokeBorder(
            LinearGradient(
                colors: [
                    Color.white.opacity(0.60),
                    tint.opacity(0.30),
                    Color.white.opacity(0.10)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            lineWidth: 1.0
        )
        .allowsHitTesting(false)
    }
}

extension ButtonStyle where Self == GlassButtonStyle {
    static var glass: GlassButtonStyle { GlassButtonStyle() }
    static func glass(tint: Color? = nil, shape: GlassShape = .capsule, fillsWidth: Bool = false) -> GlassButtonStyle {
        GlassButtonStyle(tint: tint, shape: shape, fillsWidth: fillsWidth)
    }
}

extension ButtonStyle where Self == GlassProminentButtonStyle {
    static var glassProminent: GlassProminentButtonStyle { GlassProminentButtonStyle() }
    static func glassProminent(tint: Color = MobileKeptoraDesign.accentFill, shape: GlassShape = .capsule, fillsWidth: Bool = false) -> GlassProminentButtonStyle {
        GlassProminentButtonStyle(tint: tint, shape: shape, fillsWidth: fillsWidth)
    }
}

extension View {
    /// Applies Apple's Liquid Glass material effect with blur, specular rim reflection, and interactive response.
    func glassEffect(_ style: GlassStyle = .regular, in shape: GlassShape = .capsule) -> some View {
        modifier(GlassEffectModifier(style: style, shape: shape))
    }

    /// Applies a refined frosted-glass surface with specular rim lighting, ambient shadow, and accessibility fallback.
    func keptoraMobileGlass(
        cornerRadius: CGFloat = MobileKeptoraDesign.cardRadius,
        tint: Color = MobileKeptoraDesign.accent,
        isSelected: Bool = false
    ) -> some View {
        modifier(GlassEffectModifier(
            style: .regular.tint(tint),
            shape: .rect(cornerRadius: cornerRadius),
            isSelected: isSelected
        ))
    }
}

// MARK: – Action Buttons

/// Size the label itself so padding belongs to the interactive area, including in List rows.
struct MobileActionButtonStyle: ButtonStyle {
    var fillsWidth = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let tint = configuration.role == .destructive ? MobileKeptoraDesign.danger : MobileKeptoraDesign.accent
        return configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? tint : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget,
                   maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(tint.opacity(configuration.isPressed ? 0.18 : (isEnabled ? 0.09 : 0.0)))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(
                        reduceTransparency
                            ? AnyShapeStyle(tint.opacity(0.35))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.28 : 0.65),
                                        tint.opacity(0.20)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            ),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .opacity(1)
            .animation(reduceMotion ? nil : MobileKeptoraDesign.animFast, value: configuration.isPressed)
    }
}

/// Refined Frosted-Glass action button for secondary mobile actions.
struct MobileSleekActionButtonStyle: ButtonStyle {
    var fillsWidth = false
    var tint: Color = MobileKeptoraDesign.accent
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? tint : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget,
                   maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isEnabled
                        ? tint.opacity(configuration.isPressed ? 0.18 : 0.09)
                        : Color(uiColor: .secondarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        reduceTransparency
                            ? AnyShapeStyle(tint.opacity(0.40))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(colorScheme == .dark ? 0.32 : 0.70),
                                        tint.opacity(0.22)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            ),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(1)
            .animation(reduceMotion ? nil : MobileKeptoraDesign.animFast, value: configuration.isPressed)
    }
}

struct MobilePrimaryButtonStyle: ButtonStyle {
    var fillsWidth = false
    var tint = MobileKeptoraDesign.accentFill
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.headline, design: .rounded).weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? Color.white : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(minWidth: MobileKeptoraDesign.minimumTouchTarget,
                   maxWidth: fillsWidth ? .infinity : nil,
                   minHeight: MobileKeptoraDesign.primaryButtonHeight)
            .background(
                isEnabled ? tint : Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        reduceTransparency
                            ? AnyShapeStyle(Color.white.opacity(0.60))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.40), Color.white.opacity(0.10)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            ),
                        lineWidth: 1
                    )
            }
            .shadow(color: reduceTransparency ? .clear : tint.opacity(isEnabled ? (configuration.isPressed ? 0.15 : 0.24) : 0), radius: 8, y: 3)
            .scaleEffect(reduceMotion ? 1.0 : (configuration.isPressed ? 0.98 : 1.0))
            .opacity(isEnabled && configuration.isPressed ? 0.92 : 1.0)
            .animation(reduceMotion ? nil : MobileKeptoraDesign.animFast, value: configuration.isPressed)
    }
}

// MARK: – Pill Status Badge

struct MobilePillBadge: View {
    let title: LocalizedStringKey
    let systemImage: String
    let tint: Color

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(.caption2, design: .rounded).weight(.bold))
            Text(title)
                .font(.system(.caption2, design: .rounded).weight(.bold))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(tint.opacity(0.12), in: Capsule())
        .overlay {
            Capsule()
                .stroke(tint.opacity(0.24), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}


// MARK: – Panel Modifier

extension View {
    func keptoraPanel(tint: Color = MobileKeptoraDesign.accent) -> some View {
        padding(18)
            .keptoraMobileGlass(cornerRadius: 22, tint: tint)
    }
}

// MARK: – Glass List/Form Row Background

struct MobileGlassListRow: View {
    var tint: Color? = nil

    var body: some View {
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)
            if let tint {
                tint.opacity(0.06)
            }
        }
    }
}

extension View {
    /// Applies a translucent frosted-glass material to List and Form rows with accessibility fallback.
    func mobileGlassRow(tint: Color? = nil) -> some View {
        listRowBackground(MobileGlassListRow(tint: tint))
    }
}
