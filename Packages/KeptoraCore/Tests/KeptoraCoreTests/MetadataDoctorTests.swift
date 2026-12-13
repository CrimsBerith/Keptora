import XCTest
@testable import KeptoraCore

#if canImport(ImageIO) && canImport(CoreGraphics)
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers

final class MetadataDoctorTests: XCTestCase {
    private func makeJPEG(at url: URL, withGPS: Bool) throws {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        let image = context.makeImage()!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [:]
        if withGPS {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 41.0082,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 28.9784,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
            properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFArtist: "Someone"]
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func properties(of url: URL) -> [CFString: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    }

    func testStripLocationDataRemovesGPSButKeepsArtistInCopy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("photo.jpg")
        let copy = dir.appendingPathComponent("photo (no location).jpg")
        try makeJPEG(at: source, withGPS: true)
        XCTAssertNotNil(properties(of: source)?[kCGImagePropertyGPSDictionary])
        let sourceTIFF = properties(of: source)?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(sourceTIFF?[kCGImagePropertyTIFFArtist] as? String, "Someone", "fixture must carry Artist")

        try MetadataDoctorEngine.stripLocationData(from: source, destinationURL: copy)

        XCTAssertNil(properties(of: copy)?[kCGImagePropertyGPSDictionary])
        // Only the location goes. Credit fields are not location.
        let tiff = properties(of: copy)?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFArtist] as? String, "Someone")
        // The original is untouched.
        XCTAssertNotNil(properties(of: source)?[kCGImagePropertyGPSDictionary])
    }

    func testStripLocationDataInPlaceRemovesGPS() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("photo.jpg")
        try makeJPEG(at: file, withGPS: true)

        try MetadataDoctorEngine.stripLocationData(from: file, destinationURL: file)

        XCTAssertNil(properties(of: file)?[kCGImagePropertyGPSDictionary])
        let tiff = properties(of: file)?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertEqual(tiff?[kCGImagePropertyTIFFArtist] as? String, "Someone")
        // No temporary file is left. The untouched original goes to the Trash, or stays beside the file
        // where the volume has no Trash.
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains("photo.jpg"))
        XCTAssertTrue(names.allSatisfy { $0 == "photo.jpg" || $0 == "photo (original).jpg" }, "\(names)")
    }

    func testReplaceKeepingOriginalLeavesOriginalRecoverable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("clip.mov")
        let cleaned = dir.appendingPathComponent(".cleaned.mov")
        try Data("original".utf8).write(to: file)
        try Data("cleaned".utf8).write(to: cleaned)

        try MetadataDoctorEngine.replaceKeepingOriginal(file, with: cleaned)

        XCTAssertEqual(try Data(contentsOf: file), Data("cleaned".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cleaned.path))
        let backup = dir.appendingPathComponent("clip (original).mov")
        if FileManager.default.fileExists(atPath: backup.path) {
            XCTAssertEqual(try Data(contentsOf: backup), Data("original".utf8))
        }
    }

    func testInferDateHandlesScreenshotAndWhatsAppNamesAndRejectsInvalidDates() {
        let cal = Calendar.current
        let screenshot = MetadataDoctorEngine.inferDateFromFilename("Screenshot 2024-08-15 at 14.23.10.png")
        XCTAssertEqual(screenshot.map { cal.component(.hour, from: $0) }, 14)
        let whatsApp = MetadataDoctorEngine.inferDateFromFilename("WhatsApp Image 2024-08-15 at 09.05.01.jpeg")
        XCTAssertEqual(whatsApp.map { cal.component(.minute, from: $0) }, 5)
        XCTAssertNil(MetadataDoctorEngine.inferDateFromFilename("IMG_2024-19-39.jpg"))
    }
}
#endif
