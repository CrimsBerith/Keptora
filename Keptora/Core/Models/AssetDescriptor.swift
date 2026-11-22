import Foundation
import KeptoraCore

public struct AssetID: Hashable, Codable, Sendable, Identifiable {
    public let rawValue: String
    public var id: String { rawValue }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }
}

public struct AssetDescriptor: Hashable, Codable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let byteCount: Int64
    public let creationDate: Date?

    public init(id: String, displayName: String, byteCount: Int64, creationDate: Date?) {
        self.id = id
        self.displayName = displayName
        self.byteCount = byteCount
        self.creationDate = creationDate
    }

    public init(asset: UniversalMediaAsset) {
        self.init(
            id: asset.id,
            displayName: asset.displayName,
            byteCount: asset.byteCount ?? 0,
            creationDate: asset.creationDate
        )
    }
}

