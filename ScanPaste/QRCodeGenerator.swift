import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

enum QRCodeGenerator {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func image(for value: String) -> NSImage? {
        let generator = CIFilter.qrCodeGenerator()
        generator.message = Data(value.utf8)
        generator.correctionLevel = "M"

        guard let output = generator.outputImage else { return nil }

        let falseColor = CIFilter.falseColor()
        falseColor.inputImage = output
        falseColor.color0 = CIColor(red: 0.055, green: 0.063, blue: 0.075)
        falseColor.color1 = CIColor.white

        guard let colored = falseColor.outputImage else { return nil }
        let scaled = colored.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}
