//
//  MobileSwipeCleanView.swift
//  KeptoraiOS
//
//  Card-swipe triage for rapid decluttering.
//  Swipe Left = Remove | Swipe Right = Keep | Swipe Up = Skip
//

import SwiftUI
import KeptoraCore

public struct MobileSwipeCleanView: View {
    @EnvironmentObject private var store: MobileKeptoraStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The deck is fixed when the cover opens. The parent's list is rebuilt during scans and Photos reloads, and
    /// following it would move a different photo under the card the user is swiping.
    @State private var assets: [UniversalMediaAsset]
    var onFinish: (() -> Void)? = nil

    @State private var currentIndex: Int = 0
    /// Drag position lives in its own observable object. Only the card's transform and the
    /// swipe badges read it, so a drag redraws those two views instead of the whole screen
    /// (which also counts the selection) on every frame.
    @State private var drag = SwipeDragModel()
    @State private var isProcessingSwipe: Bool = false
    @State private var swipeAnimationTask: Task<Void, Never>?
    @State private var history: [SwipeHistoryEntry] = []
    @State private var showReviewSheet: Bool = false
    @State private var removalAlert: String?
    /// Set when the library changed during a swipe; the deck is trimmed once that swipe ends.
    @State private var needsCardDrop = false

    private struct SwipeHistoryEntry {
        let index: Int
        let asset: UniversalMediaAsset
        let wasSelected: Bool
        let action: SwipeAction
    }

    private enum SwipeAction {
        case delete
        case keep
        case skip
    }

    private let deckIDs: Set<String>

    public init(assets: [UniversalMediaAsset], onFinish: (() -> Void)? = nil) {
        _assets = State(initialValue: assets)
        self.deckIDs = Set(assets.map(\.id))
        self.onFinish = onFinish
    }

    static func swipeDeckThumbnail(for asset: UniversalMediaAsset) -> MobileAssetThumbnail {
        MobileAssetThumbnail(
            asset: asset,
            pixelSize: 1200,
            contentMode: .fit,
            allowNetwork: false,
            showsRetryButton: false
        )
    }

    private var currentAsset: UniversalMediaAsset? {
        guard assets.indices.contains(currentIndex) else { return nil }
        return assets[currentIndex]
    }

    private var nextAsset: UniversalMediaAsset? {
        let nextIndex = currentIndex + 1
        guard nextIndex >= 0 && nextIndex < assets.count else { return nil }
        return assets[nextIndex]
    }

    private var prefetchedAssets: [UniversalMediaAsset] {
        let firstPrefetchIndex = currentIndex + 2
        return Array(assets.dropFirst(min(firstPrefetchIndex, assets.count)).prefix(2))
    }

    private var selectedInDeckCount: Int {
        store.selectedLibraryIDs.intersection(deckIDs).count
    }

    /// Review & Clean opens the whole selection, so its count covers items chosen outside this deck too.
    private var selectionCount: Int { store.selectedLibraryIDs.count }

    private var selectedBytesInDeck: Int64 {
        let selectedIDs = store.selectedLibraryIDs.intersection(deckIDs)
        guard !selectedIDs.isEmpty else { return 0 }
        return assets.filter { selectedIDs.contains($0.id) }
            .reduce(Int64(0)) { $0 + ($1.byteCount ?? 0) }
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                MobileAuroraBackground().ignoresSafeArea()

                if currentAsset != nil {
                    activeDeckView
                } else if isProcessingSwipe {
                    ProgressView("Reviewing…")
                } else {
                    completedView
                }
            }
            .navigationTitle("Swipe Clean")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(LocalizedStringKey("Done")) {
                        onFinish?()
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                }
                ToolbarItem(placement: .primaryAction) {
                    if selectionCount > 0 {
                        Button {
                            showReviewSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "trash.fill")
                                Text(selectionCount.formatted())
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .foregroundStyle(.white)
                            .background(MobileKeptoraDesign.dangerFill, in: Capsule())
                        }
                    }
                }
            }
            .sheet(isPresented: $showReviewSheet) {
                MobileSelectionReviewSheet()
            }
            .onChange(of: store.selectedTab) { _, tab in
                if tab == .history {
                    showReviewSheet = false
                    dismiss()
                }
            }
            .onChange(of: store.assets) { _, currentAssets in
                let liveIDs = Set(currentAssets.map(\.id))
                history.removeAll { !liveIDs.contains($0.asset.id) }
                dropRemovedCards(keeping: liveIDs)
            }
            .alert("Removal Not Completed", isPresented: Binding(
                get: { removalAlert != nil },
                set: { if !$0 { removalAlert = nil } }
            )) {
                Button("OK") { removalAlert = nil }
            } message: {
                if let removalAlert { Text(removalAlert) }
            }
            .onDisappear {
                swipeAnimationTask?.cancel()
                swipeAnimationTask = nil
                isProcessingSwipe = false
                needsCardDrop = false
                drag.reset()
            }
        }
    }

    @ViewBuilder
    private var activeDeckView: some View {
        VStack(spacing: 12) {
            // Header progress
            HStack {
                let position = currentIndex + 1
                Text(L10n.format("%lld of %lld", min(position, assets.count), assets.count))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)

                Spacer()

                if isProcessingSwipe {
                    ProgressView()
                        .scaleEffect(0.8)
                }

                if selectedInDeckCount > 0 {
                    let markedText = selectedBytesInDeck > 0
                        ? L10n.format("%lld marked · %@", selectedInDeckCount, ByteCountFormatter.string(fromByteCount: selectedBytesInDeck, countStyle: .file))
                        : L10n.format("%lld selected", selectedInDeckCount)
                    Text(markedText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MobileKeptoraDesign.danger)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)

            // Card Stack
            GeometryReader { geo in
                let cardWidth = max(1, min(geo.size.width - 32, 420))
                let cardHeight = max(1, min(geo.size.height - 20, 560))

                ZStack {
                    // Background placeholder card (next card)
                    if let next = nextAsset {
                        cardView(for: next, isCurrent: false)
                            .id(next.id)
                            .frame(width: cardWidth, height: cardHeight)
                            .scaleEffect(0.94)
                            .offset(y: 12)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }

                    // Foreground active card
                    if let current = currentAsset {
                        cardView(for: current, isCurrent: true)
                            .id(current.id)
                            .frame(width: cardWidth, height: cardHeight)
                            .modifier(SwipeDragTransform(drag: drag, reduceMotion: reduceMotion))
                            .gesture(dragGesture(cardWidth: cardWidth))
                            .allowsHitTesting(!isProcessingSwipe)
                            .accessibilityAction(named: Text("Mark for removal")) { swipeAction(.delete) }
                            .accessibilityAction(named: Text("Keep")) { swipeAction(.keep) }
                            .accessibilityAction(named: Text("Skip")) { swipeAction(.skip) }
                    }

                    ForEach(prefetchedAssets) { asset in
                        MobileAssetThumbnail(
                            asset: asset,
                            pixelSize: 1200,
                            contentMode: .fit,
                            allowNetwork: false,
                            showsRetryButton: false
                        )
                        .frame(width: 1, height: 1)
                        .hidden()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            // Swipe decisions only stage a selection. Removal happens after review.
            Text("Swipe left to mark for removal, right to keep")
                .font(.caption)
                .foregroundStyle(MobileKeptoraDesign.secondaryInk)

            // Action Buttons
            actionButtons
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
    }

    private func cardView(for asset: UniversalMediaAsset, isCurrent: Bool) -> some View {
        ZStack(alignment: .bottom) {
            // Card background & photo
            Color(uiColor: .secondarySystemFill)

            Self.swipeDeckThumbnail(for: asset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            // Dim gradient overlay at bottom for readable text
            LinearGradient(
                colors: [.clear, .black.opacity(0.75)],
                startPoint: .center,
                endPoint: .bottom
            )
            .allowsHitTesting(false)

            // Asset info overlay
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(asset.displayName)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        HStack(spacing: 8) {
                            Text(store.sourceLabel(asset))
                            if let date = asset.captureDateDescription {
                                Text("·")
                                Text(date)
                            }
                            if let bytes = asset.byteCount {
                                Text("·")
                                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.85))
                    }

                    Spacer()

                    // Selection badge if previously selected
                    if store.selectedLibraryIDs.contains(asset.id) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title2)
                            .foregroundStyle(MobileKeptoraDesign.danger)
                    }
                }
            }
            .padding(16)

            // Swipe indicator badges
            if isCurrent {
                SwipeIndicators(drag: drag)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
        )
        // A shape shadow behind the card: shadowing the photo itself costs an offscreen pass
        // on every frame of a drag.
        .background {
            if !MobileDeviceProfile.prefersReducedEffects {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color.black.opacity(0.001))
                    .shadow(color: Color.black.opacity(isCurrent ? 0.22 : 0.10), radius: isCurrent ? 16 : 8, x: 0, y: isCurrent ? 8 : 4)
            }
        }
    }

    private func dragGesture(cardWidth: CGFloat) -> some Gesture {
        DragGesture()
            .onChanged { value in
                guard !isProcessingSwipe else { return }
                drag.offset = value.translation
                drag.rotation = Double(value.translation.width / cardWidth) * 16
            }
            .onEnded { value in
                guard !isProcessingSwipe else { return }
                let threshold: CGFloat = 85
                if value.translation.width < -threshold {
                    swipeAction(.delete)
                } else if value.translation.width > threshold {
                    swipeAction(.keep)
                } else if value.translation.height < -100 && abs(value.translation.width) < 60 {
                    swipeAction(.skip)
                } else {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                        drag.reset()
                    }
                }
            }
    }

    private func swipeAction(_ action: SwipeAction) {
        guard !isProcessingSwipe else { return }
        guard let current = currentAsset else { return }
        isProcessingSwipe = true
        let wasSelected = store.selectedLibraryIDs.contains(current.id)

        history.append(SwipeHistoryEntry(index: currentIndex, asset: current, wasSelected: wasSelected, action: action))

        switch action {
        case .delete:
            let impact = UINotificationFeedbackGenerator()
            impact.notificationOccurred(.warning)
            store.errorMessage = nil
            if !wasSelected {
                store.selectLibraryItems([current])
            }
            guard store.selectedLibraryIDs.contains(current.id) else {
                history.removeLast()
                isProcessingSwipe = false
                drag.reset()
                removalAlert = store.errorMessage ?? L10n.tr("This item cannot be selected for removal.")
                store.errorMessage = nil
                return
            }
            withAnimation(.easeOut(duration: 0.22)) {
                drag.offset = CGSize(width: -500, height: 0)
                drag.rotation = -15
            }
            finishSwipeAfterAnimation()

        case .keep:
            let impact = UINotificationFeedbackGenerator()
            impact.notificationOccurred(.success)
            if wasSelected {
                store.replaceLibrarySelection(store.selectedLibraryIDs.subtracting([current.id]))
            }
            animateOut(to: 500)

        case .skip:
            animateOut(to: 0, y: -600)
        }
    }

    private func animateOut(to x: CGFloat, y: CGFloat = 0) {
        withAnimation(.easeOut(duration: 0.22)) {
            drag.offset = CGSize(width: x, height: y)
            if x == 0 { drag.rotation = 0 } else { drag.rotation = x > 0 ? 15 : -15 }
        }
        finishSwipeAfterAnimation()
    }

    private func finishSwipeAfterAnimation() {
        swipeAnimationTask?.cancel()
        swipeAnimationTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(220)) }
            catch { return }
            guard !Task.isCancelled else { return }
            // The next card takes the top position without sliding back from the edge.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { drag.reset() }
            withAnimation(.easeInOut(duration: 0.18)) {
                currentIndex += 1
                isProcessingSwipe = false
            }
            if needsCardDrop {
                needsCardDrop = false
                dropRemovedCards(keeping: Set(store.assets.map(\.id)))
            }
        }
    }

    /// Items that left the library leave the deck; the card in front stays the same one, or the next remaining one.
    private func dropRemovedCards(keeping liveIDs: Set<String>) {
        guard !isProcessingSwipe else { needsCardDrop = true; return }
        let remaining = assets.filter { liveIDs.contains($0.id) }
        guard remaining.count != assets.count else { return }
        let frontID = currentAsset?.id
        let passed = assets.prefix(min(currentIndex, assets.count)).filter { liveIDs.contains($0.id) }.count
        assets = remaining
        currentIndex = frontID.flatMap { id in remaining.firstIndex { $0.id == id } } ?? passed
    }

    private func undoLast() {
        guard !isProcessingSwipe else { return }
        guard let last = history.popLast() else { return }
        currentIndex = assets.firstIndex { $0.id == last.asset.id } ?? last.index
        if last.wasSelected {
            store.selectLibraryItems([last.asset])
        } else if store.selectedLibraryIDs.contains(last.asset.id) {
            store.replaceLibrarySelection(store.selectedLibraryIDs.subtracting([last.asset.id]))
        }
        withAnimation(.spring()) {
            drag.reset()
        }
    }

    private var actionButtons: some View {
        HStack(spacing: 20) {
            // Undo button
            Button {
                undoLast()
            } label: {
                Image(systemName: "arrow.uturn.backward")
                    .font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(history.isEmpty || isProcessingSwipe ? Color.secondary.opacity(0.4) : Color.primary)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(history.isEmpty || isProcessingSwipe)
            .accessibilityLabel("Undo last swipe")

            // Keep button
            Button {
                swipeAction(.keep)
            } label: {
                Image(systemName: "bookmark.fill")
                    .font(.title2.weight(.bold))
                    .frame(width: 58, height: 58)
                    .foregroundStyle(.white)
                    .background(MobileKeptoraDesign.mintFill, in: Circle())
                    .shadow(color: MobileKeptoraDesign.mint.opacity(0.35), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .disabled(isProcessingSwipe)
            .accessibilityLabel("Keep photo")

            // Skip button
            Button {
                swipeAction(.skip)
            } label: {
                Image(systemName: "forward.fill")
                    .font(.title3.weight(.semibold))
                    .frame(width: 48, height: 48)
                    .foregroundStyle(Color.secondary)
                    .background(.ultraThinMaterial, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(isProcessingSwipe)
            .accessibilityLabel("Skip photo")

            // Delete button
            Button {
                swipeAction(.delete)
            } label: {
                Image(systemName: "trash.fill")
                    .font(.title2.weight(.bold))
                    .frame(width: 58, height: 58)
                    .foregroundStyle(.white)
                    .background(MobileKeptoraDesign.dangerFill, in: Circle())
                    .shadow(color: MobileKeptoraDesign.danger.opacity(0.35), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
            .disabled(isProcessingSwipe)
            .accessibilityLabel("Mark for removal")
        }
    }

    @ViewBuilder
    private var completedView: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 64))
                .foregroundStyle(MobileKeptoraDesign.accent)

            Text("Deck Reviewed!")
                .font(.title2.bold())

            if selectedInDeckCount > 0 {
                VStack(spacing: 6) {
                    Text(L10n.format("You marked %lld items for deletion.", selectedInDeckCount))
                        .font(.headline)
                        .foregroundStyle(MobileKeptoraDesign.danger)

                    Text(ByteCountFormatter.string(fromByteCount: selectedBytesInDeck, countStyle: .file) + " " + L10n.tr("selected"))
                        .font(.subheadline)
                        .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                }
                .padding(16)
                .keptoraMobileGlass(cornerRadius: 16, tint: MobileKeptoraDesign.danger)
                .padding(.horizontal, 24)
            } else {
                Text("All items in this set kept safe in your library.")
                    .font(.subheadline)
                    .foregroundStyle(MobileKeptoraDesign.secondaryInk)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }

            if selectionCount > 0 {
                Button {
                    showReviewSheet = true
                } label: {
                    Text(L10n.format("Review & Clean (%lld)", selectionCount))
                }
                .buttonStyle(MobilePrimaryButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.dangerFill))
                .padding(.horizontal, 24)
            }

            Button(LocalizedStringKey("Back to Gallery")) {
                onFinish?()
                dismiss()
            }
            .buttonStyle(MobileSleekActionButtonStyle(fillsWidth: true, tint: MobileKeptoraDesign.accent))
            .padding(.horizontal, 24)

            Spacer()
        }
    }
}

/// Offset and tilt of the top card. Reading the drag here keeps per-frame updates local.
private struct SwipeDragTransform: ViewModifier {
    let drag: SwipeDragModel
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .offset(drag.offset)
            .rotationEffect(.degrees(reduceMotion ? 0 : drag.rotation))
    }
}

@Observable
final class SwipeDragModel {
    var offset: CGSize = .zero
    var rotation: Double = 0

    func reset() {
        offset = .zero
        rotation = 0
    }
}

private struct SwipeIndicators: View {
    let drag: SwipeDragModel

    var body: some View {
        let dragOffset = drag.offset
        ZStack {
            // Delete badge (Dragging Left)
            if dragOffset.width < -30 {
                VStack {
                    HStack {
                        Spacer()
                        Label("DELETE", systemImage: "trash.fill")
                            .font(.headline.weight(.black))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(.white)
                            .background(MobileKeptoraDesign.dangerFill, in: RoundedRectangle(cornerRadius: 12))
                            .opacity(min(Double(-dragOffset.width - 30) / 60.0, 1.0))
                            .rotationEffect(.degrees(12))
                            .padding(20)
                    }
                    Spacer()
                }
            }

            // Keep badge (Dragging Right)
            if dragOffset.width > 30 {
                VStack {
                    HStack {
                        Label("KEEP", systemImage: "bookmark.fill")
                            .font(.headline.weight(.black))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .foregroundStyle(.white)
                            .background(MobileKeptoraDesign.mintFill, in: RoundedRectangle(cornerRadius: 12))
                            .opacity(min(Double(dragOffset.width - 30) / 60.0, 1.0))
                            .rotationEffect(.degrees(-12))
                            .padding(20)
                        Spacer()
                    }
                    Spacer()
                }
            }

            // Skip badge (Dragging Up)
            if dragOffset.height < -40 && abs(dragOffset.width) < 50 {
                VStack {
                    Label("SKIP", systemImage: "forward.fill")
                        .font(.headline.weight(.black))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .foregroundStyle(.white)
                        .background(Color.secondary.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                        .opacity(min(Double(-dragOffset.height - 40) / 60.0, 1.0))
                        .padding(.top, 24)
                    Spacer()
                }
            }
        }
    }
}
