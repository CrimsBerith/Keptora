import Foundation

/// Fast, on-device smart search engine matching media assets by:
/// - Filename & display name
/// - Album memberships
/// - Folder / directory paths
/// - Camera & lens equipment
/// - Date expressions (Years e.g. "2024", Months in TR & EN e.g. "Kasım", "November", seasons e.g. "Yaz", "Kış")
/// - Media flags ("favorite" / "favori", "video", "screenshot" / "ekran görüntüsü", "live", "burst")
/// - Smart trip & travel recognition ("gezi", "tatil", "travel", "trip", "vacation", GPS locations)
/// - Semantic concepts (nature/manzara, animals/kedi/köpek, food/yemek, architecture/şehir, documents/belge)
/// - Classification tags from on-device Vision analysis
public struct SmartLibrarySearchMatcher: Sendable {

    private static let monthDictionary: [Int: [String]] = [
        1: ["ocak", "january", "jan"],
        2: ["subat", "february", "feb"],
        3: ["mart", "march", "mar"],
        4: ["nisan", "april", "apr"],
        5: ["mayis", "may"],
        6: ["haziran", "june", "jun"],
        7: ["temmuz", "july", "jul"],
        8: ["agustos", "august", "aug"],
        9: ["eylul", "september", "sep"],
        10: ["ekim", "october", "oct"],
        11: ["kasim", "november", "nov"],
        12: ["aralik", "december", "dec"]
    ]

    private static let seasonMonths: [String: Set<Int>] = [
        "yaz": [6, 7, 8],
        "summer": [6, 7, 8],
        "sonbahar": [9, 10, 11],
        "autumn": [9, 10, 11],
        "fall": [9, 10, 11],
        "guz": [9, 10, 11],
        "kis": [12, 1, 2],
        "winter": [12, 1, 2],
        "ilkbahar": [3, 4, 5],
        "spring": [3, 4, 5],
        "bahar": [3, 4, 5]
    ]

    private static let travelKeywords: Set<String> = [
        "gezi", "tatil", "seyahat", "yolculuk", "tur", "travel", "trip",
        "vacation", "holiday", "tour", "voyage", "journey",
        "gezisi", "tatili", "geziler", "turlar", "rota"
    ]

    private static let travelContextKeywords: Set<String> = travelKeywords.union([
        "kamping", "summer", "yaz", "otel", "hotel", "resort", "plaj", "beach", "sahil", "havalimani", "airport"
    ])

    public struct DestinationArea: Sendable {
        public let name: String
        public let minLat: Double
        public let maxLat: Double
        public let minLon: Double
        public let maxLon: Double
        public let keywords: [String]
        public let isTravelDestination: Bool

        public func contains(lat: Double, lon: Double) -> Bool {
            lat >= minLat && lat <= maxLat && lon >= minLon && lon <= maxLon
        }
    }

    private static let destinationAreas: [DestinationArea] = [
        // Mediterranean & Aegean Travel
        DestinationArea(
            name: "Antalya Coast",
            minLat: 36.10, maxLat: 37.30, minLon: 29.10, maxLon: 32.60,
            keywords: ["antalya", "alanya", "kemer", "kas", "kalkan", "side", "manavgat", "cirali", "olympos", "akdeniz", "tatil", "gezi", "plaj", "beach", "sea", "deniz"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Muğla Coast",
            minLat: 36.50, maxLat: 37.45, minLon: 27.20, maxLon: 29.35,
            keywords: ["bodrum", "marmaris", "fethiye", "mugla", "oludeniz", "datca", "gocek", "akyaka", "dalyan", "tatil", "gezi", "ege", "plaj", "beach", "sea", "deniz"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "İzmir & Çeşme",
            minLat: 38.10, maxLat: 38.80, minLon: 26.20, maxLon: 27.40,
            keywords: ["izmir", "cesme", "alacati", "urla", "foca", "dikili", "tatil", "gezi", "plaj", "ege"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Kapadokya",
            minLat: 38.45, maxLat: 38.85, minLon: 34.60, maxLon: 35.15,
            keywords: ["kapadokya", "cappadocia", "nevsehir", "goreme", "urgup", "uchisar", "avanos", "balon", "tatil", "gezi"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Karadeniz",
            minLat: 40.70, maxLat: 41.40, minLon: 39.40, maxLon: 41.70,
            keywords: ["trabzon", "rize", "karadeniz", "ayder", "uzungol", "artvin", "yayla", "doga", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Bursa & Uludağ",
            minLat: 40.05, maxLat: 40.35, minLon: 28.90, maxLon: 29.35,
            keywords: ["bursa", "uludag", "kayak", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Çanakkale & Adalar",
            minLat: 39.75, maxLat: 40.40, minLon: 25.60, maxLon: 26.85,
            keywords: ["canakkale", "bozcaada", "gokceada", "assos", "tatil", "gezi"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Ayvalık & Cunda",
            minLat: 39.20, maxLat: 39.70, minLon: 26.50, maxLon: 27.10,
            keywords: ["ayvalik", "cunda", "balikesir", "tatil", "gezi", "ege", "plaj"],
            isTravelDestination: true
        ),
        // Major Turkish Metropolises
        DestinationArea(
            name: "İstanbul",
            minLat: 40.80, maxLat: 41.35, minLon: 28.50, maxLon: 29.50,
            keywords: ["istanbul", "bogaz", "kadikoy", "besiktas", "uskudar", "sultanahmet", "taksim", "adalar", "eminonu"],
            isTravelDestination: false
        ),
        DestinationArea(
            name: "Ankara",
            minLat: 39.80, maxLat: 40.10, minLon: 32.60, maxLon: 33.10,
            keywords: ["ankara", "anitkabir", "baskent", "cankaya", "kizilay"],
            isTravelDestination: false
        ),
        // International Travel Hubs
        DestinationArea(
            name: "Rome",
            minLat: 41.75, maxLat: 42.05, minLon: 12.35, maxLon: 12.65,
            keywords: ["roma", "rome", "italya", "italy", "koloseum", "colosseum", "vatikan", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Florence",
            minLat: 43.70, maxLat: 43.85, minLon: 11.20, maxLon: 11.35,
            keywords: ["florence", "floransa", "toskana", "tuscany", "italya", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Venice",
            minLat: 45.40, maxLat: 45.48, minLon: 12.30, maxLon: 12.40,
            keywords: ["venice", "venedik", "italya", "gondol", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Milan",
            minLat: 45.40, maxLat: 45.55, minLon: 9.10, maxLon: 9.30,
            keywords: ["milan", "milano", "italya", "duomo", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Paris",
            minLat: 48.80, maxLat: 48.92, minLon: 2.20, maxLon: 2.45,
            keywords: ["paris", "eyfel", "eiffel", "fransa", "france", "louvre", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "French Riviera",
            minLat: 43.50, maxLat: 43.80, minLon: 6.90, maxLon: 7.50,
            keywords: ["nice", "cannes", "monaco", "fransa", "tatil", "gezi", "sahil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "London",
            minLat: 51.40, maxLat: 51.65, minLon: -0.30, maxLon: 0.15,
            keywords: ["londra", "london", "ingiltere", "uk", "britanya", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Barcelona",
            minLat: 41.30, maxLat: 41.48, minLon: 2.05, maxLon: 2.25,
            keywords: ["barcelona", "ispanya", "spain", "barselona", "sagrada", "tatil", "gezi"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Madrid",
            minLat: 40.35, maxLat: 40.50, minLon: -3.80, maxLon: -3.60,
            keywords: ["madrid", "ispanya", "spain", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Amsterdam",
            minLat: 52.30, maxLat: 52.45, minLon: 4.80, maxLon: 5.00,
            keywords: ["amsterdam", "hollanda", "netherlands", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Berlin",
            minLat: 52.40, maxLat: 52.60, minLon: 13.20, maxLon: 13.60,
            keywords: ["berlin", "almanya", "germany", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Vienna",
            minLat: 48.12, maxLat: 48.30, minLon: 16.25, maxLon: 16.50,
            keywords: ["viyana", "vienna", "avusturya", "austria", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Prague",
            minLat: 50.00, maxLat: 50.15, minLon: 14.30, maxLon: 14.55,
            keywords: ["prag", "prague", "cekya", "czech", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Athens",
            minLat: 37.90, maxLat: 38.05, minLon: 23.65, maxLon: 23.85,
            keywords: ["atina", "athens", "yunanistan", "greece", "akropolis", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Greek Islands",
            minLat: 35.00, maxLat: 38.00, minLon: 23.50, maxLon: 28.50,
            keywords: ["yunanistan", "adalar", "santorini", "mikonos", "mykonos", "rodos", "girit", "crete", "tatil", "gezi", "plaj"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Dubai",
            minLat: 24.95, maxLat: 25.35, minLon: 55.05, maxLon: 55.45,
            keywords: ["dubai", "bae", "uae", "burj", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "New York",
            minLat: 40.55, maxLat: 40.90, minLon: -74.10, maxLon: -73.80,
            keywords: ["new york", "nyc", "manhattan", "abd", "usa", "gezi", "tatil"],
            isTravelDestination: true
        ),
        DestinationArea(
            name: "Tokyo",
            minLat: 35.50, maxLat: 35.80, minLon: 139.55, maxLon: 139.90,
            keywords: ["tokyo", "japonya", "japan", "gezi", "tatil"],
            isTravelDestination: true
        )
    ]

    private static let popularTravelDestinations: Set<String> = [
        "roma", "rome", "paris", "antalya", "bodrum", "izmir", "istanbul",
        "kapadokya", "cappadocia", "mugla", "fethiye", "cesme", "marmaris",
        "londra", "london", "berlin", "amsterdam", "barcelona", "madrid",
        "tokyo", "new york", "dubai", "venice", "venedik", "milano", "milan",
        "florence", "floransa", "vienna", "viyana", "prag", "prague", "atina", "athens"
    ]

    private static let travelVisionTags: Set<String> = [
        "travel", "vacation", "tourism", "outdoor", "nature", "beach", "mountain",
        "landscape", "monument", "flight", "airplane", "luggage", "hotel",
        "resort", "scenic", "sightseeing", "tourist", "ocean", "sea"
    ]

    private static let natureKeywords: Set<String> = [
        "manzara", "doga", "nature", "landscape", "deniz", "plaj", "beach",
        "dag", "mountain", "orman", "forest", "gol", "lake", "gokyuzu", "sky",
        "gun batimi", "sunset", "sunrise", "gun dogumu"
    ]

    private static let natureVisionTags: Set<String> = [
        "nature", "landscape", "beach", "mountain", "sea", "ocean", "lake", "sky", "forest", "sunset", "tree", "plant"
    ]

    private static let petKeywords: Set<String> = [
        "kedi", "kopek", "hayvan", "cat", "dog", "pet", "animal", "kus", "bird", "yavru", "puppy", "kitten"
    ]

    private static let petVisionTags: Set<String> = [
        "cat", "dog", "pet", "animal", "bird", "wildlife", "mammal"
    ]

    private static let foodKeywords: Set<String> = [
        "yemek", "tatli", "kahvalti", "restoran", "restaurant", "food", "drink",
        "cafe", "kafe", "kahve", "coffee", "tatlilar", "aksam yemegi", "ogle yemegi"
    ]

    private static let foodVisionTags: Set<String> = [
        "food", "drink", "meal", "dessert", "restaurant", "beverage", "dish"
    ]

    private static let cityKeywords: Set<String> = [
        "sehir", "bina", "mimari", "city", "building", "architecture",
        "sokak", "street", "kopru", "bridge", "kule", "tower", "cadde"
    ]

    private static let cityVisionTags: Set<String> = [
        "city", "building", "architecture", "street", "bridge", "tower", "urban"
    ]

    private static let docKeywords: Set<String> = [
        "belge", "evrak", "fis", "fatura", "makbuz", "document", "receipt", "invoice", "paper", "yazi", "dekont"
    ]

    private static let docVisionTags: Set<String> = [
        "document", "receipt", "paper", "text"
    ]

    /// Normalizes Turkish characters and uppercase letters to ASCII lowercase for reliable comparison.
    public static func normalize(_ text: String) -> String {
        normalizeTurkishAware(text)
    }

    private static let turkishLocale = Locale(identifier: "tr_TR")

    /// Turkish-locale aware character normalization and case folding (NFC + NFD safe).
    public static func normalizeTurkishAware(_ text: String) -> String {
        let mapped = String(text.precomposedStringWithCanonicalMapping.map { turkishFoldMap[$0] ?? $0 })
        return mapped
            .lowercased(with: turkishLocale)
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: turkishLocale)
            .replacingOccurrences(of: "\u{0307}", with: "")
    }

    /// Single-character Turkish fold pairs, applied before locale-aware lowercasing so that
    /// dotted/dotless I behave like the rest of the Turkish alphabet regardless of host locale.
    private static let turkishFoldMap: [Character: Character] = [
        "İ": "i", "I": "i", "ı": "i",
        "Ğ": "g", "ğ": "g",
        "Ü": "u", "ü": "u",
        "Ş": "s", "ş": "s",
        "Ö": "o", "ö": "o",
        "Ç": "c", "ç": "c"
    ]

    /// Tokenizes query into distinct search terms.
    public static func tokenize(_ query: String) -> [String] {
        let normalized = normalize(query)
        return normalized.split { $0.isWhitespace || $0 == "," || $0 == "." || $0 == "-" || $0 == "/" }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    /// A token of three letters or fewer must equal a whole word; a longer one may sit inside a word.
    private static func containsSearchToken(_ field: NormalizedField, token: String) -> Bool {
        guard token.count < 3 else { return field.text.contains(token) }
        return field.words.contains(token)
    }

    private static func matchesKeyword(_ token: String, _ keyword: String) -> Bool {
        if token == keyword { return true }
        guard token.count >= 4, keyword.count >= 4 else { return false }
        return keyword.hasPrefix(token) || token.hasPrefix(keyword)
    }

    /// Turkish locative and ablative endings ("Kasımda", "Mart'tan", "Ekimdeki").
    /// The genitive ("Nisan'ın") and longer words such as names ("Nisanur") are not months.
    private static let monthSuffixes = ["daki", "deki", "taki", "teki", "dan", "den", "tan", "ten", "da", "de", "ta", "te"]

    /// A month name, its start (four letters or more), or the name with a Turkish case ending.
    private static func matchesMonth(_ token: String, _ keyword: String) -> Bool {
        if token == keyword { return true }
        if token.count >= 4, keyword.hasPrefix(token) { return true }
        guard keyword.count >= 4, token.hasPrefix(keyword) else { return false }
        var rest = token.dropFirst(keyword.count)
        if rest.first == "'" || rest.first == "\u{2019}" { rest = rest.dropFirst() }
        return monthSuffixes.contains(String(rest))
    }

    private static func isMonthToken(_ token: String) -> Bool {
        monthDictionary.values.contains { names in names.contains { matchesMonth(token, $0) } }
    }

    /// A keyword appears as a word of the text: equal to it, or (for four letters or more)
    /// at the start of a word. Several-word keywords match the spaced text.
    private static func containsKeyword(_ field: NormalizedField, _ keyword: String) -> Bool {
        if keyword.contains(" ") { return (" " + field.words.joined(separator: " ") + " ").contains(" " + keyword + " ") }
        return field.words.contains { $0 == keyword || (keyword.count >= 4 && $0.hasPrefix(keyword)) }
    }

    /// Text normalized once per asset, so each token does not fold the same strings again.
    struct NormalizedField {
        let text: String
        let words: [String]
        init(_ raw: String) {
            text = SmartLibrarySearchMatcher.normalize(raw)
            words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
    }

    struct AssetFields {
        let name: NormalizedField
        let albums: [NormalizedField]
        let path: NormalizedField?
        let camera: NormalizedField?
        let dateText: NormalizedField?
        let tags: [NormalizedField]

        init(asset: UniversalMediaAsset, tags: [String], sourceRoot: URL?) {
            name = NormalizedField(asset.displayName)
            albums = (asset.context?.albums ?? []).map { NormalizedField($0.title) }
            if case .file(let url) = asset.reference {
                path = NormalizedField(SmartLibrarySearchMatcher.searchablePath(of: url, sourceRoot: sourceRoot))
            } else {
                path = nil
            }
            camera = asset.context?.camera.map(NormalizedField.init)
            dateText = asset.context?.captureDateText.map(NormalizedField.init)
            self.tags = tags.map(NormalizedField.init)
        }
    }

    /// Only the part of a file's path the person chose: the folders below the source root.
    /// Without a root, the folder path minus the home folder, the volume and the standard
    /// system and user folders. Those would otherwise match every file ("users", the account
    /// name, "pictures").
    static func searchablePath(of url: URL, sourceRoot: URL?) -> String {
        let file = url.standardizedFileURL
        let folder = file.deletingLastPathComponent()
        if let sourceRoot {
            let root = sourceRoot.standardizedFileURL.path
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if folder.path.hasPrefix(prefix) {
                return String(folder.path.dropFirst(prefix.count))
            }
            if folder.path == root { return "" }
        }
        var path = folder.path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        if home.count > 1, path == home || path.hasPrefix(home + "/") {
            path = String(path.dropFirst(home.count))
        }
        var components = path.split(separator: "/").map(String.init)
        if components.first == "Volumes" || components.first == "Users" || components.first == "home" {
            // The volume or account name says nothing about the photo.
            components.removeFirst(min(2, components.count))
        }
        return components.filter { !ignoredPathComponents.contains($0.lowercased()) }.joined(separator: "/")
    }

    /// Folder names every file below them would share.
    private static let ignoredPathComponents: Set<String> = [
        "private", "var", "mobile", "tmp", "library", "containers", "data", "documents", "desktop",
        "downloads", "pictures", "movies", "music", "mobile documents", "com~apple~clouddocs",
        "cloudstorage", "file provider storage", "photos library.photoslibrary"
    ]

    /// A query split and normalized once. Build it outside a loop over many assets.
    public struct PreparedQuery: Sendable {
        let isEmpty: Bool
        let special: Special?
        let tokens: [String]
        let hasMonthToken: Bool

        enum Special: Sendable { case screenshot, livePhoto }

        public init(_ query: String) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedQuery = SmartLibrarySearchMatcher.normalize(trimmed)
            if normalizedQuery == "ekran goruntusu" || normalizedQuery == "ekran resmi" {
                special = .screenshot
            } else if normalizedQuery == "live photo" || normalizedQuery == "canli fotograf" {
                special = .livePhoto
            } else {
                special = nil
            }
            tokens = trimmed.isEmpty ? [] : SmartLibrarySearchMatcher.tokenize(trimmed)
            isEmpty = trimmed.isEmpty || (special == nil && tokens.isEmpty)
            hasMonthToken = tokens.contains(where: SmartLibrarySearchMatcher.isMonthToken)
        }

        /// - Parameter sourceRoot: the folder source's root, so only folders below it are searched.
        public func matches(_ asset: UniversalMediaAsset, tags: [String] = [], sourceRoot: URL? = nil) -> Bool {
            if isEmpty { return true }
            switch special {
            case .screenshot: return asset.context?.isScreenshot == true
            case .livePhoto: return asset.context?.isLivePhoto == true
            case nil: break
            }
            let fields = AssetFields(asset: asset, tags: tags, sourceRoot: sourceRoot)
            // All tokens must match (AND logic)
            for token in tokens where !SmartLibrarySearchMatcher.tokenMatches(token: token, asset: asset, fields: fields, tags: tags, query: self) {
                return false
            }
            return true
        }
    }

    /// Evaluates whether an asset matches the given search query.
    /// For many assets, build one `PreparedQuery` and call its `matches` instead.
    public static func matches(asset: UniversalMediaAsset, query: String, tags: [String] = [], sourceRoot: URL? = nil) -> Bool {
        PreparedQueryMemo.shared.prepared(query).matches(asset, tags: tags, sourceRoot: sourceRoot)
    }

    private static func tokenMatches(token: String, asset: UniversalMediaAsset, fields: AssetFields, tags: [String], query: PreparedQuery) -> Bool {
        // 1. Direct Display Name Match
        if containsSearchToken(fields.name, token: token) {
            return true
        }

        // 2. Album Name Match
        if fields.albums.contains(where: { containsSearchToken($0, token: token) }) {
            return true
        }

        // 3. Folder Path Match (for Folder / File Provider items), below the source root only
        if let path = fields.path, containsSearchToken(path, token: token) {
            return true
        }

        // 4. Camera & Equipment Match
        if let camera = fields.camera, containsSearchToken(camera, token: token) {
            return true
        }

        // 5. Date & Time Expressions
        if let date = asset.context?.captureDate ?? asset.creationDate {
            let cal = Calendar.current
            let year = cal.component(.year, from: date)
            let month = cal.component(.month, from: date)
            let day = cal.component(.day, from: date)

            if token == "\(year)" {
                return true
            }
            if monthDictionary[month]?.contains(where: { matchesMonth(token, $0) }) == true {
                return true
            }
            if seasonMonths[token]?.contains(month) == true {
                return true
            }
            // A bare number is a day only alone ("15") or beside a month ("15 kasım");
            // in "gezi 15" it is more likely part of a name.
            if token == "\(day)" && (query.tokens.count == 1 || query.hasMonthToken) {
                return true
            }
        }
        if let dateText = fields.dateText, containsSearchToken(dateText, token: token) {
            return true
        }

        // 6. Media Flags & Subtypes
        if (token == "favori" || token == "favorite" || token == "fav" || token == "star" || token == "yildiz"), asset.isFavorite { return true }
        if (token == "video" || token == "videolar" || token == "film" || token == "movie"), asset.mediaKind == .video { return true }
        if (token == "fotograf" || token == "photo" || token == "image" || token == "resim"), asset.mediaKind == .image { return true }
        if (token == "screenshot" || token == "ss"), asset.context?.isScreenshot == true { return true }
        if (token == "canli" || token == "live"), asset.context?.isLivePhoto == true { return true }
        if (token == "seri" || token == "burst"), asset.context?.burstID != nil { return true }

        // 7. Geographic Location & Place Names (Cities, Landmarks, Travel Destinations)
        if let location = asset.context?.location {
            for dest in destinationAreas
            where dest.contains(lat: location.latitude, lon: location.longitude)
                && dest.keywords.contains(where: { matchesKeyword(token, $0) }) {
                return true
            }
        }

        // 8. Semantic Trip & Travel ("gezi", "tatil", "seyahat", "travel", "trip")
        if travelContextKeywords.contains(where: { matchesKeyword(token, $0) }) {
            // Check album titles for travel keywords or popular vacation destinations
            for album in fields.albums {
                if travelContextKeywords.contains(where: { containsKeyword(album, $0) }) {
                    return true
                }
                if popularTravelDestinations.contains(where: { containsKeyword(album, $0) }) {
                    return true
                }
            }
            // Check the folders below the source root
            if let path = fields.path, travelContextKeywords.contains(where: { containsKeyword(path, $0) }) {
                return true
            }
            // Check if GPS coordinates fall in recognized travel destinations (Antalya, Bodrum, Rome, Paris, Cappadocia, etc.)
            if travelKeywords.contains(where: { matchesKeyword(token, $0) }), let location = asset.context?.location {
                let isNullIsland = abs(location.latitude) < 0.0001 && abs(location.longitude) < 0.0001
                if !isNullIsland {
                    for dest in destinationAreas where dest.isTravelDestination {
                        if dest.contains(lat: location.latitude, lon: location.longitude) {
                            return true
                        }
                    }
                    // Photos taken outside Turkey (international travels) are trips
                    let isInTurkey = location.latitude >= 35.8 && location.latitude <= 42.1 && location.longitude >= 25.6 && location.longitude <= 44.8
                    if !isInTurkey {
                        return true
                    }
                }
            }
            // Match vision tags
            if tags.contains(where: { travelVisionTags.contains($0) }) {
                return true
            }
        }

        // 8. Semantic Nature & Landscape
        if natureKeywords.contains(where: { matchesKeyword(token, $0) }) {
            if fields.albums.contains(where: { album in natureKeywords.contains(where: { containsKeyword(album, $0) }) }) {
                return true
            }
            if tags.contains(where: { natureVisionTags.contains($0) }) {
                return true
            }
        }

        // 9. Semantic Animals & Pets
        if petKeywords.contains(where: { matchesKeyword(token, $0) }) {
            if fields.albums.contains(where: { album in petKeywords.contains(where: { containsKeyword(album, $0) }) }) {
                return true
            }
            if tags.contains(where: { petVisionTags.contains($0) }) {
                return true
            }
        }

        // 10. Semantic Food & Drinks
        if foodKeywords.contains(where: { matchesKeyword(token, $0) }) {
            if fields.albums.contains(where: { album in foodKeywords.contains(where: { containsKeyword(album, $0) }) }) {
                return true
            }
            if tags.contains(where: { foodVisionTags.contains($0) }) {
                return true
            }
        }

        // 11. Semantic City & Architecture
        if cityKeywords.contains(where: { matchesKeyword(token, $0) }) {
            if fields.albums.contains(where: { album in cityKeywords.contains(where: { containsKeyword(album, $0) }) }) {
                return true
            }
            if tags.contains(where: { cityVisionTags.contains($0) }) {
                return true
            }
        }

        // 12. Semantic Documents & Receipts
        if docKeywords.contains(where: { matchesKeyword(token, $0) }) {
            if asset.context?.isScreenshot == true {
                return true
            }
            if fields.albums.contains(where: { album in docKeywords.contains(where: { containsKeyword(album, $0) }) }) {
                return true
            }
            if tags.contains(where: { docVisionTags.contains($0) }) {
                return true
            }
        }

        // 13. Direct Vision Tags Match
        if fields.tags.contains(where: { containsSearchToken($0, token: token) }) {
            return true
        }

        return false
    }
}

/// Callers filter a whole library with the same query, one asset at a time. Remembering the
/// last prepared query keeps its normalization to once per query rather than once per asset.
private final class PreparedQueryMemo: @unchecked Sendable {
    static let shared = PreparedQueryMemo()
    private let lock = NSLock()
    private var last: (query: String, prepared: SmartLibrarySearchMatcher.PreparedQuery)?

    func prepared(_ query: String) -> SmartLibrarySearchMatcher.PreparedQuery {
        lock.lock()
        if let last, last.query == query { lock.unlock(); return last.prepared }
        lock.unlock()
        let value = SmartLibrarySearchMatcher.PreparedQuery(query)
        lock.lock(); last = (query, value); lock.unlock()
        return value
    }
}
