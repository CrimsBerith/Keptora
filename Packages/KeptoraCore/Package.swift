// swift-tools-version: 5.9
import PackageDescription
import Foundation

// Apple adapters remain Apple-only. Linux validates the same shared catalogue,
// selection and metadata policy models without replacing Apple APIs with stubs.
#if os(Linux)
let portableSources = [
    "AlertText.swift",
    "AnalysisModels.swift",
    "AppLanguage.swift",
    "AppStorageKeys.swift",
    "BurstSequenceAnalyzer.swift",
    "ExactGrouping.swift",
    "FolderQuarantineExecutor.swift",
    "LaunchArguments.swift",
    "LibraryModels.swift",
    "LibrarySessionInfrastructure.swift",
    "LibraryWorkflow.swift",
    "MediaFingerprintDiskCache.swift",
    "MediaWorkGate.swift",
    "QualityAssessment.swift",
    "SmartLibrarySearchMatcher.swift",
    "StableDigest.swift",
    "SupportedMediaExtensions.swift"
]
let appleSources = (try? FileManager.default.contentsOfDirectory(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Sources/KeptoraCore").path))?.filter { $0.hasSuffix(".swift") && !portableSources.contains($0) } ?? []
let targets: [Target] = [
    .target(name: "KeptoraCore", exclude: appleSources, sources: portableSources, resources: [.process("Resources")]),
    .testTarget(name: "KeptoraCoreTests", dependencies: ["KeptoraCore"], exclude: ["KeptoraCoreTests.swift", "MetadataDoctorTests.swift", "NativeAnalysisBenchmarkTests.swift"], sources: ["LibraryWorkflowTests.swift", "BulkCleanupPolicyTests.swift", "LibrarySessionInfrastructureTests.swift"])
]
#else
let targets: [Target] = [
    .target(
        name: "KeptoraCore",
        resources: [.process("Resources")],
        linkerSettings: [
            .linkedFramework("Photos"), .linkedFramework("ImageIO"),
            .linkedFramework("AVFoundation"), .linkedFramework("Vision")
        ]
    ),
    .testTarget(name: "KeptoraCoreTests", dependencies: ["KeptoraCore"])
]
#endif

let package = Package(
    name: "KeptoraCore",
    defaultLocalization: "en",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "KeptoraCore", targets: ["KeptoraCore"])],
    targets: targets
)
