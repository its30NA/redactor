// The mean colour of a window screenshot, for the first-frame check of tools/ci/mac-sim.sh.
// Built with `swiftc -o pixels pixels.swift`.
//
//   pixels mean <png> [skip-top]   `<r> <g> <b> <luma>` (0-255) over the opaque pixels below the
//                                  top <skip-top> fraction of the picture (default 0.1, the title
//                                  bar); `blank` (exit 1) when no pixel is opaque
import AppKit

func die(_ message: String) -> Never {
    FileHandle.standardError.write(Data("pixels: \(message)\n".utf8))
    exit(2)
}

let args = Array(CommandLine.arguments.dropFirst())
guard (args.count == 2 || args.count == 3), args[0] == "mean" else { die("usage: pixels mean <png> [skip-top]") }
let skip = args.count == 3 ? Double(args[2]) ?? 0.1 : 0.1
guard let image = NSImage(contentsOfFile: args[1]),
      let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
else { die("cannot read \(args[1])") }
let top = Int(Double(picture.height) * min(max(skip, 0), 0.9))
guard let part = picture.cropping(to: CGRect(x: 0, y: top, width: picture.width, height: picture.height - top))
else { die("cannot crop \(args[1])") }

// Scaled down to 48x48: enough for a mean, and quick.
let side = 48
guard let context = CGContext(
    data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
    let base = context.data
else { die("cannot make a bitmap") }
context.interpolationQuality = .medium
context.draw(part, in: CGRect(x: 0, y: 0, width: side, height: side))
let bytes = base.bindMemory(to: UInt8.self, capacity: side * side * 4)

var sum = [0.0, 0.0, 0.0]
var opaque = 0.0
for i in 0..<(side * side) where bytes[i * 4 + 3] == 255 {
    for c in 0..<3 { sum[c] += Double(bytes[i * 4 + c]) }
    opaque += 1
}
guard opaque > 0 else {
    print("blank")
    exit(1)
}
let rgb = sum.map { $0 / opaque }
let luma = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
print("\(Int(rgb[0])) \(Int(rgb[1])) \(Int(rgb[2])) \(Int(luma))")
