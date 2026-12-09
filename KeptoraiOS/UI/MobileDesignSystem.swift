import SwiftUI

/// Rendering budget for the current device.
///
/// Blur materials, Liquid Glass and soft shadows are offscreen passes. A13 iPhones (iPhone 11,
/// 11 Pro, SE 2nd generation) and older could not keep up with them while the gallery scrolled
/// or a scan updated the screen, so there the same surfaces are drawn as solid, tinted fills.
/// Low Power Mode gets the same treatment.
enum MobileDeviceProfile {
    static let isLegacyGPU: Bool = {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        // "iPhone12,1" is iPhone 11; the major number is the chip generation (12 = A13).
        guard machine.hasPrefix("iPhone"),
              let major = Int(machine.dropFirst("iPhone".count).prefix(while: { $0.isNumber })) else { return false }
        return major <= 12
    }()

    static var prefersReducedEffects: Bool {
        isLegacyGPU || ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}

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
    // Vivid violet (#6236FF family) instead of the washed-out lavender. Dark text stays ≥4.5:1
    // on the 16 % tinted chips the contrast test checks.
    static let accent   = adaptive(light: (0.353, 0.169, 0.941), dark: (0.68, 0.52, 1.00))
    static let accentFill = Color(red: 0.384, green: 0.212, blue: 1.0)
    static let violet   = adaptive(light: (0.44, 0.14, 0.80), dark: (0.78, 0.55, 1.00))
    static let violetFill = Color(red: 0.58, green: 0.25, blue: 0.94)
    static let cyan     = adaptive(light: (0.00, 0.38, 0.56), dark: (0.36, 0.84, 0.98))
    static let cyanFill = Color(red: 0.02, green: 0.49, blue: 0.67)
    static let coral    = adaptive(light: (0.69, 0.09, 0.20), dark: (1.00, 0.56, 0.64))
    static let coralFill = Color(red: 0.83, green: 0.24, blue: 0.34)
    static let mint     = adaptive(light: (0.00, 0.42, 0.28), dark: (0.30, 0.85, 0.62))
    static let mintFill = Color(red: 0.05, green: 0.50, blue: 0.35)
    static let success  = mint
    /// Favorite hearts sit on dark scrims in both color schemes, so they use the fixed fill.
    static let favorite = coralFill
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
    static let accentGlow       = violetFill.opacity(0.30)

    // MARK: – Gradients
    static let brandGradient = LinearGradient(
        colors: [accentFill, violetFill, coralFill],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Icon tiles and small badges: the brand gradient without the warm end.
    static let iconGradient = LinearGradient(
        colors: [cyanFill, accentFill, violetFill],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    /// Solid card surface used wherever a blur would sit over scrolling content.
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let hairline = Color.primary.opacity(0.08)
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
            accent.opacity(0.015),
            cyan.opacity(0.020),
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
                    glow(MobileKeptoraDesign.violet.opacity(colorScheme == .dark ? 0.10 : 0.05), max(proxy.size.width * 0.95, 340))
                        .offset(x: proxy.size.width * 0.38, y: -proxy.size.height * 0.34)
                    glow(MobileKeptoraDesign.cyan.opacity(colorScheme == .dark ? 0.10 : 0.05), max(proxy.size.width * 0.85, 300))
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
        if MobileDeviceProfile.prefersReducedEffects {
            legacyGlass(content)
        } else if #available(iOS 26.0, *) {
            nativeGlass(content)
        } else {
            legacyGlass(content)
        }
    }

    /// Solid surfaces instead of blur: Reduce Transparency, older iPhones and Low Power Mode.
    private var usesSolidSurface: Bool {
        reduceTransparency || MobileDeviceProfile.prefersReducedEffects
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
    private func nativeGlass<S: InsettableShape>(_ content: Content, in shape: S) -> some View {
        let glass = style.isInteractive ? SwiftUI.Glass.regular.interactive() : SwiftUI.Glass.regular
        let washOpacity: Double = isSelected
            ? (colorScheme == .dark ? 0.22 : 0.14)
            : (style.isProminent ? 0.18 : 0)
        let strokeColor: Color = isSelected
            ? (style.tintColor ?? MobileKeptoraDesign.accent).opacity(0.90)
            : (colorSchemeContrast == .increased
                ? Color.primary.opacity(0.70)
                : (style.tintColor.map { $0.opacity(colorScheme == .dark ? 0.30 : 0.20) }
                    ?? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.09))))

        return content
            .background {
                if let tint = style.tintColor {
                    shape.fill(tint.opacity(washOpacity))
                }
            }
            .glassEffect(glass, in: shape)
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: (isSelected || colorSchemeContrast == .increased) ? 1.5 : 1.0)
                    .allowsHitTesting(false)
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
        } else if MobileDeviceProfile.prefersReducedEffects {
            ZStack {
                shape.fill(MobileKeptoraDesign.surface)
                if let tint = style.tintColor {
                    shape.fill(tint.opacity(isSelected ? 0.18 : (style.isProminent ? 0.16 : 0)))
                } else if isSelected {
                    shape.fill(MobileKeptoraDesign.accent.opacity(0.14))
                }
            }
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
                                tint.opacity(isSelected ? 0.22 : (style.isProminent ? 0.26 : 0.02)),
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
        if usesSolidSurface {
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tint: Color? = nil, shape: GlassShape = .capsule, fillsWidth: Bool = false) {
        self.tint = tint
        self.shape = shape
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        let activeTint = tint ?? MobileKeptoraDesign.accent
        configuration.label
            .font(.system(.subheadline, design: .rounded).weight(.semibold))
            .foregroundStyle(isEnabled ? activeTint : MobileKeptoraDesign.secondaryInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: MobileKeptoraDesign.minimumTouchTarget)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background {
                if isEnabled {
                    // Neutral surface; the colour lives in the label and edge, not a pastel wash.
                    switch shape {
                    case .capsule:
                        Capsule().fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85))
                    case .circle:
                        Circle().fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85))
                    case .rect(let radius):
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(Color(uiColor: .secondarySystemGroupedBackground).opacity(0.85))
                    }
                }
            }
            .glassEffect(.regular.interactive(), in: shape)
            .overlay {
                let borderColor = isEnabled
                    ? activeTint.opacity(colorScheme == .dark ? 0.70 : 0.55)
                    : Color.primary.opacity(0.10)
                switch shape {
                case .capsule:
                    Capsule().strokeBorder(borderColor, lineWidth: 1).allowsHitTesting(false)
                case .circle:
                    Circle().strokeBorder(borderColor, lineWidth: 1).allowsHitTesting(false)
                case .rect(let radius):
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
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
            .frame(minHeight: fillsWidth ? MobileKeptoraDesign.primaryButtonHeight : MobileKeptoraDesign.minimumTouchTarget)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .background {
                prominentBackground(isPressed: configuration.isPressed)
            }
            .overlay {
                if isEnabled {
                    prominentBorder
                }
            }
            .shadow(
                color: (!isEnabled || reduceTransparency || MobileDeviceProfile.prefersReducedEffects) ? .clear : tint.opacity(colorScheme == .dark ? 0.40 : 0.25),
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
        } else if reduceTransparency || MobileDeviceProfile.prefersReducedEffects {
            shape.fill(tint.opacity(isPressed ? 0.88 : 1))
        } else {
            ZStack {
                shape.fill(tint)
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isPressed ? 0.04 : 0.10),
                            Color.black.opacity(0.08)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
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
        tint: Color? = nil,
        isSelected: Bool = false
    ) -> some View {
        var style = GlassStyle.regular
        if let tint { style = style.tint(tint) }
        return modifier(GlassEffectModifier(
            style: style,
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
                            .fill(tint.opacity(configuration.isPressed ? 0.14 : 0.0))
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
                                        tint.opacity(colorScheme == .dark ? 0.75 : 0.60),
                                        tint.opacity(colorScheme == .dark ? 0.45 : 0.35)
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
                    .fill(Color(uiColor: .secondarySystemGroupedBackground))
                    .overlay {
                        if isEnabled && configuration.isPressed {
                            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(0.14))
                        }
                    }
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(
                        reduceTransparency
                            ? AnyShapeStyle(tint.opacity(0.40))
                            : AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        (isEnabled ? tint : Color.primary).opacity(colorScheme == .dark ? 0.75 : 0.60),
                                        (isEnabled ? tint : Color.primary).opacity(colorScheme == .dark ? 0.45 : 0.30)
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
            .shadow(color: (reduceTransparency || MobileDeviceProfile.prefersReducedEffects) ? .clear : tint.opacity(isEnabled ? (configuration.isPressed ? 0.15 : 0.24) : 0), radius: 8, y: 3)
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
