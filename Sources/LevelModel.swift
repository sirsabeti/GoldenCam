import CoreMotion
import SwiftUI

/// Reads gravity to show a horizon level and to know how the phone is held.
final class LevelModel: ObservableObject {
    private let manager = CMMotionManager()

    /// Phone rotation in degrees (0 = upright portrait, -90 / 90 = landscape).
    @Published var tilt: Double = 0
    /// Distance from the nearest straight orientation, in degrees.
    @Published var deviation: Double = 0
    /// Phone lying flat: the level is meaningless.
    @Published var isFlat = false
    /// Rotation to apply to the captured photo.
    @Published var captureAngle: CGFloat = 90

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let self, let g = motion?.gravity else { return }
            self.isFlat = abs(g.z) > 0.85
            let t = atan2(g.x, -g.y) * 180 / .pi
            self.tilt = t
            self.deviation = t - (t / 90).rounded() * 90
            if g.x < -0.6 {
                self.captureAngle = 0
            } else if g.x > 0.6 {
                self.captureAngle = 180
            } else {
                self.captureAngle = 90
            }
        }
    }
}

struct LevelIndicator: View {
    let tilt: Double
    let deviation: Double

    var body: some View {
        let ok = abs(deviation) < 1
        ZStack {
            // Fixed reference marks (follow the phone's orientation)
            HStack(spacing: 150) {
                Rectangle().frame(width: 18, height: 2)
                Rectangle().frame(width: 18, height: 2)
            }
            .foregroundStyle(Color.white.opacity(0.7))
            .rotationEffect(.degrees(-(tilt - deviation)))

            // Line that stays parallel to the real horizon
            Rectangle()
                .fill(ok ? Color.green : Color.yellow)
                .frame(width: 140, height: 2)
                .rotationEffect(.degrees(-tilt))

            Text(String(format: "%.0f°", abs(deviation)))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(ok ? Color.green : Color.yellow)
                .offset(y: 18)
        }
        .allowsHitTesting(false)
    }
}
