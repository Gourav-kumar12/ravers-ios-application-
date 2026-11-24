import SwiftUI
@preconcurrency import AVFoundation
import CoreImage.CIFilterBuiltins
import UIKit

enum TokenQRCode {
    static func image(_ text: String) -> UIImage? {
        guard let image = TokenQRCodeRaster.image(text) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct TokenScanSheet: View {
    @Environment(\.dismiss) private var dismiss
    var title = "Scan & Pay"
    var instructions = "The receiver should keep their Receive screen open with Bluetooth on."
    var codePlaceholder = "Paste a Ravers Receive code"
    let onScan: (String) throws -> Void
    @State private var error: String?
    @State private var pastedCode = ""
    @State private var showPaste = false
    var body: some View {
        NavigationStack {
            ZStack {
                Color.rvBackground.ignoresSafeArea()
                VStack(spacing: 20) {
                    Text(title == "Receive tokens" ? "Scan a payment QR" : "Scan a Ravers Receive QR")
                        .font(.rvDisplay(22)).foregroundStyle(Color.rvText)
                    Text(instructions)
                        .font(.rvBody(14)).foregroundStyle(Color.rvTextMuted).multilineTextAlignment(.center)
                    TokenScannerCamera(onScan: scan, onError: { error = $0 })
                        .frame(maxWidth: 340).frame(height: 340)
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.rvRed, lineWidth: 2))
                        .accessibilityLabel("QR code camera scanner")
                    if let error { Text(error).font(.brand(.footnote)).foregroundStyle(Color.rvText).multilineTextAlignment(.center) }
                    if showPaste {
                        TextField(codePlaceholder, text: $pastedCode)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .padding(14).background(Color.rvSurface, in: RoundedRectangle(cornerRadius: 12))
                        Button("Use code") { _ = scan(pastedCode) }.buttonStyle(.borderedProminent).tint(.rvRed)
                    } else {
                        Button("Paste QR code") { showPaste = true }.foregroundStyle(Color.rvTextMuted)
                    }
                    Spacer(minLength: 0)
                }.padding(24)
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .tint(.rvRed)
        }
    }
    private func scan(_ value: String) -> Bool {
        do { try onScan(value); return true }
        catch { self.error = error.localizedDescription; return false }
    }
}

private struct TokenScannerCamera: UIViewControllerRepresentable {
    let onScan: (String) -> Bool
    let onError: (String) -> Void
    func makeUIViewController(context: Context) -> TokenScannerController {
        TokenScannerController(onScan: onScan, onError: onError)
    }
    func updateUIViewController(_ controller: TokenScannerController, context: Context) { }
    static func dismantleUIViewController(_ controller: TokenScannerController, coordinator: ()) { controller.stop() }
}

private final class TokenScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "app.ravers.token-camera")
    private var preview: AVCaptureVideoPreviewLayer?
    private let onScan: (String) -> Bool
    private let onError: (String) -> Void
    private var lastScan = Date.distantPast
    private var accepted = false
    private var isVisible = true
    init(onScan: @escaping (String) -> Bool, onError: @escaping (String) -> Void) {
        self.onScan = onScan; self.onError = onError
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self, isVisible else { return }
                    if granted { configure() } else { onError("Allow Camera access in Settings, or paste a QR code.") }
                }
            }
        default: onError("Allow Camera access in Settings, or paste a QR code.")
        }
    }
    private func configure() {
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else {
            onError("Camera isn't available here. Use a physical device or paste a QR code."); return
        }
        session.beginConfiguration(); session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { session.commitConfiguration(); onError("Couldn't start QR scanning."); return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        session.commitConfiguration()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer.addSublayer(preview); self.preview = preview
        preview.frame = view.bounds
        sessionQueue.async { [session] in session.startRunning() }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }
    override func viewDidDisappear(_ animated: Bool) { super.viewDidDisappear(animated); stop() }
    func stop() { isVisible = false; sessionQueue.async { [session] in if session.isRunning { session.stopRunning() } } }
    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard isVisible, !accepted, Date.now.timeIntervalSince(lastScan) > 1.5,
              let code = metadataObjects.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
        lastScan = .now
        accepted = onScan(code)
        if accepted { stop() }
    }
}
