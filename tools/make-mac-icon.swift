import AppKit
import CoreGraphics

// Puts the app's icon on a square the way Mac icons are: an 824-point tile with a soft shadow
// in 1024 points. The tile is ios/Roomprint/AppIcon.icon as Icon Composer draws it for the Mac:
//   "/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool" \
//     ios/Roomprint/AppIcon.icon --export-image --output-file tools/icon.png \
//     --platform macOS --rendition Default --width 1024 --height 1024 --scale 1
// Usage: swift tools/make-mac-icon.swift tools/icon.png OUT.png

let arguments = CommandLine.arguments
guard arguments.count == 3, let picture = NSImage(contentsOfFile: arguments[1]) else { fatalError("usage: make-mac-icon.swift IN.png OUT.png") }
var whole = CGRect(origin: .zero, size: picture.size)
guard let art = picture.cgImage(forProposedRect: &whole, context: nil, hints: nil) else { fatalError("the icon could not be read") }

let side = 1024
let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
ctx.interpolationQuality = .high
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 26, color: CGColor(gray: 0, alpha: 0.3))
ctx.draw(art, in: CGRect(x: 100, y: 100, width: 824, height: 824))

let out = NSBitmapImageRep(cgImage: ctx.makeImage()!)
try! out.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: arguments[2]))
