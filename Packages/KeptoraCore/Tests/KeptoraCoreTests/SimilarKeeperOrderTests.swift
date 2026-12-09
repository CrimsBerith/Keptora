import Foundation
import XCTest
@testable import KeptoraCore

/// Keeper choice inside similar groups. The quality score is measured on a small preview, so it
/// must not let a downscaled or re-compressed copy displace the full-size original.
final class SimilarKeeperOrderTests: XCTestCase {
    private func photo(_ id: String, _ width: Int, _ height: Int, bytes: Int64 = 1_000, favorite: Bool = false) -> UniversalMediaAsset {
        .init(id: id, sourceID: "fixture", reference: .photoLibrary(localIdentifier: id), displayName: id,
              mediaKind: .image, byteCount: bytes, pixelWidth: width, pixelHeight: height, isFavorite: favorite)
    }
    private func report(_ id: String, score: Float, findings: [QualityAssessment.Finding] = []) -> VisualQualityReport {
        .init(assetID: id, sharpnessScore: score, exposureScore: 100, faceScore: 0, formatBonus: 0, compositeScore: score, badges: [],
              assessment: QualityAssessment(state: .evaluated, findings: findings, detailScore: Double(score), exposureScore: 100))
    }
    private func keeper(_ assets: [UniversalMediaAsset], _ quality: [VisualQualityReport]) -> String? {
        let byID = Dictionary(uniqueKeysWithValues: quality.map { ($0.assetID, $0) })
        return assets.sorted { VisualSimilarityAnalyzer.prefersAsSimilarKeeper($0, $1, quality: byID) }.first?.id
    }

    func testFullSizeOriginalBeatsDownscaledCopyWithSlightlyHigherPreviewScore() {
        let original = photo("original", 4032, 3024, bytes: 3_000_000)
        let resave = photo("resave", 1600, 1200, bytes: 400_000)
        XCTAssertEqual(keeper([resave, original], [report("original", score: 70), report("resave", score: 76)]), "original")
        XCTAssertEqual(keeper([original, resave], [report("original", score: 70), report("resave", score: 76)]), "original")
    }

    func testVisibleProblemOnLargerItemLetsTheCleanSmallerItemWin() {
        let blurry = photo("blurry", 4032, 3024)
        let sharp = photo("sharp", 1600, 1200)
        XCTAssertEqual(keeper([blurry, sharp], [report("blurry", score: 10, findings: [.possibleBlur]), report("sharp", score: 80)]), "sharp")
    }

    func testNearSizesStillUseMeasuredQuality() {
        let a = photo("a", 4032, 3024), b = photo("b", 4000, 3000)
        XCTAssertEqual(keeper([a, b], [report("a", score: 40), report("b", score: 80)]), "b")
    }

    func testUserIntentStillWins() {
        let original = photo("original", 4032, 3024)
        let favorite = photo("favorite", 800, 600, favorite: true)
        XCTAssertEqual(keeper([original, favorite], [report("original", score: 90), report("favorite", score: 20)]), "favorite")
    }

    func testOrderingIsTransitiveAcrossMixedSizesAndScores() {
        let assets = [photo("a", 4000, 2500), photo("b", 3300, 2500), photo("c", 2600, 2000), photo("d", 2200, 1700), photo("e", 1200, 900)]
        let quality = [report("a", score: 40), report("b", score: 50), report("c", score: 60), report("d", score: 70), report("e", score: 90)]
        let byID = Dictionary(uniqueKeysWithValues: quality.map { ($0.assetID, $0) })
        let less = { VisualSimilarityAnalyzer.prefersAsSimilarKeeper($0, $1, quality: byID) }
        for x in assets { for y in assets { for z in assets where less(x, y) && less(y, z) {
            XCTAssertTrue(less(x, z), "\(x.id) < \(y.id) < \(z.id) but not \(x.id) < \(z.id)")
        } } }
        let first = assets.sorted(by: less).map(\.id)
        XCTAssertEqual(assets.reversed().sorted(by: less).map(\.id), first)
    }
}
