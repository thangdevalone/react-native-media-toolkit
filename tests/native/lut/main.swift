import CoreImage
import Foundation
import UIKit

func expect(_ condition: Bool, _ message: String) {
  if !condition { fatalError(message) }
}

/// 512x512 image holding a 64-level cube as 8x8 tiles, the layout MediaFilters reads.
func writeLUT(to url: URL, _ map: (Int, Int, Int) -> (Int, Int, Int)) throws {
  let size = 512, dimension = 64
  var pixels = [UInt8](repeating: 255, count: size * size * 4)
  for b in 0..<dimension {
    for g in 0..<dimension {
      for r in 0..<dimension {
        let x = (b % 8) * dimension + r, y = (b / 8) * dimension + g
        let out = map(r, g, b), i = (y * size + x) * 4
        pixels[i] = UInt8(out.0 * 255 / 63)
        pixels[i + 1] = UInt8(out.1 * 255 / 63)
        pixels[i + 2] = UInt8(out.2 * 255 / 63)
      }
    }
  }
  let context = CGContext(
    data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
  )!
  try UIImage(cgImage: context.makeImage()!).pngData()!.write(to: url)
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
let renderer = CIContext()

func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
  CIImage(color: CIColor(red: r, green: g, blue: b, colorSpace: sRGB)!)
    .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
}

func render(_ image: CIImage) -> [Int] {
  var pixel = [UInt8](repeating: 0, count: 4)
  renderer.render(
    image, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 1, y: 1, width: 1, height: 1),
    format: .RGBA8, colorSpace: sRGB
  )
  return pixel.prefix(3).map(Int.init)
}

func isClose(_ a: [Int], _ b: [Int], tolerance: Int = 4) -> Bool {
  zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
}

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }

func grade(_ image: CIImage, _ lutUri: String) throws -> CIImage {
  MediaFilters.applyLUT(to: image, cube: try MediaFilters.loadLUT(lutUri))
}

// An identity LUT must leave every frame unchanged, not only the first one.
let identity = directory.appendingPathComponent("identity.png")
try writeLUT(to: identity) { ($0, $1, $2) }
let source = solid(0.5, 0.25, 0.75)
let original = render(source)
for frame in 1...3 {
  let result = render(try grade(source, identity.path))
  expect(isClose(result, original), "identity LUT, frame \(frame): expected \(original), got \(result)")
}

// LUTs are defined on sRGB values. Inverting does not commute with the linear/sRGB
// curve, so a frame that skips the conversion comes out visibly different.
let invert = directory.appendingPathComponent("invert.png")
try writeLUT(to: invert) { (63 - $0, 63 - $1, 63 - $2) }
let inverted = original.map { 255 - $0 }
for frame in 1...3 {
  let result = render(try grade(source, invert.path))
  expect(isClose(result, inverted), "invert LUT, frame \(frame): expected \(inverted), got \(result)")
}

// Two exports may use the same LUT at once: neither may receive the other's frame.
let colors: [(CGFloat, CGFloat, CGFloat)] = [(0.9, 0.1, 0.1), (0.1, 0.9, 0.1), (0.1, 0.1, 0.9), (0.6, 0.6, 0.6)]
let expected = colors.map { render(solid($0.0, $0.1, $0.2)) }
let lock = NSLock()
var mismatches = 0
let identityCube = try MediaFilters.loadLUT(identity.path)
DispatchQueue.concurrentPerform(iterations: 400) { i in
  let k = i % colors.count
  let image = MediaFilters.applyLUT(to: solid(colors[k].0, colors[k].1, colors[k].2), cube: identityCube)
  if !isClose(render(image), expected[k]) {
    lock.lock(); mismatches += 1; lock.unlock()
  }
}
expect(mismatches == 0, "\(mismatches) of 400 concurrent frames had the wrong colour")

// A LUT that can't be used must fail with a message that says why, not be skipped.
func expectFailure(_ lutUri: String, _ message: String) {
  do {
    _ = try MediaFilters.loadLUT(lutUri)
    fatalError("accepted \(lutUri)")
  } catch {
    expect(error.localizedDescription.contains(message), "\(lutUri): unexpected error \(error.localizedDescription)")
  }
}

expectFailure(directory.appendingPathComponent("missing.png").path, "Cannot load LUT")
expectFailure("http://127.0.0.1:9/lut.png", "Cannot load LUT")  // nothing listens on this port
let text = directory.appendingPathComponent("text.png")
try Data("not an image".utf8).write(to: text)
expectFailure(text.path, "not a readable image")
let small = directory.appendingPathComponent("small.png")
let smallFormat = UIGraphicsImageRendererFormat()
smallFormat.scale = 1
try UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128), format: smallFormat).pngData { _ in }.write(to: small)
expectFailure(small.path, "512x512")

// File URIs are percent-encoded when the path has a space.
let spaced = directory.appendingPathComponent("my lut.png")
try writeLUT(to: spaced) { ($0, $1, $2) }
_ = try MediaFilters.loadLUT(spaced.absoluteString)

// Unencoded paths after file:// worked before and must keep working.
let hash = directory.appendingPathComponent("lut#1.png")
try writeLUT(to: hash) { ($0, $1, $2) }
_ = try MediaFilters.loadLUT("file://" + hash.path)

print("LUT tests passed")
