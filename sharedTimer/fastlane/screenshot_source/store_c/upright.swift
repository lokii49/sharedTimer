import Foundation
import ImageIO
import UniformTypeIdentifiers
let args = CommandLine.arguments
let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil)!
let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
let w = props[kCGImagePropertyPixelWidth] as! Int, h = props[kCGImagePropertyPixelHeight] as! Int
let maxSide = args.count > 3 ? (Int(args[3]) ?? max(w, h)) : max(w, h)
let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide]
let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)!
// upright.swift <in> <out.png|out.jpg> [max side]: bakes the capture's orientation into
// its pixels (a landscape simulator capture is the portrait framebuffer plus a tag).
let type = args[2].hasSuffix(".png") ? UTType.png : UTType.jpeg
let dst = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[2]) as CFURL, type.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dst, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
CGImageDestinationFinalize(dst)
print(img.width, img.height)
