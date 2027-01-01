// Genera packaging/MacSweep.icns a partir de packaging/icon.png (o icon.svg si no existe).
// Uso: swift packaging/make-icon.swift
import AppKit

let folder = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
let png = folder.appendingPathComponent("icon.png")
let svg = folder.appendingPathComponent("icon.svg")
let source = FileManager.default.fileExists(atPath: png.path) ? png : svg
let icns = folder.appendingPathComponent("MacSweep.icns")
let set = FileManager.default.temporaryDirectory.appendingPathComponent("MacSweep-\(UUID().uuidString).iconset")

guard let image = NSImage(contentsOf: source) else {
    FileHandle.standardError.write("No se pudo leer \(source.lastPathComponent)\n".data(using: .utf8)!)
    exit(1)
}
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: set) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
        NSGraphicsContext.restoreGraphicsState()
        let suffix = scale == 2 ? "@2x" : ""
        let out = set.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try rep.representation(using: .png, properties: [:])!.write(to: out)
    }
}

let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", set.path, "-o", icns.path]
try tool.run()
tool.waitUntilExit()
if tool.terminationStatus != 0 { exit(1) }
print("Generado \(icns.path)")
