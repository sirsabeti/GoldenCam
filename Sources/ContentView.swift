import SwiftUI

struct ContentView: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var level = LevelModel()

    @State private var overlay: OverlayKind = .thirds
    @State private var variant = 0
    @State private var showLevel = true
    @State private var pinchStart: CGFloat?
    @State private var flash = false

    private let accent = Color.red

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if camera.permissionDenied {
                Text("دسترسی دوربین بسته است.\nاز Settings به GoldenCam اجازه بده.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .padding()
            } else {
                VStack(spacing: 14) {
                    Spacer(minLength: 0)
                    viewfinder
                    zoomBar
                    overlayPicker
                    controls
                }
                .padding(.bottom, 8)
            }

            if let t = camera.toast {
                VStack {
                    Text(t)
                        .font(.subheadline.bold())
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 50)
                    Spacer()
                }
                .transition(.opacity)
            }
        }
        .statusBarHidden(true)
        .onAppear {
            camera.start()
            level.start()
        }
    }

    // MARK: - Viewfinder

    private var viewfinder: some View {
        ZStack {
            CameraPreview(session: camera.session)

            CompositionOverlay(kind: overlay, variant: variant)
                .stroke(Color.white.opacity(0.85), lineWidth: 1)
                .shadow(color: .black.opacity(0.6), radius: 1)
                .allowsHitTesting(false)

            if showLevel && !level.isFlat {
                LevelIndicator(tilt: level.tilt, deviation: level.deviation)
            }

            if flash {
                Color.white.opacity(0.7).allowsHitTesting(false)
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            MagnifyGesture()
                .onChanged { value in
                    if pinchStart == nil { pinchStart = camera.zoomFactor }
                    camera.setZoom((pinchStart ?? camera.zoomFactor) * value.magnification)
                }
                .onEnded { _ in pinchStart = nil }
        )
    }

    // MARK: - Zoom

    private var zoomPresets: [CGFloat] {
        camera.hasUltraWide ? [0.5, 1, 2, 3] : [1, 2, 3]
    }

    private var zoomBar: some View {
        HStack(spacing: 10) {
            ForEach(zoomPresets, id: \.self) { z in
                let active = abs(camera.displayZoom - z) < 0.05
                Button {
                    camera.setDisplayZoom(z)
                } label: {
                    Text(z < 1 ? ".5" : "\(Int(z))x")
                        .font(.caption.bold())
                        .foregroundStyle(active ? accent : .white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
            }
            Text(String(format: "%.1fx", camera.displayZoom))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 44)
        }
    }

    // MARK: - Overlay picker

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
                            .foregroundStyle(overlay == kind ? Color.white : Color.white.opacity(0.75))
                            .background(
                                Capsule().fill(overlay == kind ? accent : Color.white.opacity(0.12))
                            )
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: - Bottom controls

    private var controls: some View {
        HStack {
            Button {
                variant = (variant + 1) % 4
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.title2)
                    .frame(width: 54, height: 54)
            }
            .foregroundStyle(overlay.hasVariants ? Color.white : Color.white.opacity(0.25))
            .disabled(!overlay.hasVariants)

            Spacer()

            Button(action: shoot) {
                ZStack {
                    Circle().stroke(Color.white, lineWidth: 4).frame(width: 76, height: 76)
                    Circle().fill(Color.white).frame(width: 62, height: 62)
                }
            }

            Spacer()

            Button {
                showLevel.toggle()
            } label: {
                Image(systemName: "level")
                    .font(.title2)
                    .frame(width: 54, height: 54)
            }
            .foregroundStyle(showLevel ? accent : Color.white)
        }
        .padding(.horizontal, 32)
    }

    private func shoot() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        camera.capture(rotationAngle: level.captureAngle)
        withAnimation(.easeOut(duration: 0.1)) { flash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            withAnimation(.easeIn(duration: 0.2)) { flash = false }
        }
    }
}
