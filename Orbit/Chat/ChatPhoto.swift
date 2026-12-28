import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ChatPhoto {
    /// Decode just a thumbnail and encode fresh pixels, leaving EXIF and GPS metadata behind.
    static func jpeg(_ input: Data) async throws -> Data {
        guard input.count <= 40_000_000,
              let source = CGImageSourceCreateWithData(input as CFData, nil) else { throw WorkspaceError.tooLarge }
        for width in [2048, 1440, 960] {
            try Task.checkCancellation()
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                             kCGImageSourceCreateThumbnailWithTransform: true,
                                             kCGImageSourceThumbnailMaxPixelSize: width]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { break }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                data, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(destination, image,
                [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { break }
            if data.length <= ChatRequest.photoLimit { return data as Data }
        }
        throw WorkspaceError.tooLarge
    }
}
