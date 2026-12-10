import ImageIO
import SwiftUI

struct EditSession: Identifiable {
    let id = UUID()
    let renderer: EditRenderer
}

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var level = LevelModel()
    @StateObject private var finder = ShotFinder()

    @State private var overlay: OverlayKind = .thirds
    @State private var variant = 0
    @AppStorage("overlayColor") private var overlayColorRaw = OverlayColor.white.rawValue
    @AppStorage("showLevel") private var showLevel = true
    @AppStorage("reviewAfterShot") private var reviewAfterShot = true
    @AppStorage("proMode") private var proMode = false
    @AppStorage("smartLight") private var smartLight = true

    @State private var pinchStart: CGFloat?
    @State private var shutterFlash = false
    @State private var showSettings = false
    @State private var showExposure = false
    @State private var proControl: ProControl = .ev
    @State private var timerSeconds = 0
    @State private var countdown = 0
    @State private var focusPoint: CGPoint?
    @State private var editSession: EditSession?
    @State private var lastData: Data?
    @State private var lastThumb: UIImage?

    private let accent = Color(red: 1.0, green: 0.84, blue: 0.04)

    private var overlayColor: Color {
        (OverlayColor(rawValue: overlayColorRaw) ?? .white).color
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.permissionDenied {
                Text("دسترسی دوربین بسته است.\nاز Settings به GoldenCam اجازه بده.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding()
            } else {
                VStack(spacing: 8) {
                    topBar
                    viewfinder
                        .frame(maxHeight: .infinity)
                    hintLine
                    zoomBar
                    modePicker
                    bottomRow
                }
                .padding(.bottom, 4)
            }

            if let t = camera.toast {
                VStack {
                    Text(t)
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.75)))
                        .padding(.top, 60)
                    Spacer()
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }

            if countdown > 0 {
                Text("\(countdown)")
                    .font(.system(size: 120, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .allowsHitTesting(false)
            }
        }
        .statusBarHidden(true)
        .sheet(isPresented: $showSettings) {
            SettingsSheet(camera: camera,
                          overlayColorRaw: $overlayColorRaw,
                          showLevel: $showLevel,
                          reviewAfterShot: $reviewAfterShot,
                          proMode: $proMode,
                          smartLight: $smartLight)
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(item: $editSession) { session in
            PhotoEditorView(renderer: session.renderer,
                            accent: accent,
                            onSave: { data in
                                camera.savePhotoData(data)
                                editSession = nil
                            },
                            onDiscard: { editSession = nil })
        }
        .onAppear(perform: setup)
        .onChange(of: overlay) { _, _ in variant = 0 }
        .onChange(of: camera.position) { _, newValue in
            finder.setMirrored(newValue == .front)
            finder.cancel()
        }
        .onChange(of: camera.mode) { _, newValue in
            if !newValue.isPhoto { finder.cancel() }
        }
        .onChange(of: currentStop) { _, _ in
            UISelectionFeedbackGenerator().selectionChanged()
        }
        .onChange(of: finder.phase) { _, newValue in
            if newValue == .locked { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        }
    }

    private func setup() {
        camera.onPhotoCaptured = { data in
            handleCaptured(data)
        }
        camera.onLiveSaved = { data in
            lastData = data
            lastThumb = ContentView.thumbnail(data)
            finder.cancel()
        }
        finder.onZoomRequest = { ratio in
            // Stay within real lenses / full-resolution crops so quality never drops.
            // Real lenses / full-resolution crops first; digital zoom only when really needed,
            // and then also ask the user to walk closer.
            let wanted = camera.zoomFactor * ratio
            let clean = max(camera.qualityZoomLimit, camera.zoomFactor)
            let needsDigital = wanted > clean * 1.05
            finder.setNeedsCloser(needsDigital)
            let zoom = needsDigital ? min(wanted, clean * 2) : wanted
            camera.setZoom(zoom, ramp: true) { old, new in
                if old > 0 { finder.zoomed(by: new / old) }
            }
        }
        finder.onFocusRequest = { point in
            if UserDefaults.standard.object(forKey: "smartLight") as? Bool ?? true {
                camera.setPointOfInterest(normalized: point, exposureOnly: false)
            }
        }
        camera.start()
        camera.attachAnalyzer(finder)
        level.start()
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("کادر", selection: $overlay) {
                    ForEach(OverlayKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                if overlay.hasVariants {
                    Button {
                        variant = (variant + 1) % overlay.variantCount
                    } label: {
                        Label(overlay.variantLabel((variant + 1) % overlay.variantCount) ?? "چرخاندن کادر",
                              systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.title3)
                    .foregroundStyle(overlay == .none ? Color.white : accent)
                    .frame(width: 34, height: 34)
            }

            if camera.mode == .photo && camera.liveSupported {
                iconButton(camera.livePhoto ? "livephoto" : "livephoto.slash", active: camera.livePhoto) {
                    camera.setLivePhoto(!camera.livePhoto)
                }
            } else {
                iconButton("minus", active: showLevel) { showLevel.toggle() }
            }

            Spacer()

            if camera.isRecording {
                Text(timeString(camera.recordingSeconds))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.red))
                Spacer()
            }

            iconButton(camera.flash.icon, active: camera.flash != .off) {
                camera.flash = camera.flash.next
            }
            Button {
                timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
            } label: {
                HStack(spacing: 1) {
                    Image(systemName: "timer")
                    if timerSeconds > 0 { Text("\(timerSeconds)").font(.caption2.bold()) }
                }
                .font(.title3)
                .foregroundStyle(timerSeconds > 0 ? accent : .white)
                .frame(minWidth: 34, minHeight: 34)
            }
            iconButton("sun.max", active: showExposure) {
                withAnimation(.easeOut(duration: 0.2)) { showExposure.toggle() }
            }
            iconButton("arrow.triangle.2.circlepath.camera", active: false) {
                camera.flipCamera()
            }
            .disabled(camera.isRecording)
            iconButton("ellipsis", active: false) {
                showSettings = true
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private func iconButton(_ name: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.title3)
                .foregroundStyle(active ? accent : .white)
                .frame(width: 34, height: 34)
        }
    }

    // MARK: - Viewfinder

    private var finderActive: Bool {
        camera.mode.isPhoto && finder.phase != .idle
    }

    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: camera.session, onLayer: { layer in
                camera.previewLayer = layer
            })

            Color.clear
                .contentShape(Rectangle())
                .gesture(
                    MagnifyGesture()
                        .onChanged { value in
                            if pinchStart == nil { pinchStart = camera.zoomFactor }
                            camera.setZoom((pinchStart ?? camera.zoomFactor) * value.magnification)
                        }
                        .onEnded { _ in pinchStart = nil }
                )
                .simultaneousGesture(
                    SpatialTapGesture()
                        .onEnded { value in tapToFocus(value.location) }
                )

            if finderActive, let rule = finder.rule {
                // The rule the AI picked
                CompositionOverlay(kind: rule, variant: finder.ruleVariant)
                    .stroke(accent.opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            } else {
                CompositionOverlay(kind: overlay, variant: variant)
                    .stroke(overlayColor.opacity(0.7), lineWidth: 0.8)
                    .allowsHitTesting(false)
            }

            if finderActive {
                FinderOverlay(finder: finder, tilt: level.tilt, accent: accent)
            } else if showLevel && !level.isFlat {
                LevelIndicator(tilt: level.tilt, deviation: level.deviation)
            }

            if isMacro {
                VStack {
                    HStack {
                        Label("ماکرو", systemImage: "camera.macro")
                            .font(.caption.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(Color.green))
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
                .allowsHitTesting(false)
            }

            if let fp = focusPoint {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(accent, lineWidth: 1.5)
                    .frame(width: 70, height: 70)
                    .position(fp)
                    .allowsHitTesting(false)
            }

            if shutterFlash {
                Color.black.opacity(0.6).allowsHitTesting(false)
            }

            if showExposure {
                VStack {
                    Spacer()
                    if proMode {
                        ProPanel(camera: camera, selected: $proControl)
                    } else {
                        exposureBar
                    }
                }
                .padding(.bottom, 10)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    private var exposureBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min")
            Slider(value: Binding(get: { Double(camera.exposureBias) },
                                  set: { camera.setBias(Float($0)) }),
                   in: Double(camera.minBias)...Double(camera.maxBias))
                .tint(accent)
            Image(systemName: "sun.max")
            Text(String(format: "%+.1f", camera.exposureBias))
                .font(.caption.monospacedDigit())
                .frame(width: 36)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.55)))
        .padding(.horizontal, 12)
    }

    private func tapToFocus(_ location: CGPoint) {
        camera.setPointOfInterest(layerPoint: location)
        withAnimation(.easeOut(duration: 0.15)) { focusPoint = location }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation { if focusPoint == location { focusPoint = nil } }
        }
    }

    // MARK: - Hint line

    private var hintLine: some View {
        let h = hint
        return Text(h.text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(h.color)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(height: 18)
            .padding(.horizontal)
    }

    private var hint: (text: String, color: Color) {
        let dim = Color.white.opacity(0.6)
        switch camera.mode {
        case .video:
            return (camera.isRecording ? "در حال ضبط…" : "ویدیو", dim)
        case .slomo:
            let fps = camera.slomoFPS > 0 ? "\(camera.slomoFPS) فریم" : "این لنز اسلوموشن ندارد"
            return (camera.isRecording ? "در حال ضبط اسلوموشن…" : "اسلوموشن · \(fps)", dim)
        case .timelapse:
            return (camera.isRecording ? "در حال ضبط تایم‌لپس… گوشی رو ثابت نگه دار" : "تایم‌لپس · هر نیم ثانیه یک فریم", dim)
        case .portrait:
            if finder.phase == .idle {
                let note = camera.depthSupported ? "بلور پس‌زمینه رو بعد از عکس تو ویرایشگر تنظیم کن" : "این دوربین عمق نمی‌گیرد"
                return (finder.message ?? "پرتره · " + note, dim)
            }
        case .photo:
            break
        }
        switch finder.phase {
        case .idle:
            return (finder.message ?? "دوربین رو سمت سوژه بگیر و ✦ رو بزن", dim)
        case .scanning:
            return ("در حال پیدا کردن سوژه…  \(finder.countdown)", accent)
        case .framing:
            return ("در حال تنظیم اندازه‌ی سوژه…", accent)
        case .guiding:
            if finder.lost { return ("سوژه گم شد، آروم برگرد سمتش", .orange) }
            guard let f = finder.focal, let t = finder.target else { return ("…", accent) }
            let rule = finder.rule?.title ?? ""
            let closer = finder.needsCloser ? " · نزدیک‌تر برو" : ""
            return ("\(rule) · " + directionText(focal: f, target: t) + closer, accent)
        case .locked:
            let rule = finder.rule?.title ?? ""
            if finder.needsCloser { return ("\(rule) ✓ · زوم دیجیتاله، برای کیفیت بهتر چند قدم نزدیک‌تر برو", .green) }
            return ("\(finder.label ?? "سوژه") روی \(rule) — بزن!", .green)
        }
    }

    private func directionText(focal f: CGPoint, target t: CGPoint) -> String {
        let dx = f.x - t.x
        let dy = f.y - t.y
        var parts: [String] = []
        if dx > 0.035 { parts.append("راست") } else if dx < -0.035 { parts.append("چپ") }
        if dy > 0.035 { parts.append("پایین") } else if dy < -0.035 { parts.append("بالا") }
        if parts.isEmpty { return "همین‌جا نگهش دار…" }
        return "گوشی رو کمی به " + parts.joined(separator: " و ") + " ببر"
    }

    // MARK: - Zoom

    /// iOS jumped to the ultra wide while the zoom says 1× or more: a close-up (macro) shot.
    private var isMacro: Bool {
        camera.position == .back && camera.lens == .auto &&
            camera.activeConstituent == .builtInUltraWideCamera && camera.displayZoom >= 0.95
    }

    private var isDigitalZoom: Bool {
        camera.zoomFactor > camera.qualityZoomLimit * 1.01
    }

    /// Index of the lens stop the current zoom is on (used for a haptic tick when crossing).
    private var currentStop: Int {
        let z = camera.displayZoom
        return camera.lensStops.lastIndex(where: { z >= $0 - 0.02 }) ?? 0
    }

    private var zoomBar: some View {
        let presets = camera.lensStops
        let current = camera.displayZoom
        return HStack(spacing: 8) {
            if camera.position == .back && camera.availableLenses.count > 1 && camera.mode != .slomo {
                Menu {
                    ForEach(camera.availableLenses) { l in
                        Button {
                            camera.setLens(l)
                        } label: {
                            if camera.lens == l {
                                Label(l.title, systemImage: "checkmark")
                            } else {
                                Text(l.title)
                            }
                        }
                    }
                } label: {
                    Text(camera.lens.short)
                        .font(.caption2.bold())
                        .foregroundStyle(camera.lens == .auto ? Color.white.opacity(0.8) : Color.black)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(camera.lens == .auto ? Color.white.opacity(0.1) : accent))
                }
            }
            ForEach(Array(presets.enumerated()), id: \.offset) { index, z in
                let next = index + 1 < presets.count ? presets[index + 1] : CGFloat.greatestFiniteMagnitude
                let active = current >= z - 0.02 && current < next - 0.02
                Button {
                    camera.setDisplayZoom(z)
                } label: {
                    Text(zoomLabel(active ? current : z) + "×")
                        .font(.caption2.bold())
                        .foregroundStyle(active ? accent : .white.opacity(0.8))
                        .frame(minWidth: 34, minHeight: 34)
                        .padding(.horizontal, active ? 2 : 0)
                        .background(Capsule().fill(Color.white.opacity(active ? 0.18 : 0.1)))
                }
            }
            if isDigitalZoom {
                Text("دیجیتال")
                    .font(.caption2.bold())
                    .foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange))
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isDigitalZoom)
    }

    private func zoomLabel(_ v: CGFloat) -> String {
        if v < 1 { return String(format: ".%d", Int((v * 10).rounded())) }
        if abs(v - v.rounded()) < 0.05 { return "\(Int(v.rounded()))" }
        return String(format: "%.1f", v)
    }

    // MARK: - Mode & bottom row

    private var modePicker: some View {
        HStack(spacing: 20) {
            ForEach(CaptureMode.allCases) { m in
                Button {
                    camera.setMode(m)
                } label: {
                    Text(m.title)
                        .font(.caption.bold())
                        .foregroundStyle(camera.mode == m ? accent : Color.white.opacity(0.6))
                }
                .disabled(camera.isRecording)
            }
        }
    }

    private var bottomRow: some View {
        HStack {
            Button {
                if let d = lastData, let r = EditRenderer(data: d) {
                    editSession = EditSession(renderer: r)
                }
            } label: {
                ZStack {
                    if let t = lastThumb {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.12)
                    }
                }
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            Spacer()

            Button(action: shutterTapped) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                    if camera.mode.records {
                        RoundedRectangle(cornerRadius: camera.isRecording ? 6 : 31)
                            .fill(Color.red)
                            .frame(width: camera.isRecording ? 30 : 62, height: camera.isRecording ? 30 : 62)
                    } else {
                        Circle().fill(Color.white).frame(width: 62, height: 62)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: camera.isRecording)
            }

            Spacer()

            aiButton
        }
        .padding(.horizontal, 28)
        .padding(.top, 4)
    }

    @ViewBuilder
    private var aiButton: some View {
        if !camera.mode.isPhoto {
            Color.clear.frame(width: 52, height: 52)
        } else {
            Button {
                switch finder.phase {
                case .idle, .locked:
                    finder.start()
                default:
                    finder.cancel()
                }
            } label: {
                Image(systemName: aiIcon)
                    .font(.title3.bold())
                    .foregroundStyle(finder.phase == .locked ? Color.black : (finder.phase == .idle ? accent : .white))
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(finder.phase == .locked ? accent : Color.white.opacity(0.14)))
            }
        }
    }

    private var aiIcon: String {
        switch finder.phase {
        case .idle: return "sparkles"
        case .locked: return "arrow.clockwise"
        default: return "xmark"
        }
    }

    // MARK: - Actions

    private func shutterTapped() {
        if camera.mode.records {
            camera.toggleRecording(rotationAngle: level.captureAngle)
            return
        }
        guard countdown == 0 else { return }
        if timerSeconds > 0 {
            countdown = timerSeconds
            tick()
        } else {
            takePhoto()
        }
    }

    private func tick() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            countdown -= 1
            if countdown > 0 {
                tick()
            } else {
                takePhoto()
            }
        }
    }

    private func takePhoto() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        camera.capturePhoto(rotationAngle: level.captureAngle)
        withAnimation(.easeOut(duration: 0.08)) { shutterFlash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            withAnimation(.easeIn(duration: 0.2)) { shutterFlash = false }
        }
    }

    private func handleCaptured(_ data: Data) {
        lastData = data
        lastThumb = ContentView.thumbnail(data)
        finder.cancel()
        if reviewAfterShot, let r = EditRenderer(data: data) {
            editSession = EditSession(renderer: r)
        } else {
            camera.savePhotoData(data)
        }
    }

    static func thumbnail(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 200
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func timeString(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }
}
