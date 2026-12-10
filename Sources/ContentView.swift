import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var level = LevelModel()
    @StateObject private var ai = AIAnalyzer()

    @State private var overlay: OverlayKind = .thirds
    @State private var variant = 0
    @AppStorage("overlayColor") private var overlayColorRaw = OverlayColor.white.rawValue
    @AppStorage("showLevel") private var showLevel = true

    @State private var pinchStart: CGFloat?
    @State private var shutterFlash = false
    @State private var showSettings = false
    @State private var showPro = false
    @State private var proControl: ProControl = .ev
    @State private var timerSeconds = 0
    @State private var countdown = 0
    @State private var focusPoint: CGPoint?
    @State private var lastAutoZoom = Date.distantPast
    @State private var lastLightTime = Date.distantPast
    @State private var lastLightPoint: CGPoint?

    private let accent = Color.red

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
                VStack(spacing: 10) {
                    topBar
                    viewfinder
                        .frame(maxHeight: .infinity)
                    overlayPicker
                    modePicker
                    controls
                }
                .padding(.bottom, 6)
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
            SettingsSheet(camera: camera, ai: ai, overlayColorRaw: $overlayColorRaw, showLevel: $showLevel)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            camera.start()
            camera.attachAnalyzer(ai)
            level.start()
            ai.setUsePhi(overlay.prefersPhi)
        }
        .onChange(of: overlay) { _, newValue in
            ai.setUsePhi(newValue.prefersPhi)
        }
        .onChange(of: camera.position) { _, newValue in
            ai.setMirrored(newValue == .front)
        }
        .onChange(of: camera.mode) { _, newValue in
            if newValue == .video { ai.enabled = false }
        }
        .onReceive(ai.$advice) { advice in
            handleAdvice(advice)
        }
    }

    // MARK: - Top bar

    private var topBar: some View {
        HStack(spacing: 16) {
            iconButton(camera.flash.icon, active: camera.flash != .off) {
                camera.flash = camera.flash.next
            }
            Button {
                timerSeconds = timerSeconds == 0 ? 3 : (timerSeconds == 3 ? 10 : 0)
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "timer")
                    if timerSeconds > 0 { Text("\(timerSeconds)").font(.caption.bold()) }
                }
                .font(.title3)
                .foregroundStyle(timerSeconds > 0 ? accent : .white)
                .frame(minWidth: 36, minHeight: 36)
            }

            Spacer()

            if camera.isRecording {
                Text(timeString(camera.recordingSeconds))
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.red))
            } else {
                Button {
                    if camera.mode == .video {
                        camera.showToast("دستیار هوش مصنوعی در حالت عکس فعال است")
                    } else {
                        ai.enabled.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                        Text("AI").font(.subheadline.bold())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(ai.enabled ? accent : Color.white.opacity(0.15)))
                }
            }

            Spacer()

            iconButton("camera.aperture", active: showPro) {
                withAnimation(.easeOut(duration: 0.2)) { showPro.toggle() }
            }
            iconButton("gearshape", active: false) {
                showSettings = true
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
    }

    private func iconButton(_ name: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.title3)
                .foregroundStyle(active ? accent : .white)
                .frame(width: 36, height: 36)
        }
    }

    // MARK: - Viewfinder

    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: camera.session, onLayer: { layer in
                camera.previewLayer = layer
            })

            // Gesture layer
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
                        .onEnded { value in
                            tapToFocus(value.location)
                        }
                )

            CompositionOverlay(kind: overlay, variant: variant)
                .stroke(overlayColor.opacity(0.85), lineWidth: 1)
                .shadow(color: .black.opacity(0.6), radius: 1)
                .allowsHitTesting(false)

            if ai.enabled, camera.mode == .photo, let advice = ai.advice {
                AIOverlay(advice: advice, levelDeviation: level.deviation)
            }

            if showLevel && !level.isFlat {
                LevelIndicator(tilt: level.tilt, deviation: level.deviation)
            }

            if let fp = focusPoint {
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.yellow, lineWidth: 1.5)
                    .frame(width: 70, height: 70)
                    .position(fp)
                    .allowsHitTesting(false)
            }

            if shutterFlash {
                Color.white.opacity(0.7).allowsHitTesting(false)
            }

            VStack {
                Spacer()
                if showPro {
                    ProPanel(camera: camera, selected: $proControl)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    zoomBar
                }
            }
            .padding(.bottom, 10)
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
    }

    private func tapToFocus(_ location: CGPoint) {
        camera.setPointOfInterest(layerPoint: location)
        withAnimation(.easeOut(duration: 0.15)) { focusPoint = location }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation { if focusPoint == location { focusPoint = nil } }
        }
    }

    // MARK: - Zoom

    private var zoomPresets: [CGFloat] {
        if camera.position == .front { return [1, 2] }
        return camera.hasUltraWide ? [0.5, 1, 2, 3, 5] : [1, 2, 3, 5]
    }

    private var zoomBar: some View {
        HStack(spacing: 8) {
            ForEach(zoomPresets, id: \.self) { z in
                let active = abs(camera.displayZoom - z) < 0.05
                Button {
                    camera.setDisplayZoom(z)
                } label: {
                    Text(z < 1 ? ".5" : "\(Int(z))x")
                        .font(.caption.bold())
                        .foregroundStyle(active ? accent : .white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.black.opacity(0.45)))
                }
            }
            Text(String(format: "%.1fx", camera.displayZoom))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Capsule().fill(Color.black.opacity(0.45)))
        }
    }

    // MARK: - Overlay & mode pickers

    private var overlayPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(OverlayKind.allCases) { kind in
                    Button {
                        overlay = kind
                        variant = 0
                    } label: {
                        Text(kind.title)
                            .font(.footnote.bold())
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .foregroundStyle(.white.opacity(overlay == kind ? 1 : 0.75))
                            .background(Capsule().fill(overlay == kind ? accent : Color.white.opacity(0.12)))
                    }
                }
            }
            .padding(.horizontal)
        }
        .frame(height: 34)
    }

    private var modePicker: some View {
        HStack(spacing: 28) {
            ForEach(CaptureMode.allCases) { m in
                Button {
                    camera.setMode(m)
                } label: {
                    Text(m.title)
                        .font(.subheadline.bold())
                        .foregroundStyle(camera.mode == m ? Color.yellow : Color.white.opacity(0.7))
                }
                .disabled(camera.isRecording)
            }
        }
    }

    // MARK: - Bottom controls

    private var controls: some View {
        HStack {
            Button {
                variant = (variant + 1) % max(overlay.variantCount, 1)
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.title3)
                    if let label = overlay.variantLabel(variant) {
                        Text(label).font(.caption2.bold())
                    }
                }
                .frame(width: 56, height: 56)
            }
            .foregroundStyle(overlay.hasVariants ? Color.white : Color.white.opacity(0.25))
            .disabled(!overlay.hasVariants)

            Spacer()

            Button(action: shutterTapped) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                    if camera.mode == .video {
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

            Button {
                camera.flipCamera()
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.title2)
                    .frame(width: 56, height: 56)
            }
            .foregroundStyle(.white)
            .disabled(camera.isRecording)
        }
        .padding(.horizontal, 28)
    }

    // MARK: - Actions

    private func shutterTapped() {
        if camera.mode == .video {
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
        let crop = ai.enabled ? ai.advice?.crop : nil
        camera.capturePhoto(rotationAngle: level.captureAngle, smartCrop: crop)
        withAnimation(.easeOut(duration: 0.1)) { shutterFlash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeIn(duration: 0.2)) { shutterFlash = false }
        }
    }

    /// Auto zoom and face-priority exposure driven by the AI assistant.
    private func handleAdvice(_ advice: CompositionAdvice?) {
        guard let advice, ai.enabled, camera.mode == .photo, pinchStart == nil else { return }
        let now = Date()

        if ai.autoZoom,
           abs(advice.zoomSuggestion - 1) > 0.15,
           now.timeIntervalSince(lastAutoZoom) > 1.5 {
            lastAutoZoom = now
            camera.setZoom(camera.zoomFactor * advice.zoomSuggestion, ramp: true)
        }

        if ai.smartLight, !camera.manualExposure, let face = advice.faceCenter,
           now.timeIntervalSince(lastLightTime) > 0.7 {
            let moved = lastLightPoint.map { hypot(face.x - $0.x, face.y - $0.y) > 0.03 } ?? true
            if moved {
                lastLightPoint = face
                lastLightTime = now
                camera.setPointOfInterest(normalized: face, exposureOnly: true)
            }
        }
    }

    private func timeString(_ s: Int) -> String {
        String(format: "%02d:%02d", s / 60, s % 60)
    }
}
