import AppKit
import PDFKit
import Foundation

let engine = Engine()
let fm = FileManager.default
let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PDF_COMPRESSION_ROOT"] ?? ".build/pdf-compression-regression/tests", isDirectory: true)
try fm.createDirectory(at: root, withIntermediateDirectories: true)
var checks = 0
var failures: [String] = []
func check(_ value: Bool, _ label: String) {
  checks += 1
  if !value { failures.append(label); print("FAIL: \(label)") }
}
func pixels(_ page: PDFPage, box: CGPDFBox) -> [UInt8] {
  let ref = page.pageRef!
  let bounds = ref.getBoxRect(box)
  let rotated = abs(page.rotation % 180) == 90
  let width = rotated ? bounds.height : bounds.width
  let height = rotated ? bounds.width : bounds.height
  let scale = 240 / max(width, height)
  let w = max(1, Int((width * scale).rounded())), h = max(1, Int((height * scale).rounded()))
  var data = [UInt8](repeating: 255, count: w * h * 4)
  data.withUnsafeMutableBytes { bytes in
    let c = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let rect = CGRect(x: 0, y: 0, width: w, height: h)
    c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(rect)
    c.concatenate(ref.getDrawingTransform(box, rect: rect, rotate: 0, preserveAspectRatio: true))
    c.drawPDFPage(ref)
  }
  return data
}
func compare(_ source: URL, _ result: URL, _ label: String) throws {
  let a = PDFDocument(url: source)!, b = PDFDocument(url: result)!
  check(a.pageCount == b.pageCount, "\(label): page count")
  for i in 0..<min(a.pageCount, b.pageCount) {
    let p = a.page(at: i)!, q = b.page(at: i)!
    check(p.rotation == q.rotation, "\(label) page \(i): rotation")
    let sourceMedia = p.bounds(for: .mediaBox), outputMedia = q.bounds(for: .mediaBox)
    for box: PDFDisplayBox in [.mediaBox, .cropBox, .bleedBox, .trimBox, .artBox] {
      let x = p.bounds(for: box), y = q.bounds(for: box)
      // Quartz may translate the entire coordinate system to zero. Dimensions
      // and the offset of every box relative to MediaBox must stay identical.
      check(zip([x.minX-sourceMedia.minX,x.minY-sourceMedia.minY,x.width,x.height],
        [y.minX-outputMedia.minX,y.minY-outputMedia.minY,y.width,y.height]).allSatisfy { abs($0 - $1) < 0.02 },
        "\(label) page \(i): \(box) dimensions and relative position")
    }
    for box: CGPDFBox in [.mediaBox, .cropBox] {
      let x = pixels(p, box: box), y = pixels(q, box: box)
      check(x.count == y.count, "\(label) page \(i): raster dimensions")
      if x.count == y.count {
        let error = zip(x, y).reduce(0.0) { $0 + Double(abs(Int($1.0) - Int($1.1))) } / Double(x.count)
        check(error < 6, "\(label) page \(i): visual alignment (error \(error))")
        print("\(label) page \(i + 1), \(box): mean error \(String(format: "%.2f", error))/255")
      }
    }
  }
}

// Four distinct corner markers catch clipping, offset, scaling and double rotation.
// Fine texture makes this a genuinely compressible raster PDF rather than a tiny vector page.
let width = 900, height = 1200
var seed: UInt64 = 12345
var raw = [UInt8](repeating: 255, count: width * height * 4)
for i in stride(from: 0, to: raw.count, by: 4) {
  seed = seed &* 6364136223846793005 &+ 1
  let grey = UInt8(238 + ((seed >> 32) % 18))
  raw[i] = grey; raw[i + 1] = grey; raw[i + 2] = grey
}
let provider = CGDataProvider(data: Data(raw) as CFData)!
let texture = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
let fixture = root.appendingPathComponent("geometry.pdf")
var media = CGRect(x: 0, y: 0, width: 300, height: 420)
let c = CGContext(fixture as CFURL, mediaBox: &media, nil)!
for _ in 0..<6 {
  c.beginPDFPage(nil)
  c.draw(texture, in: media)
  for (rect, color) in [
    (CGRect(x: 4, y: 4, width: 65, height: 40), NSColor.red),
    (CGRect(x: 231, y: 4, width: 65, height: 40), NSColor.blue),
    (CGRect(x: 4, y: 376, width: 65, height: 40), NSColor.green),
    (CGRect(x: 231, y: 376, width: 65, height: 40), NSColor.orange),
    (CGRect(x: 100, y: 160, width: 40, height: 90), NSColor.black)
  ] { c.setFillColor(color.cgColor); c.fill(rect) }
  c.endPDFPage()
}
c.closePDF()
let doc = PDFDocument(url: fixture)!
for (i, rotation) in [0, 90, 180, 270, 0, 90].enumerated() {
  let p = doc.page(at: i)!
  p.rotation = rotation
  let origin = i == 4 ? CGPoint(x: -25, y: -35) : (i == 5 ? CGPoint(x: 12, y: 18) : .zero)
  let bounds = CGRect(origin: origin, size: media.size)
  p.setBounds(bounds, for: .mediaBox)
  p.setBounds(bounds.insetBy(dx: 10, dy: 20), for: .cropBox)
  p.setBounds(bounds.insetBy(dx: 6, dy: 8), for: .bleedBox)
  p.setBounds(bounds.insetBy(dx: 14, dy: 22), for: .trimBox)
  p.setBounds(bounds.insetBy(dx: 18, dy: 26), for: .artBox)
}
check(doc.write(to: fixture), "Fixture written")
let original = try Data(contentsOf: fixture)
var options = Options(); options.outputFolder = root.appendingPathComponent("balanced").path
let balanced = try engine.run([fixture], action: "compress", options: options)[0]
try compare(fixture, balanced, "balanced")
check(engine.bytes(balanced) < engine.bytes(fixture), "Balanced file size reduced")
options.strong = true; options.outputFolder = root.appendingPathComponent("strong").path
let strong = try engine.run([fixture], action: "compress", options: options)[0]
try compare(fixture, strong, "strong")
check(engine.bytes(strong) < engine.bytes(balanced), "Strong compresses further")
options.strong = false; options.outputFolder = root.appendingPathComponent("target").path
options.targetMB = Double(engine.bytes(strong)) * 0.95 / 1_000_000
let target = try engine.run([fixture], action: "target", options: options)[0]
try compare(fixture, target, "target after multiple attempts")
check(engine.bytes(target) <= Int64(options.targetMB * 1_000_000), "Target size reached")
check(try Data(contentsOf: fixture) == original, "Source unchanged")
if let path = ProcessInfo.processInfo.environment["PDF_COMPRESSION_EXAMPLE"] {
  let source = URL(fileURLWithPath: path), before = try Data(contentsOf: source)
  options = Options(); options.outputFolder = root.appendingPathComponent("example").path
  let result = try engine.run([source], action: "compress", options: options)[0]
  try compare(source, result, "user example")
  check(engine.bytes(result) < engine.bytes(source), "User example file size reduced")
  check(try Data(contentsOf: source) == before, "User original unchanged")
  print("EXAMPLE: \(result.path) (\(engine.bytes(source)) → \(engine.bytes(result)) bytes)")
}
print("\(checks - failures.count)/\(checks) PDF compression checks passed")
if !failures.isEmpty { exit(1) }
