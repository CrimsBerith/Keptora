import Foundation

extension Bundle {
    public var appVersionString: String {
        safeShortVersion
    }

    public var safeShortVersion: String {
        let ver = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (ver?.isEmpty == false) ? ver! : "0.0.0"
    }

    public var safeBuildVersion: String {
        let build = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (build?.isEmpty == false) ? build! : "0"
    }

    public var displayVersionString: String {
        "\(safeShortVersion) (\(safeBuildVersion))"
    }
}
