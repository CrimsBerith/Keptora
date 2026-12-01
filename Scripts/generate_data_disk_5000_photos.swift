import AppKit
import CoreGraphics
import Foundation
import ImageIO

let outDir = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent() // Scripts
    .deletingLastPathComponent() // project root
    .appendingPathComponent("keptora_5000_photos_corpus")
try? FileManager.default.removeItem(at: outDir)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

print("Starting generation of 5,000 realistic photos on DATA disk (\(outDir.path))...")
let startTime = Date()

func makeJPEG(width: Int, height: Int, seed: Int, title: String) -> Data {
    let space = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { return Data() }

    // Background gradient
    let r1 = CGFloat((seed * 37) % 256) / 255.0
    let g1 = CGFloat((seed * 73) % 256) / 255.0
    let b1 = CGFloat((seed * 109) % 256) / 255.0
    ctx.setFillColor(CGColor(red: r1, green: g1, blue: b1, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    // Shapes/Features
    ctx.setFillColor(CGColor(red: 1.0 - r1, green: 0.85, blue: 0.25, alpha: 0.85))
    ctx.fillEllipse(in: CGRect(
        x: (seed * 19) % (width - 150),
        y: (seed * 31) % (height - 150),
        width: 140, height: 140
    ))
    
    ctx.setFillColor(CGColor(red: 0.2, green: 0.3, blue: 0.9, alpha: 0.5))
    ctx.fill(CGRect(
        x: (seed * 43) % (width - 200),
        y: (seed * 67) % (height - 200),
        width: 180, height: 100
    ))

    guard let img = ctx.makeImage() else { return Data() }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
    CGImageDestinationFinalize(dest)
    return data as Data
}

// Pre-create 500 distinct base images
print("Creating 500 base templates...")
var templates: [Data] = []
for i in 0..<500 {
    let w = (i % 3 == 0) ? 1200 : ((i % 3 == 1) ? 960 : 800)
    let h = (i % 3 == 0) ? 900 : ((i % 3 == 1) ? 720 : 600)
    templates.append(makeJPEG(width: w, height: h, seed: i, title: "Template_\(i)"))
}

print("Writing 5,000 files to \(outDir.path)...")
let baseDate = Date().addingTimeInterval(-86400 * 30) // 30 days ago

for i in 0..<5000 {
    let tIdx = i % templates.count
    let fileURL = outDir.appendingPathComponent("IMG_\(String(format: "%04d", i + 1)).jpg")
    let data = templates[tIdx]
    try data.write(to: fileURL)
    
    // Set creation & modification date
    let fileDate: Date
    if i < 400 && i % 2 == 1 {
        // Exact duplicates cluster (same timestamp)
        fileDate = baseDate.addingTimeInterval(Double((i - 1) * 20))
    } else if i >= 400 && i < 700 {
        // Rapid burst cluster (0.2s interval)
        fileDate = baseDate.addingTimeInterval(Double(400 * 20) + Double(i - 400) * 0.2)
    } else {
        // Normal photos (15s interval)
        fileDate = baseDate.addingTimeInterval(Double(i * 15))
    }
    
    try? FileManager.default.setAttributes([
        .creationDate: fileDate,
        .modificationDate: fileDate
    ], ofItemAtPath: fileURL.path)
    
    if (i + 1) % 1000 == 0 {
        print("  ... written \(i + 1) / 5000 photos")
    }
}

let elapsed = Date().timeIntervalSince(startTime)
let totalMB = (try? FileManager.default.contentsOfDirectory(at: outDir, includingPropertiesForKeys: [.fileSizeKey])
    .compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }
    .reduce(0, +)) ?? 0

print(String(format: "✓ 5,000 photos created successfully on \(outDir.path)"))
print(String(format: "✓ Total Size: %.2f MB", Double(totalMB) / (1024 * 1024)))
print(String(format: "✓ Generation Duration: %.2f seconds (%.0f photos/sec)", elapsed, 5000.0 / elapsed))
