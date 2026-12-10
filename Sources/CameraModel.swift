import AVFoundation
import Photos
import SwiftUI

/// Owns the capture session: back camera, zoom and photo capture.
final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "goldencam.session")
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var base: CGFloat = 1 // videoZoomFactor that means "1x" (touched only on sessionQueue)

    @Published var permissionDenied = false
    @Published var zoomFactor: CGFloat = 1
    @Published var baseZoom: CGFloat = 1
    @Published var hasUltraWide = false
    @Published var toast: String?

    var displayZoom: CGFloat { zoomFactor / baseZoom }

    // MARK: - Start

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.configureAndRun() } else { self?.permissionDenied = true }
                }
            }
        default:
            permissionDenied = true
        }
    }

    private func configureAndRun() {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.device == nil { self.configure() }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func configure() {
        // Prefer the virtual multi-lens cameras so zoom switches lenses automatically.
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera
        ]
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .back)
        var chosen: AVCaptureDevice?
        for t in types {
            if let d = discovery.devices.first(where: { $0.deviceType == t }) { chosen = d; break }
        }
        guard let device = chosen, let input = try? AVCaptureDeviceInput(device: device) else { return }

        session.beginConfiguration()
        session.sessionPreset = .photo
        if session.canAddInput(input) { session.addInput(input) }
        if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
        photoOutput.maxPhotoQualityPrioritization = .quality
        session.commitConfiguration()

        // On cameras that start with the ultra wide, "1x" is the first lens switch-over point.
        let ultra = device.constituentDevices.first?.deviceType == .builtInUltraWideCamera
        let base: CGFloat = ultra
            ? CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1)
            : 1

        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = base
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.unlockForConfiguration()
        } catch {}

        self.device = device
        self.base = base
        DispatchQueue.main.async {
            self.hasUltraWide = ultra
            self.baseZoom = base
            self.zoomFactor = base
        }
    }

    // MARK: - Zoom

    /// Raw videoZoomFactor.
    func setZoom(_ factor: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.device else { return }
            let maxZ = min(device.maxAvailableVideoZoomFactor, self.base * 10)
            let z = max(device.minAvailableVideoZoomFactor, min(factor, maxZ))
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = z
                device.unlockForConfiguration()
            } catch { return }
            DispatchQueue.main.async { self.zoomFactor = z }
        }
    }

    /// Zoom as the user sees it (0.5x, 1x, 2x ...). Call from the main thread.
    func setDisplayZoom(_ value: CGFloat) {
        setZoom(value * baseZoom)
    }

    // MARK: - Capture

    /// rotationAngle: 90 portrait, 0 / 180 landscape.
    func capture(rotationAngle: CGFloat) {
        sessionQueue.async { [weak self] in
            guard let self, self.device != nil else { return }
            if let c = self.photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(rotationAngle) {
                c.videoRotationAngle = rotationAngle
            }
            let settings = AVCapturePhotoSettings()
            settings.photoQualityPrioritization = .quality
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func showToast(_ text: String) {
        DispatchQueue.main.async {
            withAnimation { self.toast = text }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation { self.toast = nil }
            }
        }
    }
}

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            showToast("خطا در عکاسی")
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
            guard status == .authorized || status == .limited else {
                self?.showToast("دسترسی گالری بسته است")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }) { ok, _ in
                self?.showToast(ok ? "ذخیره شد ✓" : "ذخیره نشد")
            }
        }
    }
}
