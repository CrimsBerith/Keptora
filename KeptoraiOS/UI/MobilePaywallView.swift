import KeptoraCore
import SwiftUI

struct MobilePaywallView: View {
    @EnvironmentObject private var purchase: MobilePurchaseController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isRedeemingOfferCode = false

    var body: some View {
        NavigationStack {
            ZStack {
                MobileAuroraBackground()
                ScrollView {
                    VStack(spacing: 24) {
                        Image("paywall_hero")
                            .resizable()
                            .aspectRatio(1.5, contentMode: .fit)
                            .frame(maxWidth: 330)
                            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 26, style: .continuous)
                                    .stroke(MobileKeptoraDesign.borderGradient, lineWidth: 1)
                            }
                            .frame(maxWidth: .infinity)
                            .shadow(color: reduceTransparency ? .clear : MobileKeptoraDesign.accentGlow, radius: 20, y: 8)
                            .accessibilityHidden(true)

                        VStack(spacing: 6) {
                            Text("Keptora Pro")
                                .font(.system(.largeTitle, design: .rounded).weight(.bold))
                                .foregroundStyle(MobileKeptoraDesign.accent)

                            Text("One purchase · No subscription")
                                .font(.system(.title3, design: .rounded).weight(.medium))
                                .foregroundStyle(.primary)
                        }

                        VStack(alignment: .leading, spacing: 16) {
                            // What Pro actually unlocks: suggested batch selection beyond the first 100 items.
                            feature("Select suggestions in bulk without the 100-item limit", "infinity", MobileKeptoraDesign.violet)
                            Text("Manual selection, privacy and recovery are available without Pro.")
                                .font(.callout)
                                .foregroundStyle(MobileKeptoraDesign.ink)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .keptoraPanel(tint: MobileKeptoraDesign.violet)

                        VStack(spacing: 14) {
                            if purchase.product == nil && !purchase.isUnlocked {
                                Button(L10n.tr("Retry Loading Product")) {
                                    Task { await purchase.refresh() }
                                }
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .foregroundStyle(MobileKeptoraDesign.accent)
                                .buttonStyle(MobileActionButtonStyle(fillsWidth: true))
                                .disabled(purchase.isWorking)
                                .accessibilityIdentifier("ios.paywall.retry")
                            }

                            Button("Restore Purchases") { Task { await purchase.restore() } }
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .foregroundStyle(MobileKeptoraDesign.accent)
                                .buttonStyle(MobileActionButtonStyle(fillsWidth: true))
                                .disabled(purchase.isWorking)
                                .accessibilityIdentifier("ios.paywall.restorePurchases")

                            Button(L10n.tr("Redeem Pro Code")) {
                                isRedeemingOfferCode = true
                            }
                                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                                .foregroundStyle(MobileKeptoraDesign.accent)
                                .buttonStyle(MobileActionButtonStyle(fillsWidth: true))
                                .disabled(purchase.isWorking)
                                .accessibilityIdentifier("ios.paywall.redeemCode")

                            // Purchase / restore outcomes (cancelled, pending, failed) were previously invisible here.
                            if let status = purchase.statusMessage {
                                Text(status)
                                    .font(.system(.footnote, design: .rounded))
                                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                                    .multilineTextAlignment(.center)
                                    .accessibilityIdentifier("ios.paywall.status")
                            }

                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { legalLinks }
                                VStack(spacing: 8) { legalLinks }
                            }
                            .padding(.top, 4)
                        }
                        .padding(.top, 4)
                    }
                    .padding(22)
                }
            }
            // The purchase button stays on screen at every text size instead of below the fold.
            .safeAreaInset(edge: .bottom) {
                Button {
                    Task { await purchase.purchase() }
                } label: {
                    Group {
                        if purchase.isWorking {
                            ProgressView().tint(.white)
                        } else if purchase.isUnlocked {
                            Text("Purchased")
                        } else if let product = purchase.product {
                            Text(L10n.format("Unlock for %@", product.displayPrice))
                        } else {
                            Text("Product unavailable")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(MobilePrimaryButtonStyle())
                .modifier(MobilePaywallShimmer(isEnabled: !purchase.isUnlocked && !purchase.isWorking && purchase.product != nil))
                .disabled(purchase.product == nil || purchase.isWorking || purchase.isUnlocked)
                .accessibilityIdentifier("ios.paywall.purchase")
                .padding(.horizontal, 22)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .background {
                    if reduceTransparency || MobileDeviceProfile.prefersReducedEffects {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                    } else {
                        Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    }
                }
                .overlay(alignment: .top) { Divider() }
            }
            .navigationTitle("Keptora Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityLabel("Close Keptora Pro screen")
                        .accessibilityIdentifier("ios.paywall.close")
                }
            }
            .interactiveDismissDisabled(purchase.isWorking)
            .offerCodeRedemption(isPresented: $isRedeemingOfferCode) { result in
                Task { await purchase.completeOfferCodeRedemption(result) }
            }
            .onChange(of: purchase.isUnlocked) { _, unlocked in
                if unlocked { dismiss() }
            }
            .onDisappear {
                purchase.clearCancelledStatusIfLocked()
            }
            .task {
                if purchase.product == nil {
                    await purchase.refresh()
                }
            }
        }
    }
    @ViewBuilder private var legalLinks: some View {
        Link(destination: AppStoreConfiguration.privacyPolicyURL) {
            Text("Privacy Policy")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        Link(destination: AppStoreConfiguration.termsOfUseURL) {
            Text("Terms of Use")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    @ScaledMetric(relativeTo: .body) private var featureIconBoxSize: CGFloat = 38

    private func feature(_ title: LocalizedStringKey, _ image: String, _ tint: Color) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(0.14))
                Image(systemName: image)
                    .font(.system(.body, design: .rounded).weight(.semibold))
                    .foregroundStyle(tint)
            }
            .frame(width: featureIconBoxSize, height: featureIconBoxSize)
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(tint.opacity(0.25), lineWidth: 0.8)
            }

            Text(title)
                .font(.system(.body, design: .rounded).weight(.medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct MobilePaywallShimmer: ViewModifier {
    @State private var phase: CGFloat = -1.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isEnabled: Bool

    /// A looping animation keeps the GPU busy; skipped for Reduce Motion and on older iPhones.
    private var animates: Bool { isEnabled && !reduceMotion && !MobileDeviceProfile.prefersReducedEffects }

    func body(content: Content) -> some View {
        content
            .overlay {
                if animates {
                    GeometryReader { geo in
                        LinearGradient(
                            colors: [.clear, Color.white.opacity(0.24), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 90, height: geo.size.height * 2)
                        .rotationEffect(.degrees(25))
                        .position(x: phase * (geo.size.width + 160) - 80, y: geo.size.height / 2)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .onAppear { start() }
            // The product often loads after the sheet appears.
            .onChange(of: animates) { _, _ in start() }
    }

    private func start() {
        guard animates else { phase = -1.0; return }
        phase = -1.0
        withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false).delay(0.6)) {
            phase = 1.6
        }
    }
}
