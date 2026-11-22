import Foundation

public enum StableDigest {
    /// 64-bit FNV-1a hash algorithm returning a fixed 16-character hexadecimal string.
    public static func fnv1a64(_ value: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    /// 64-bit FNV-1a hash for multiple string fields with length prefixes to prevent collision.
    public static func fnv1a64Fields(_ fields: [String]) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        for field in fields {
            let countString = "\(field.utf8.count):"
            for byte in countString.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
            for byte in field.utf8 {
                hash ^= UInt64(byte)
                hash = hash &* prime
            }
            hash ^= 0
            hash = hash &* prime
        }
        return hash
    }
}
