import SwiftUI

enum ProControl: String, CaseIterable, Identifiable {
    case ev, iso, shutter, wb, focus
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ev: return "نور EV"
        case .iso: return "ISO"
        case .shutter: return "شاتر"
        case .wb: return "دمای رنگ"
        case .focus: return "فوکوس"
        }
    }
}

/// Manual camera controls shown over the bottom of the viewfinder.
struct ProPanel: View {
    @ObservedObject var camera: CameraModel
    @Binding var selected: ProControl

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(ProControl.allCases) { c in
                    Button {
                        selected = c
                    } label: {
                        Text(c.title)
                            .font(.caption2.bold())
                            .lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Capsule().fill(selected == c ? Color.yellow : Color.white.opacity(0.15)))
                            .foregroundStyle(.white)
                    }
                }
            }
            control
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.6)))
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private var control: some View {
        switch selected {
        case .ev:
            row(value: String(format: "%+.1f", camera.exposureBias),
                isAuto: abs(camera.exposureBias) < 0.05,
                autoAction: { camera.setBias(0) }) {
                Slider(value: Binding(get: { Double(camera.exposureBias) },
                                      set: { camera.setBias(Float($0)) }),
                       in: Double(camera.minBias)...Double(camera.maxBias))
            }
        case .iso:
            if camera.canManualExposure {
                row(value: camera.manualExposure ? "\(Int(camera.iso))" : "خودکار",
                    isAuto: !camera.manualExposure,
                    autoAction: { camera.setManualExposure(false) }) {
                    Slider(value: Binding(get: { Double(camera.iso) },
                                          set: { v in
                                              if !camera.manualExposure { camera.setManualExposure(true) }
                                              camera.setISO(Float(v))
                                          }),
                           in: Double(camera.minISO)...Double(camera.maxISO))
                }
            } else {
                unsupported
            }
        case .shutter:
            if camera.canManualExposure {
                row(value: camera.manualExposure ? shutterText(camera.shutter) : "خودکار",
                    isAuto: !camera.manualExposure,
                    autoAction: { camera.setManualExposure(false) }) {
                    Slider(value: Binding(get: { shutterToSlider(camera.shutter) },
                                          set: { t in
                                              if !camera.manualExposure { camera.setManualExposure(true) }
                                              camera.setShutter(sliderToShutter(t))
                                          }),
                           in: 0...1)
                }
            } else {
                unsupported
            }
        case .wb:
            if camera.canManualWB {
                row(value: camera.manualWB ? "\(Int(camera.temperature))K" : "خودکار",
                    isAuto: !camera.manualWB,
                    autoAction: { camera.setManualWB(false) }) {
                    Slider(value: Binding(get: { Double(camera.temperature) },
                                          set: { v in
                                              if !camera.manualWB { camera.setManualWB(true) }
                                              camera.setTemperature(Float(v))
                                          }),
                           in: 2500...8000)
                }
            } else {
                unsupported
            }
        case .focus:
            if camera.canManualFocus {
                row(value: camera.manualFocus ? String(format: "%.2f", camera.lensPosition) : "خودکار",
                    isAuto: !camera.manualFocus,
                    autoAction: { camera.setManualFocus(false) }) {
                    HStack(spacing: 4) {
                        Image(systemName: "flower").font(.caption2)
                        Slider(value: Binding(get: { Double(camera.lensPosition) },
                                              set: { v in
                                                  if !camera.manualFocus { camera.setManualFocus(true) }
                                                  camera.setLensPosition(Float(v))
                                              }),
                               in: 0...1)
                        Image(systemName: "mountain.2").font(.caption2)
                    }
                }
            } else {
                unsupported
            }
        }
    }

    private var unsupported: some View {
        Text("این لنز تنظیم دستی این گزینه را پشتیبانی نمی‌کند")
            .font(.caption)
            .foregroundStyle(.white.opacity(0.8))
            .frame(height: 30)
    }

    private func row<C: View>(value: String,
                              isAuto: Bool,
                              autoAction: @escaping () -> Void,
                              @ViewBuilder content: () -> C) -> some View {
        HStack(spacing: 10) {
            Button(action: autoAction) {
                Text("AUTO")
                    .font(.caption2.bold())
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(Capsule().fill(isAuto ? Color.yellow : Color.white.opacity(0.2)))
            }
            content()
                .tint(.yellow)
            Text(value)
                .font(.caption.monospacedDigit())
                .frame(width: 58)
        }
        .foregroundStyle(.white)
    }

    // Shutter slider is logarithmic
    private func sliderToShutter(_ t: Double) -> Double {
        let lo = max(camera.minShutter, 1e-6), hi = max(camera.maxShutter, lo * 2)
        return lo * pow(hi / lo, t)
    }

    private func shutterToSlider(_ s: Double) -> Double {
        let lo = max(camera.minShutter, 1e-6), hi = max(camera.maxShutter, lo * 2)
        let t = log(max(s, lo) / lo) / log(hi / lo)
        return min(max(t, 0), 1)
    }

    private func shutterText(_ s: Double) -> String {
        if s >= 0.5 { return String(format: "%.1fs", s) }
        return "1/\(Int((1 / s).rounded()))"
    }
}
