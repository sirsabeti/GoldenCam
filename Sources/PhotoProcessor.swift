import CoreImage
import Foundation
import ImageIO

/// Post-capture processing: Core Image auto enhancement and smart crop.
enum PhotoProcessor {
    private static let context = CIContext()

    /// crop: normalized rect in the upright photo, top-left origin.
    static func process(_ data: Data, enhance: Bool, crop: CGRect?, heif: Bool) -> Data? {
        guard var image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let colorSpace = image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!
        var properties = image.properties

        if let crop {
            let e = image.extent
            let rect = CGRect(x: e.minX + crop.minX * e.width,
                              y: e.minY + (1 - crop.maxY) * e.height, // Core Image origin is bottom-left
                              width: crop.width * e.width,
                              height: crop.height * e.height).integral
            image = image.cropped(to: rect)
            image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX,
                                                             y: -image.extent.minY))
        }

        if enhance {
            // Apple's image analysis picks exposure, shadows/highlights, vibrance and tone curve.
            for filter in image.autoAdjustmentFilters(options: [.redEye: false]) {
                filter.setValue(image, forKey: kCIInputImageKey)
                if let out = filter.outputImage { image = out }
            }
        }

        // Pixels are already upright.
        properties[kCGImagePropertyOrientation as String] = 1
        properties[kCGImagePropertyPixelWidth as String] = Int(image.extent.width)
        properties[kCGImagePropertyPixelHeight as String] = Int(image.extent.height)
        image = image.settingProperties(properties)

        let qualityKey = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let options: [CIImageRepresentationOption: Any] = [qualityKey: 0.93]
        if heif {
            return context.heifRepresentation(of: image, format: .RGBA8, colorSpace: colorSpace, options: options)
        }
        return context.jpegRepresentation(of: image, colorSpace: colorSpace, options: options)
    }
}
