import CoreImage.CIFilterBuiltins

/// Shared by the Receive screen, exported QR images and native image tests.
/// Include the quiet zone in the actual image, so saving/sharing preserves it.
enum TokenQRCodeRaster {
    static func image(_ text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let bounds = code.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: bounds)
        let output = code.composited(over: white)
            .transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext().createCGImage(output, from: output.extent)
    }
}
