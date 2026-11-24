import Foundation
import CoreImage
import Vision
import ImageIO
import UniformTypeIdentifiers

// Uses the production QR renderer and Apple's barcode reader. No camera/radio,
// credentials, hosted project or real wallet balances are involved.
// macOS uses Vision; simulator runtimes use the Core Image QR detector.
@main enum TokenQRImageChecks {
    static func main() throws {
        var checks = 0
        func expect(_ condition: Bool, _ message: String) {
            precondition(condition, message); checks += 1
        }
        let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: Any]
        let packet = fixture["packet"] as! [String: Any]
        let document = try JSONDecoder().decode(TokenDocument.self, from: JSONSerialization.data(withJSONObject: packet["recipient"]!))
        let qr = try TokenProtocol.qr(document)
        func decoded(_ image: CGImage) throws -> String? {
            #if targetEnvironment(simulator)
            // Vision's inference context is unavailable in some simulator
            // runtimes. Decode the production raster explicitly with Core Image.
            guard let detector = CIDetector(ofType: CIDetectorTypeQRCode,
                context: CIContext(options: [.useSoftwareRenderer: true]),
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else {
                throw TokenError.message("Core Image QR decoding is unavailable in this simulator.")
            }
            return detector.features(in: CIImage(cgImage: image))
                .compactMap { ($0 as? CIQRCodeFeature)?.messageString }.first
            #else
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results?.first?.payloadStringValue
            #endif
        }
        guard let image = TokenQRCodeRaster.image(qr) else { fatalError("Receive QR image wasn't generated") }
        expect(try decoded(image) == qr, "Native barcode reader couldn't scan the generated Receive QR")
        expect(try TokenProtocol.identity(from: decoded(image)!) == document, "QR image decoded to a different recipient")
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data(qr.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        expect(image.width == Int(filter.outputImage!.extent.width + 8) * 8, "Exported QR is missing its four-module quiet zone")
        let output = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().appendingPathComponent("receive-qr.png")
        let destination = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        expect(CGImageDestinationFinalize(destination), "Couldn't save a Receive QR PNG")
        let loaded = CGImageSourceCreateWithURL(output as CFURL, nil)!
        let savedImage = CGImageSourceCreateImageAtIndex(loaded, 0, nil)!
        expect(try decoded(savedImage) == qr, "Saving/sharing the QR image changed its receiver code")
        for angle in [Double.pi / 2, Double.pi, Double.pi * 1.5] {
            let rotated = CIImage(cgImage: savedImage).transformed(by: CGAffineTransform(rotationAngle: angle))
            let raster = CIContext().createCGImage(rotated, from: rotated.extent)!
            expect(try decoded(raster) == qr, "Rotated Receive QR couldn't be scanned")
        }
        print("PASS: \(checks) native QR image checks (recipient roundtrip, quiet zone, exported PNG and rotation).")
    }
}
