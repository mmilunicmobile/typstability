import Foundation
import ImageIO
import UniformTypeIdentifiers

let sizes = [16, 32, 128, 256, 512]
let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputURL = URL(fileURLWithPath: CommandLine.arguments[2])

guard let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
      let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.icns.identifier as CFString, sizes.count * 2, nil) else {
    fatalError("Could not open the app icon source or destination.")
}

for size in sizes {
    for scale in [1, 2] {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: size * scale
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            fatalError("Could not resize the app icon.")
        }
        let dpi = 72 * scale
        let resolution = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        CGImageDestinationAddImage(destination, image, resolution)
    }
}
guard CGImageDestinationFinalize(destination) else {
    fatalError("Could not write the app icon.")
}
