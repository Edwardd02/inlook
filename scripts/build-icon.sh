#!/bin/bash
# Generate the Finder and Dock representations from the transparent master.
set -euo pipefail
cd "$(dirname "$0")/.."

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# ICNS stores PNGs in typed chunks. The length includes the 8-byte header.
swift - Resources/inlook.png "$tmp/inlook.icns" <<'SWIFT'
import AppKit

func chunk(_ type: String, _ data: Data) -> Data {
    var output = Data(type.utf8)
    var length = UInt32(data.count + 8).bigEndian
    withUnsafeBytes(of: &length) { output.append(contentsOf: $0) }
    output.append(data)
    return output
}

// Keep the envelope's aspect ratio on a transparent square canvas.
let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL, nil)!
func png(pixels: Int) -> Data {
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: pixels] as CFDictionary
    let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)!
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: (pixels - image.width) / 2, y: (pixels - image.height) / 2,
                                  width: image.width, height: image.height))
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

var payload = Data()
for (size, standard, retina) in [(16, "icp4", "ic11"), (32, "icp5", "ic12"),
                                 (128, "ic07", "ic13"), (256, "ic08", "ic14"),
                                 (512, "ic09", "ic10")] {
    payload.append(chunk(standard, png(pixels: size)))
    payload.append(chunk(retina, png(pixels: size * 2)))
}
try chunk("icns", payload).write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
SWIFT
mv "$tmp/inlook.icns" Resources/inlook.icns
