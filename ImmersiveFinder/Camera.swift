import SwiftUI
import AVFoundation
import Photos
import CoreImage
import ImageIO

final class CameraModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    private let output = AVCapturePhotoOutput()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let videoQueue = DispatchQueue(label: "finder.video")
    private let ciContext = CIContext()
    private let frameGate = DispatchSemaphore(value: 1)
    private var lastFrameTime = 0.0 // video queue only
    private var lastCueTime = 0.0 // video queue only
    var frameHandler: ((CGImage) -> Void)? // main queue only
    var lightingHandler: ((EnvironmentLighting.Cue?) -> Void)? // main queue only
    private let queue = DispatchQueue(label: "finder.camera")
    private var configured = false
    private var allowed = false // capture queue only
    private var uiAllowed = false // main queue only
    @Published var ready = false
    @Published var busy = false
    @Published var message = "Preparing camera…"

    func setAllowed(_ value: Bool) {
        uiAllowed = value
        if !value { ready = false; lightingHandler?(nil) }
        queue.async {
            self.allowed = value
            if !value && self.session.isRunning { self.session.stopRunning() }
        }
        if value { start() }
    }
    private func status(_ text: String) { DispatchQueue.main.async { self.ready = false; self.message = text; self.lightingHandler?(nil) } }
    private func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndStart()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted { self.configureAndStart() }
                else { self.status("Camera access denied. Enable it in Settings.") }
            }
        default: status("Camera access denied. Enable it in Settings.")
        }
    }
    private func configureAndStart() {
        queue.async {
            guard self.allowed else { return }
            if !self.configured {
                guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back), let input = try? AVCaptureDeviceInput(device: device), self.session.canAddInput(input), self.session.canAddOutput(self.output) else {
                    self.status("Camera unavailable on this device."); return
                }
                self.session.beginConfiguration(); self.session.sessionPreset = .photo
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
                guard self.session.canAddOutput(self.videoOutput) else { self.session.commitConfiguration(); self.status("Camera video output unavailable."); return }
                self.session.addInput(input); self.session.addOutput(self.output); self.session.addOutput(self.videoOutput)
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                self.session.commitConfiguration()
                self.configured = true
            }
            if !self.session.isRunning { self.session.startRunning() }
            let running = self.session.isRunning
            DispatchQueue.main.async { if self.uiAllowed { self.ready = running; self.message = running ? "" : "Camera unavailable." } }
        }
    }
    func capture() {
        guard uiAllowed, ready, !busy else { return }
        busy = true
        queue.async {
            guard self.allowed, self.session.isRunning else { self.finish("Capture cancelled."); return }
            self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else { finish("Capture failed: \(error?.localizedDescription ?? "No image data")"); return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { self.finish("Photos access denied. Enable Add Photos in Settings."); return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            } completionHandler: { success, error in
                self.finish(success ? "Saved to Photos" : "Save failed: \(error?.localizedDescription ?? "Unknown error")")
            }
        }
    }
    private func finish(_ text: String) { DispatchQueue.main.async { self.busy = false; if self.uiAllowed { self.message = text } } }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = CACurrentMediaTime()
        guard now - lastFrameTime >= 1.0 / WaistLevelTuning.Preview.framesPerSecond, frameGate.wait(timeout: .now()) == .success else { return }
        lastFrameTime = now
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { frameGate.signal(); return }
        var cue: EnvironmentLighting.Cue?
        let sampled = now - lastCueTime >= WaistLevelTuning.Lighting.sampleInterval
        if sampled {
            lastCueTime = now
            cue = Self.sampleCue(buffer)
        }
        // Explicit preview transform: mirrored then quarter-turn. Verify against physical device.
        let image = CIImage(cvPixelBuffer: buffer).oriented(CGImagePropertyOrientation(rawValue: UInt32(WaistLevelTuning.Preview.orientation)) ?? .leftMirrored)
        let extent = image.extent
        let aspect = 2.6901431 / 2.15
        let width = min(extent.width, extent.height * aspect) / WaistLevelTuning.Preview.cropZoom
        let height = width / aspect
        let crop = CGRect(x: extent.midX - width / 2, y: extent.midY - height / 2, width: width, height: height)
        let scale = 540 / width
        let reduced = image.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = ciContext.createCGImage(reduced, from: reduced.extent) else { frameGate.signal(); return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.uiAllowed && self.ready {
                self.frameHandler?(cg)
                if sampled { self.lightingHandler?(cue) }
            }
            self.frameGate.signal()
        }
    }

    // Sparse CPU reads from the already-delivered BGRA buffer; no full-frame copy.
    private static func sampleCue(_ buffer: CVPixelBuffer) -> EnvironmentLighting.Cue? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return nil }
        let bytes = base.assumingMemoryBound(to: UInt8.self), stride = CVPixelBufferGetBytesPerRow(buffer)
        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        let grid = WaistLevelTuning.Lighting.sampleGrid
        for y in 0..<grid { for x in 0..<grid {
            let offset = ((2 * y + 1) * height / (2 * grid)) * stride + ((2 * x + 1) * width / (2 * grid)) * 4
            b += Double(bytes[offset]); g += Double(bytes[offset + 1]); r += Double(bytes[offset + 2]); count += 1
        } }
        r /= count * 255; g /= count * 255; b /= count * 255
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return .init(brightness: 1 + (luminance - 0.45) * WaistLevelTuning.Lighting.brightnessResponse, warmth: (r - b) * WaistLevelTuning.Lighting.warmthResponse)
    }
}
