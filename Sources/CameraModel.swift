import AVFoundation
import Photos
import SwiftUI

// MARK: - Options

enum CaptureMode: String, CaseIterable, Identifiable {
    case timelapse, slomo, video, photo, portrait
    var id: String { rawValue }
    var title: String {
        switch self {
        case .timelapse: return "تایم‌لپس"
        case .slomo: return "اسلوموشن"
        case .video: return "ویدیو"
        case .photo: return "عکس"
        case .portrait: return "پرتره"
        }
    }
    /// Recorded with the movie file output (with sound).
    var isMovie: Bool { self == .video || self == .slomo }
    /// Shutter starts / stops a recording.
    var records: Bool { self == .video || self == .slomo || self == .timelapse }
    /// Still photo modes (the AI composition assistant works here).
    var isPhoto: Bool { self == .photo || self == .portrait }
}

enum LensChoice: String, CaseIterable, Identifiable {
    case auto, ultraWide, wide, tele
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "خودکار (همه‌ی لنزها)"
        case .ultraWide: return "فوق‌عریض"
        case .wide: return "اصلی"
        case .tele: return "تله"
        }
    }
    var short: String {
        switch self {
        case .auto: return "AUTO"
        case .ultraWide: return "UW"
        case .wide: return "W"
        case .tele: return "T"
        }
    }
    var deviceType: AVCaptureDevice.DeviceType? {
        switch self {
        case .auto: return nil
        case .ultraWide: return .builtInUltraWideCamera
        case .wide: return .builtInWideAngleCamera
        case .tele: return .builtInTelephotoCamera
        }
    }
}

enum PhotoFormat: String, CaseIterable, Identifiable {
    case heif, jpeg, raw
    var id: String { rawValue }
    var title: String {
        switch self {
        case .heif: return "HEIF"
        case .jpeg: return "JPEG"
        case .raw: return "RAW / ProRAW"
        }
    }
}

enum PhotoQuality: String, CaseIterable, Identifiable {
    case speed, balanced, quality
    var id: String { rawValue }
    var title: String {
        switch self {
        case .speed: return "سریع"
        case .balanced: return "متعادل"
        case .quality: return "حداکثر کیفیت (Deep Fusion)"
        }
    }
    var av: AVCapturePhotoOutput.QualityPrioritization {
        switch self {
        case .speed: return .speed
        case .balanced: return .balanced
        case .quality: return .quality
        }
    }
}

enum FlashSetting: String, CaseIterable {
    case off, auto, on
    var icon: String {
        switch self {
        case .off: return "bolt.slash.fill"
        case .auto: return "bolt.badge.a.fill"
        case .on: return "bolt.fill"
        }
    }
    var avMode: AVCaptureDevice.FlashMode {
        switch self {
        case .off: return .off
        case .auto: return .auto
        case .on: return .on
        }
    }
    var next: FlashSetting {
        switch self {
        case .off: return .auto
        case .auto: return .on
        case .on: return .off
        }
    }
}

enum VideoResolution: String, CaseIterable, Identifiable {
    case hd720, hd1080, uhd4k
    var id: String { rawValue }
    var title: String {
        switch self {
        case .hd720: return "720p"
        case .hd1080: return "1080p"
        case .uhd4k: return "4K"
        }
    }
    var width: Int32 {
        switch self {
        case .hd720: return 1280
        case .hd1080: return 1920
        case .uhd4k: return 3840
        }
    }
    var height: Int32 {
        switch self {
        case .hd720: return 720
        case .hd1080: return 1080
        case .uhd4k: return 2160
        }
    }
}

// MARK: - Camera

/// Owns the capture session and every camera setting.
/// Work on the device happens on `sessionQueue`; published values live on the main thread.
final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "goldencam.session")
    private let frameQueue = DispatchQueue(label: "goldencam.frames", qos: .userInitiated)
    private let photoOutput = AVCapturePhotoOutput()
    private let movieOutput = AVCaptureMovieFileOutput()
    private let videoDataOutput = AVCaptureVideoDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var device: AVCaptureDevice?

    // Copies used on sessionQueue
    private var base: CGFloat = 1
    private var currentMode: CaptureMode = .photo
    private var photoDims: [CMVideoDimensions] = []
    private var vRes: VideoResolution = .hd1080
    private var vFPS = 30
    private var vStab = true

    private var recordTimer: Timer?
    private var currentLens: LensChoice = .auto
    private var lensMultipliers: [AVCaptureDevice.DeviceType: CGFloat] = [:]
    private var constituentObservation: NSKeyValueObservation?
    private var liveOn = false
    private var autoMacroOn = true
    private weak var analyzer: AVCaptureVideoDataOutputSampleBufferDelegate?
    private let lapseLock = NSLock()
    private var timelapseWriter: TimelapseWriter?
    private let liveLock = NSLock()
    private var livePhotos: [Int64: Data] = [:]
    private var liveMovies: [Int64: URL] = [:]

    weak var previewLayer: AVCaptureVideoPreviewLayer?
    /// Called on the main thread with every processed (non-RAW, non-Live) photo.
    var onPhotoCaptured: ((Data) -> Void)?
    /// Called on the main thread after a Live Photo was saved (for the thumbnail).
    var onLiveSaved: ((Data) -> Void)?

    // General
    @Published var permissionDenied = false
    @Published var mode: CaptureMode = .photo
    @Published var position: AVCaptureDevice.Position = .back
    @Published var zoomFactor: CGFloat = 1
    @Published var baseZoom: CGFloat = 1
    @Published var hasUltraWide = false
    /// Highest zoom (raw factor) that still uses a real lens or full-resolution sensor crop.
    @Published var qualityZoomLimit: CGFloat = 2
    /// Zoom stops (as shown to the user) where a lens or a full-resolution crop starts.
    @Published var lensStops: [CGFloat] = [1, 2]
    @Published var lens: LensChoice = .auto
    @Published var availableLenses: [LensChoice] = [.auto]
    /// Lens the virtual camera is using right now (for the macro badge).
    @Published var activeConstituent: AVCaptureDevice.DeviceType?
    @Published var autoMacro = UserDefaults.standard.object(forKey: "autoMacro") as? Bool ?? true
    @Published var livePhoto = false
    @Published var liveSupported = false
    @Published var depthSupported = false
    @Published var slomoFPS = 0
    @Published var toast: String?
    @Published var isRecording = false
    @Published var recordingSeconds = 0

    // Photo
    @Published var flash: FlashSetting = .off
    @Published var photoFormat: PhotoFormat = .heif
    @Published var rawSupported = false
    @Published var availableMegapixels: [Int] = []
    @Published var selectedMegapixels = 12
    @Published var quality: PhotoQuality = .quality

    // Video
    @Published var videoResolution: VideoResolution = .hd1080
    @Published var videoFPS = 30
    @Published var stabilization = true

    // Manual controls
    @Published var canManualExposure = false
    @Published var canManualFocus = false
    @Published var canManualWB = false
    @Published var exposureBias: Float = 0
    @Published var minBias: Float = -2
    @Published var maxBias: Float = 2
    @Published var manualExposure = false
    @Published var iso: Float = 100
    @Published var minISO: Float = 25
    @Published var maxISO: Float = 3200
    @Published var shutter: Double = 1.0 / 60.0
    @Published var minShutter: Double = 1.0 / 8000.0
    @Published var maxShutter: Double = 1.0 / 3.0
    @Published var manualWB = false
    @Published var temperature: Float = 5500
    @Published var manualFocus = false
    @Published var lensPosition: Float = 0.5

    var displayZoom: CGFloat { zoomFactor / baseZoom }

    static func megapixels(_ d: CMVideoDimensions) -> Int {
        Int((Double(d.width) * Double(d.height) / 1_000_000).rounded())
    }

    // MARK: Start

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            sessionQueue.async { self.setupIfNeeded() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.sessionQueue.async { self.setupIfNeeded() }
                } else {
                    DispatchQueue.main.async { self.permissionDenied = true }
                }
            }
        default:
            permissionDenied = true
        }
    }

    /// Frames go to the AI analyzer, or to the time-lapse writer while recording one.
    func attachAnalyzer(_ delegate: AVCaptureVideoDataOutputSampleBufferDelegate) {
        analyzer = delegate
        sessionQueue.async {
            self.videoDataOutput.setSampleBufferDelegate(self, queue: self.frameQueue)
        }
    }

    private func setupIfNeeded() {
        if device == nil {
            session.beginConfiguration()
            session.sessionPreset = .photo
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            videoDataOutput.alwaysDiscardsLateVideoFrames = true
            if session.canAddOutput(videoDataOutput) { session.addOutput(videoDataOutput) }
            session.commitConfiguration()
            installCamera(position: .back, lens: .auto)
        }
        if !session.isRunning { session.startRunning() }
    }

    private func installCamera(position: AVCaptureDevice.Position, lens: LensChoice) {
        let virtualTypes: [AVCaptureDevice.DeviceType] = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera]
        if position == .back && lensMultipliers.isEmpty {
            learnLenses(virtualTypes)
        }

        var types: [AVCaptureDevice.DeviceType]
        if position == .front {
            types = [.builtInTrueDepthCamera, .builtInWideAngleCamera]
        } else if let t = lens.deviceType {
            types = [t, .builtInWideAngleCamera]
        } else {
            types = virtualTypes + [.builtInWideAngleCamera]
        }
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position)
        var chosen: AVCaptureDevice?
        for t in types {
            if let d = discovery.devices.first(where: { $0.deviceType == t }) { chosen = d; break }
        }
        guard let newDevice = chosen, let input = try? AVCaptureDeviceInput(device: newDevice) else { return }

        session.beginConfiguration()
        let old = videoInput
        if let old { session.removeInput(old) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            device = newDevice
            currentLens = position == .back ? lens : .auto
        } else if let old, session.canAddInput(old) {
            session.addInput(old)
        }
        session.commitConfiguration()
        afterDeviceChange()
    }

    /// Finds every back lens and its zoom (0.5×, 1×, 3×…) from the phone's multi-camera.
    private func learnLenses(_ virtualTypes: [AVCaptureDevice.DeviceType]) {
        let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: virtualTypes, mediaType: .video, position: .back)
        var multipliers: [AVCaptureDevice.DeviceType: CGFloat] = [.builtInWideAngleCamera: 1]
        if let virtual = virtualTypes.compactMap({ t in discovery.devices.first(where: { $0.deviceType == t }) }).first {
            let parts = virtual.constituentDevices
            let switches = virtual.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
            let base: CGFloat = parts.first?.deviceType == .builtInUltraWideCamera ? (switches.first ?? 1) : 1
            for (i, part) in parts.enumerated() {
                let start: CGFloat = i == 0 ? 1 : (i - 1 < switches.count ? switches[i - 1] : 1)
                multipliers[part.deviceType] = start / base
            }
        }
        lensMultipliers = multipliers
        var lenses: [LensChoice] = [.auto]
        for l in [LensChoice.ultraWide, .wide, .tele] {
            if let t = l.deviceType, multipliers[t] != nil { lenses.append(l) }
        }
        DispatchQueue.main.async { self.availableLenses = lenses }
    }

    /// Re-applies formats and defaults after the lens or mode changed, then publishes the new limits.
    private func afterDeviceChange() {
        guard let device else { return }
        var slomo = 0
        if currentMode == .video { _ = applyVideoFormat() }
        if currentMode == .slomo { slomo = applySlomoFormat() }
        configurePhotoOutput()

        let ultra = device.constituentDevices.first?.deviceType == .builtInUltraWideCamera
        let multiplier: CGFloat = device.isVirtualDevice ? 1 : (lensMultipliers[device.deviceType] ?? 1)
        if device.isVirtualDevice {
            base = ultra ? CGFloat(device.virtualDeviceSwitchOverVideoZoomFactors.first?.doubleValue ?? 1) : 1
        } else {
            base = 1 / multiplier // a single lens: zoom factor 1 is its own native view
        }
        let startZoom: CGFloat = device.isVirtualDevice ? base : 1

        do {
            try device.lockForConfiguration()
            device.videoZoomFactor = max(device.minAvailableVideoZoomFactor, min(startZoom, device.maxAvailableVideoZoomFactor))
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.setExposureTargetBias(0, completionHandler: nil)
            if device.isVirtualDevice {
                if autoMacroOn {
                    // Lenses follow the zoom, and iOS may jump to the ultra wide for macro when very close.
                    device.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
                } else {
                    // Lenses switch only at the fixed zoom points.
                    device.setPrimaryConstituentDeviceSwitchingBehavior(.restricted,
                                                                       restrictedSwitchingBehaviorConditions: [.videoZoomChanged])
                }
            }
            device.unlockForConfiguration()
        } catch {}

        let f = device.activeFormat
        let base = self.base
        let pos = device.position
        let zoom = device.videoZoomFactor
        let canExp = device.isExposureModeSupported(.custom)
        let canFocus = device.isLockingFocusWithCustomLensPositionSupported
        let canWB = device.isLockingWhiteBalanceWithCustomDeviceGainsSupported
        let minISO = f.minISO, maxISO = f.maxISO
        let minS = CMTimeGetSeconds(f.minExposureDuration)
        let maxS = max(minS * 2, min(CMTimeGetSeconds(f.maxExposureDuration), 0.5))
        let minB = max(device.minExposureTargetBias, -3)
        let maxB = min(device.maxExposureTargetBias, 3)
        var mps: [Int] = []
        for d in photoDims {
            let m = CameraModel.megapixels(d)
            if !mps.contains(m) { mps.append(m) }
        }
        let raw = photoOutput.isAppleProRAWSupported || !photoOutput.availableRawPhotoPixelFormatTypes.isEmpty
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        let crop = f.secondaryNativeResolutionZoomFactors.max() ?? 1
        let qualityLimit: CGFloat
        if pos == .front {
            qualityLimit = 1.5
        } else if device.isVirtualDevice {
            qualityLimit = max(base * 2, switches.last ?? base)
        } else {
            qualityLimit = max(1, crop)
        }
        var stops: [CGFloat] = []
        if pos == .front {
            stops = [1]
        } else if !device.isVirtualDevice {
            stops = [multiplier]
            if crop > 1.05 { stops.append(multiplier * crop) }
        } else {
            if ultra { stops.append(0.5) }
            stops.append(1)
            stops.append(2)
            for sw in switches {
                let d = sw / base
                if d > 1.05 && !stops.contains(where: { abs($0 - d) < 0.05 }) { stops.append(d) }
            }
            stops.sort()
        }
        // Default resolution: 12 MP (the iPhone camera default), otherwise the largest available.
        let defaultMP = mps.contains(12) ? 12 : (mps.last ?? 12)

        let lensNow = currentLens
        let live = photoOutput.isLivePhotoCaptureSupported
        let depth = photoOutput.isDepthDataDeliverySupported

        constituentObservation = nil
        if device.isVirtualDevice {
            constituentObservation = device.observe(\.activePrimaryConstituent, options: [.initial, .new]) { [weak self] d, _ in
                let t = d.activePrimaryConstituent?.deviceType
                DispatchQueue.main.async { self?.activeConstituent = t }
            }
        } else {
            let t = device.deviceType
            DispatchQueue.main.async { self.activeConstituent = t }
        }

        DispatchQueue.main.async {
            self.lens = lensNow
            self.liveSupported = live
            self.depthSupported = depth
            self.slomoFPS = slomo
            self.hasUltraWide = ultra
            self.qualityZoomLimit = qualityLimit
            self.lensStops = stops
            self.baseZoom = base
            self.zoomFactor = zoom
            self.position = pos
            self.canManualExposure = canExp
            self.canManualFocus = canFocus
            self.canManualWB = canWB
            self.minISO = minISO
            self.maxISO = max(maxISO, minISO + 1)
            self.minShutter = minS
            self.maxShutter = maxS
            self.minBias = minB
            self.maxBias = max(maxB, minB + 0.1)
            self.exposureBias = 0
            self.manualExposure = false
            self.manualFocus = false
            self.manualWB = false
            self.availableMegapixels = mps
            if !mps.contains(self.selectedMegapixels) || self.selectedMegapixels < 12 {
                self.selectedMegapixels = defaultMP
            }
            self.rawSupported = raw
            if !raw && self.photoFormat == .raw { self.photoFormat = .heif }
        }
    }

    private func configurePhotoOutput() {
        guard let d = device else { return }
        photoOutput.maxPhotoQualityPrioritization = .quality
        photoDims = d.activeFormat.supportedMaxPhotoDimensions.sorted {
            Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height)
        }
        if let largest = photoDims.last { photoOutput.maxPhotoDimensions = largest }

        // Portrait: depth + person matte, used for the background blur in the editor.
        let wantDepth = currentMode == .portrait
        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = wantDepth
        }
        if photoOutput.isPortraitEffectsMatteDeliverySupported {
            photoOutput.isPortraitEffectsMatteDeliveryEnabled = wantDepth && photoOutput.isDepthDataDeliveryEnabled
        }
        if photoOutput.isLivePhotoCaptureSupported {
            photoOutput.isLivePhotoCaptureEnabled = liveOn && currentMode == .photo
        }
    }

    private func applyVideoFormat() -> Bool {
        applyFormat(width: vRes.width, height: vRes.height, fps: vFPS)
    }

    /// Highest slow-motion frame rate this lens can do. Returns the fps (0 if none).
    private func applySlomoFormat() -> Int {
        for (w, h, fps) in [(Int32(1920), Int32(1080), 240), (1920, 1080, 120), (1280, 720, 240), (1280, 720, 120)] {
            if applyFormat(width: w, height: h, fps: fps) { return fps }
        }
        _ = applyFormat(width: 1920, height: 1080, fps: 60)
        return 0
    }

    private func applyFormat(width: Int32, height: Int32, fps: Int) -> Bool {
        guard let device else { return false }
        let candidates = device.formats.filter { f in
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return d.width == width && d.height == height &&
                f.videoSupportedFrameRateRanges.contains { $0.maxFrameRate >= Double(fps) && $0.minFrameRate <= Double(fps) }
        }
        let preferred = candidates.first {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        } ?? candidates.first
        guard let format = preferred else { return false }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
            return true
        } catch {
            return false
        }
    }

    // MARK: Mode & lens

    func setMode(_ m: CaptureMode) {
        guard m != mode, !isRecording else { return }
        let previous = mode
        mode = m
        if m.isMovie && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                self.sessionQueue.async {
                    guard self.currentMode.isMovie else { return }
                    self.session.beginConfiguration()
                    self.addAudioIfAllowed()
                    self.session.commitConfiguration()
                }
            }
        }
        let chosenLens = lens
        let pos = position
        sessionQueue.async {
            self.currentMode = m
            self.session.beginConfiguration()
            if m.isMovie {
                if self.session.outputs.contains(self.videoDataOutput) { self.session.removeOutput(self.videoDataOutput) }
                if !self.session.outputs.contains(self.movieOutput), self.session.canAddOutput(self.movieOutput) {
                    self.session.addOutput(self.movieOutput)
                }
                self.addAudioIfAllowed()
            } else {
                if self.session.outputs.contains(self.movieOutput) { self.session.removeOutput(self.movieOutput) }
                if let a = self.audioInput { self.session.removeInput(a); self.audioInput = nil }
                if !self.session.outputs.contains(self.videoDataOutput), self.session.canAddOutput(self.videoDataOutput) {
                    self.session.addOutput(self.videoDataOutput)
                }
                if self.session.canSetSessionPreset(.photo) { self.session.sessionPreset = .photo }
            }
            self.session.commitConfiguration()

            if m == .slomo && pos == .back {
                // Slow motion runs on the main lens, like the iPhone camera.
                self.installCamera(position: .back, lens: .wide)
            } else if previous == .slomo && pos == .back {
                self.installCamera(position: .back, lens: chosenLens == .wide ? .auto : chosenLens)
            } else {
                self.afterDeviceChange()
            }
        }
    }

    func setLens(_ l: LensChoice) {
        guard position == .back, !isRecording else { return }
        lens = l
        sessionQueue.async { self.installCamera(position: .back, lens: l) }
    }

    func setLivePhoto(_ on: Bool) {
        livePhoto = on
        sessionQueue.async {
            self.liveOn = on
            self.configurePhotoOutput()
        }
    }

    func setAutoMacro(_ on: Bool) {
        autoMacro = on
        UserDefaults.standard.set(on, forKey: "autoMacro")
        sessionQueue.async {
            self.autoMacroOn = on
            guard let d = self.device, d.isVirtualDevice else { return }
            do {
                try d.lockForConfiguration()
                if on {
                    d.setPrimaryConstituentDeviceSwitchingBehavior(.auto, restrictedSwitchingBehaviorConditions: [])
                } else {
                    d.setPrimaryConstituentDeviceSwitchingBehavior(.restricted,
                                                                  restrictedSwitchingBehaviorConditions: [.videoZoomChanged])
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    private func addAudioIfAllowed() {
        guard audioInput == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let mic = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: mic),
              session.canAddInput(input) else { return }
        session.addInput(input)
        audioInput = input
    }

    func flipCamera() {
        guard !isRecording else { return }
        let newPosition: AVCaptureDevice.Position = position == .back ? .front : .back
        let backLens = mode == .slomo ? LensChoice.wide : lens
        sessionQueue.async { self.installCamera(position: newPosition, lens: newPosition == .back ? backLens : .auto) }
    }

    // MARK: Zoom & focus point

    /// completion (main thread): zoom factor before and after.
    func setZoom(_ factor: CGFloat, ramp: Bool = false, completion: ((CGFloat, CGFloat) -> Void)? = nil) {
        sessionQueue.async {
            guard let d = self.device else { return }
            let maxZ = min(d.maxAvailableVideoZoomFactor, self.base * 15)
            let z = max(d.minAvailableVideoZoomFactor, min(factor, maxZ))
            let old = d.videoZoomFactor
            do {
                try d.lockForConfiguration()
                if ramp { d.ramp(toVideoZoomFactor: z, withRate: 4) } else { d.videoZoomFactor = z }
                d.unlockForConfiguration()
            } catch { return }
            DispatchQueue.main.async {
                self.zoomFactor = z
                completion?(old, z)
            }
        }
    }

    func setDisplayZoom(_ value: CGFloat) {
        setZoom(value * baseZoom, ramp: true)
    }

    /// Point in preview-layer coordinates (main thread).
    func setPointOfInterest(layerPoint p: CGPoint, exposureOnly: Bool = false) {
        guard let layer = previewLayer else { return }
        let dp = layer.captureDevicePointConverted(fromLayerPoint: p)
        let lockFocus = manualFocus
        let lockExposure = manualExposure
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                if !exposureOnly, !lockFocus, d.isFocusPointOfInterestSupported {
                    d.focusPointOfInterest = dp
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                }
                if !lockExposure, d.isExposurePointOfInterestSupported {
                    d.exposurePointOfInterest = dp
                    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                }
                d.unlockForConfiguration()
            } catch {}
        }
    }

    /// Point in 0...1 viewfinder coordinates, top-left origin (main thread).
    func setPointOfInterest(normalized n: CGPoint, exposureOnly: Bool) {
        guard let layer = previewLayer else { return }
        let b = layer.bounds
        setPointOfInterest(layerPoint: CGPoint(x: b.minX + n.x * b.width, y: b.minY + n.y * b.height),
                           exposureOnly: exposureOnly)
    }

    // MARK: Manual exposure / WB / focus

    func setBias(_ v: Float) {
        exposureBias = v
        sessionQueue.async {
            guard let d = self.device else { return }
            do {
                try d.lockForConfiguration()
                d.setExposureTargetBias(max(d.minExposureTargetBias, min(v, d.maxExposureTargetBias)), completionHandler: nil)
                d.unlockForConfiguration()
            } catch {}
        }
    }

    func setManualExposure(_ on: Bool) {
        manualExposure = on
        let i = iso, s = shutter
        sessionQueue.async {
            guard let d = self.device else { return }
            if on {
                let currentISO = d.iso
                let currentS = CMTimeGetSeconds(d.exposureDuration)
                let useISO = i == 0 ? currentISO : currentISO
                let useS = s == 0 ? currentS : currentS
                DispatchQueue.main.async {
                    self.iso = useISO
                    self.shutter = useS
                }
                self.applyCustomExposure(iso: useISO, seconds: useS)
            } else {
                do {
                    try d.lockForConfiguration()
                    if d.isExposureModeSupported(.continuousAutoExposure) { d.exposureMode = .continuousAutoExposure }
                    d.unlockForConfiguration()
                } catch {}
            }
        }
    }

    func setISO(_ v: Float) {
        iso = v
        let s = shutter
        sessionQueue.async { self.applyCustomExposure(iso: v, seconds: s) }
    }

    func setShutter(_ s: Double) {
        shutter = s
        let i = iso
        sessionQueue.async { self.applyCustomExposure(iso: i, seconds: s) }
    }

    private func applyCustomExposure(iso: Float, seconds: Double) {
        guard let d = device, d.isExposureModeSupported(.custom) else { return }
        let f = d.activeFormat
        let i = max(f.minISO, min(iso, f.maxISO))
        var duration = CMTime(seconds: seconds, preferredTimescale: 1_000_000)
        if CMTimeCompare(duration, f.minExposureDuration) < 0 { duration = f.minExposureDuration }
        if CMTimeCompare(duration, f.maxExposureDuration) > 0 { duration = f.maxExposureDuration }
        do {
            try d.lockForConfiguration()
            d.setExposureModeCustom(duration: duration, iso: i, completionHandler: nil)
            d.unlockForConfiguration()
        } catch {}
    }

    func setManualWB(_ on: Bool) {
        manualWB = on
        let t = temperature
        sessionQueue.async {
            if on {
                self.applyTemperature(t)
            } else if let d = self.device, d.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                do {
                    try d.lockForConfiguration()
                    d.whiteBalanceMode = .continuousAutoWhiteBalance
                    d.unlockForConfiguration()
                } catch {}
            }
        }
    }

    func setTemperature(_ t: Float) {
        temperature = t
        sessionQueue.async { self.applyTemperature(t) }
    }

    private func applyTemperature(_ t: Float) {
        guard let d = device, d.isLockingWhiteBalanceWithCustomDeviceGainsSupported else { return }
        var g = d.deviceWhiteBalanceGains(for: AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(temperature: t, tint: 0))
        let m = d.maxWhiteBalanceGain
        g.redGain = max(1, min(g.redGain, m))
        g.greenGain = max(1, min(g.greenGain, m))
        g.blueGain = max(1, min(g.blueGain, m))
        do {
            try d.lockForConfiguration()
            d.setWhiteBalanceModeLocked(with: g, completionHandler: nil)
            d.unlockForConfiguration()
        } catch {}
    }

    func setManualFocus(_ on: Bool) {
        manualFocus = on
        sessionQueue.async {
            guard let d = self.device else { return }
            if on {
                let p = d.lensPosition
                DispatchQueue.main.async { self.lensPosition = p }
                self.applyLens(p)
            } else {
                do {
                    try d.lockForConfiguration()
                    if d.isFocusModeSupported(.continuousAutoFocus) { d.focusMode = .continuousAutoFocus }
                    d.unlockForConfiguration()
                } catch {}
            }
        }
    }

    func setLensPosition(_ p: Float) {
        lensPosition = p
        sessionQueue.async { self.applyLens(p) }
    }

    private func applyLens(_ p: Float) {
        guard let d = device, d.isLockingFocusWithCustomLensPositionSupported else { return }
        do {
            try d.lockForConfiguration()
            d.setFocusModeLocked(lensPosition: max(0, min(p, 1)), completionHandler: nil)
            d.unlockForConfiguration()
        } catch {}
    }

    // MARK: Photo / video settings

    func setPhotoFormat(_ f: PhotoFormat) {
        photoFormat = f
        sessionQueue.async {
            if self.photoOutput.isAppleProRAWSupported {
                self.photoOutput.isAppleProRAWEnabled = (f == .raw)
            }
        }
    }

    func setVideo(resolution: VideoResolution, fps: Int) {
        let oldRes = videoResolution, oldFPS = videoFPS
        videoResolution = resolution
        videoFPS = fps
        sessionQueue.async {
            self.vRes = resolution
            self.vFPS = fps
            guard self.currentMode == .video else { return }
            if !self.applyVideoFormat() {
                self.vRes = oldRes
                self.vFPS = oldFPS
                _ = self.applyVideoFormat()
                DispatchQueue.main.async {
                    self.videoResolution = oldRes
                    self.videoFPS = oldFPS
                    self.showToast("این ترکیب روی این لنز پشتیبانی نمی‌شود")
                }
            }
            self.afterDeviceChange()
        }
    }

    func setStabilization(_ on: Bool) {
        stabilization = on
        sessionQueue.async { self.vStab = on }
    }

    // MARK: Photo capture

    /// rotationAngle: 90 portrait, 0 / 180 landscape.
    func capturePhoto(rotationAngle: CGFloat) {
        let format = photoFormat
        let flashMode = flash.avMode
        let mp = selectedMegapixels
        let prio = quality.av

        sessionQueue.async {
            guard self.device != nil else { return }
            if let c = self.photoOutput.connection(with: .video), c.isVideoRotationAngleSupported(rotationAngle) {
                c.videoRotationAngle = rotationAngle
            }
            if let c = self.photoOutput.connection(with: .video), c.isVideoMirroringSupported {
                c.automaticallyAdjustsVideoMirroring = false
                c.isVideoMirrored = self.device?.position == .front
            }

            let settings: AVCapturePhotoSettings
            if format == .raw, let rawType = self.preferredRawType() {
                settings = AVCapturePhotoSettings(rawPixelFormatType: rawType)
            } else if format == .heif, self.photoOutput.availablePhotoCodecTypes.contains(.hevc) {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                settings.photoQualityPrioritization = prio
            } else {
                settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.jpeg])
                settings.photoQualityPrioritization = prio
            }
            if self.photoOutput.supportedFlashModes.contains(flashMode) { settings.flashMode = flashMode }
            if format != .raw {
                if self.currentMode == .portrait && self.photoOutput.isDepthDataDeliveryEnabled {
                    settings.isDepthDataDeliveryEnabled = true
                    settings.embedsDepthDataInPhoto = true
                    if self.photoOutput.isPortraitEffectsMatteDeliveryEnabled {
                        settings.isPortraitEffectsMatteDeliveryEnabled = true
                        settings.embedsPortraitEffectsMatteInPhoto = true
                    }
                }
                if self.photoOutput.isLivePhotoCaptureEnabled && self.liveOn && self.currentMode == .photo {
                    settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString)
                        .appendingPathExtension("mov")
                }
            }
            if let dims = self.photoDims.first(where: { CameraModel.megapixels($0) == mp }) {
                settings.maxPhotoDimensions = dims
            }
            self.photoOutput.capturePhoto(with: settings, delegate: self)
        }
    }

    private func preferredRawType() -> OSType? {
        let types = photoOutput.availableRawPhotoPixelFormatTypes
        return types.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) ?? types.first
    }

    // MARK: Video capture

    func toggleRecording(rotationAngle: CGFloat) {
        if mode == .timelapse {
            toggleTimelapse(rotationAngle: rotationAngle)
            return
        }
        if isRecording {
            sessionQueue.async { self.movieOutput.stopRecording() }
            return
        }
        let torch = flash == .on
        sessionQueue.async {
            guard self.session.outputs.contains(self.movieOutput), !self.movieOutput.isRecording else { return }
            if let c = self.movieOutput.connection(with: .video) {
                if c.isVideoRotationAngleSupported(rotationAngle) { c.videoRotationAngle = rotationAngle }
                if c.isVideoStabilizationSupported {
                    c.preferredVideoStabilizationMode = self.vStab ? .auto : .off
                }
            }
            if torch, let d = self.device, d.hasTorch, d.isTorchModeSupported(.on) {
                do {
                    try d.lockForConfiguration()
                    d.torchMode = .on
                    d.unlockForConfiguration()
                } catch {}
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension("mov")
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    // MARK: Time-lapse

    private func toggleTimelapse(rotationAngle: CGFloat) {
        if isRecording {
            isRecording = false
            recordTimer?.invalidate()
            recordTimer = nil
            lapseLock.lock()
            let writer = timelapseWriter
            timelapseWriter = nil
            lapseLock.unlock()
            frameQueue.async {
                writer?.finish { url in
                    if let url { self.saveVideo(url, message: "تایم‌لپس ذخیره شد ✓") } else { self.showToast("تایم‌لپس خیلی کوتاه بود") }
                }
            }
            return
        }
        let writer = TimelapseWriter(interval: 0.5, rotationAngle: rotationAngle)
        lapseLock.lock()
        timelapseWriter = writer
        lapseLock.unlock()
        isRecording = true
        recordingSeconds = 0
        recordTimer?.invalidate()
        recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.recordingSeconds += 1
        }
    }

    private func saveVideo(_ url: URL, message: String) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.showToast("دسترسی گالری بسته است")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: .video, fileURL: url, options: options)
            }) { ok, _ in
                self.showToast(ok ? message : "ذخیره ویدیو نشد")
            }
        }
    }

    // MARK: Saving

    func showToast(_ text: String) {
        DispatchQueue.main.async {
            withAnimation { self.toast = text }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                withAnimation { if self.toast == text { self.toast = nil } }
            }
        }
    }

    func savePhotoData(_ data: Data) {
        savePhotos([data], message: "ذخیره شد ✓")
    }

    private func savePhotos(_ items: [Data], message: String) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.showToast("دسترسی گالری بسته است")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                for data in items {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                }
            }) { ok, _ in
                self.showToast(ok ? message : "ذخیره نشد")
            }
        }
    }
}

// MARK: - Delegates

extension CameraModel: AVCapturePhotoCaptureDelegate {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation() else {
            showToast("خطا در عکاسی")
            return
        }
        if photo.isRawPhoto {
            savePhotos([data], message: "RAW ذخیره شد ✓")
            return
        }
        if photo.resolvedSettings.livePhotoMovieDimensions.width > 0 {
            liveLock.lock()
            livePhotos[photo.resolvedSettings.uniqueID] = data
            liveLock.unlock()
            return
        }
        DispatchQueue.main.async {
            if let handler = self.onPhotoCaptured {
                handler(data)
            } else {
                self.savePhotoData(data)
            }
        }
    }
}

extension CameraModel {
    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL,
                     duration: CMTime,
                     photoDisplayTime: CMTime,
                     resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        guard error == nil else { return }
        liveLock.lock()
        liveMovies[resolvedSettings.uniqueID] = outputFileURL
        liveLock.unlock()
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
                     error: Error?) {
        liveLock.lock()
        let photo = livePhotos.removeValue(forKey: resolvedSettings.uniqueID)
        let movie = liveMovies.removeValue(forKey: resolvedSettings.uniqueID)
        liveLock.unlock()
        guard let photo else { return }
        guard let movie else {
            DispatchQueue.main.async { self.onPhotoCaptured?(photo) }
            return
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.showToast("دسترسی گالری بسته است")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: photo, options: nil)
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: .pairedVideo, fileURL: movie, options: options)
            }) { ok, _ in
                self.showToast(ok ? "Live Photo ذخیره شد ✓" : "ذخیره نشد")
                if ok { DispatchQueue.main.async { self.onLiveSaved?(photo) } }
            }
        }
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        lapseLock.lock()
        let writer = timelapseWriter
        lapseLock.unlock()
        if let writer {
            writer.append(sampleBuffer)
            return
        }
        analyzer?.captureOutput?(output, didOutput: sampleBuffer, from: connection)
    }
}

extension CameraModel: AVCaptureFileOutputRecordingDelegate {
    func fileOutput(_ output: AVCaptureFileOutput,
                    didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async {
            self.isRecording = true
            self.recordingSeconds = 0
            self.recordTimer?.invalidate()
            self.recordTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                self?.recordingSeconds += 1
            }
        }
    }

    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        sessionQueue.async {
            if let d = self.device, d.hasTorch, d.torchMode != .off {
                do {
                    try d.lockForConfiguration()
                    d.torchMode = .off
                    d.unlockForConfiguration()
                } catch {}
            }
        }
        DispatchQueue.main.async {
            self.isRecording = false
            self.recordTimer?.invalidate()
            self.recordTimer = nil
        }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                self.showToast("دسترسی گالری بسته است")
                return
            }
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.shouldMoveFile = true
                request.addResource(with: .video, fileURL: outputFileURL, options: options)
            }) { ok, _ in
                self.showToast(ok ? "ویدیو ذخیره شد ✓" : "ذخیره ویدیو نشد")
            }
        }
    }
}

// MARK: - Time-lapse writer

/// Keeps one frame every `interval` seconds and writes them as a 30 fps movie.
final class TimelapseWriter {
    let url: URL
    private let interval: CFTimeInterval
    private let rotation: CGFloat
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var lastTime: CFTimeInterval = 0
    private var frame: Int64 = 0

    init(interval: CFTimeInterval, rotationAngle: CGFloat) {
        self.interval = interval
        self.rotation = rotationAngle
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("mov")
    }

    func append(_ sampleBuffer: CMSampleBuffer) {
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        if frame > 0 && now - lastTime < interval { return }
        if writer == nil && !setup(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb)) { return }
        guard let input, let adaptor, input.isReadyForMoreMediaData else { return }
        if adaptor.append(pb, withPresentationTime: CMTime(value: frame, timescale: 30)) {
            frame += 1
            lastTime = now
        }
    }

    private func setup(width: Int, height: Int) -> Bool {
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        i.expectsMediaDataInRealTime = true
        i.transform = CGAffineTransform(rotationAngle: rotation * .pi / 180)
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil)
        guard w.canAdd(i) else { return false }
        w.add(i)
        guard w.startWriting() else { return false }
        w.startSession(atSourceTime: .zero)
        writer = w
        input = i
        adaptor = a
        return true
    }

    func finish(_ completion: @escaping (URL?) -> Void) {
        guard let writer, let input, frame > 2 else {
            writer?.cancelWriting()
            completion(nil)
            return
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: frame, timescale: 30))
        let url = self.url
        writer.finishWriting {
            completion(writer.status == .completed ? url : nil)
        }
    }
}
