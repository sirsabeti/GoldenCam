import SwiftUI

struct SettingsSheet: View {
    @ObservedObject var camera: CameraModel
    @Binding var overlayColorRaw: String
    @Binding var showLevel: Bool
    @Binding var reviewAfterShot: Bool
    @Binding var proMode: Bool
    @Binding var smartLight: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("ویرایشگر بعد از هر عکس", isOn: $reviewAfterShot)
                    Toggle("نور و فوکوس روی سوژه‌ی هوش مصنوعی", isOn: $smartLight)
                    Toggle("کنترل‌های حرفه‌ای (ISO، شاتر، فوکوس…)", isOn: $proMode)
                    Toggle("ماکروی خودکار (نزدیک شدن ← لنز فوق‌عریض)", isOn: Binding(get: { camera.autoMacro },
                                                                                   set: { camera.setAutoMacro($0) }))
                } header: {
                    Text("کلی")
                } footer: {
                    Text("کنترل‌های حرفه‌ای با دکمه‌ی خورشید بالای صفحه باز می‌شوند. اگه ماکروی خودکار خاموش باشه، لنزها فقط در نقطه‌های ثابت زوم عوض می‌شوند.")
                }

                Section("عکس") {
                    Picker("فرمت", selection: Binding(get: { camera.photoFormat },
                                                     set: { camera.setPhotoFormat($0) })) {
                        ForEach(PhotoFormat.allCases.filter { $0 != .raw || camera.rawSupported }) { f in
                            Text(f.title).tag(f)
                        }
                    }
                    Picker("رزولوشن", selection: $camera.selectedMegapixels) {
                        ForEach(camera.availableMegapixels, id: \.self) { mp in
                            Text("\(mp) مگاپیکسل").tag(mp)
                        }
                    }
                    Picker("پردازش", selection: $camera.quality) {
                        ForEach(PhotoQuality.allCases) { q in
                            Text(q.title).tag(q)
                        }
                    }
                }

                Section("ویدیو") {
                    Picker("کیفیت", selection: Binding(get: { camera.videoResolution },
                                                      set: { camera.setVideo(resolution: $0, fps: camera.videoFPS) })) {
                        ForEach(VideoResolution.allCases) { r in
                            Text(r.title).tag(r)
                        }
                    }
                    Picker("فریم‌ریت", selection: Binding(get: { camera.videoFPS },
                                                         set: { camera.setVideo(resolution: camera.videoResolution, fps: $0) })) {
                        ForEach([24, 30, 60], id: \.self) { fps in
                            Text("\(fps) fps").tag(fps)
                        }
                    }
                    Toggle("لرزشگیر", isOn: Binding(get: { camera.stabilization },
                                                    set: { camera.setStabilization($0) }))
                }

                Section("نمایش") {
                    Picker("رنگ خطوط کادر", selection: $overlayColorRaw) {
                        ForEach(OverlayColor.allCases) { c in
                            Text(c.title).tag(c.rawValue)
                        }
                    }
                    Toggle("تراز افق", isOn: $showLevel)
                }
            }
            .navigationTitle("تنظیمات")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("بستن") { dismiss() }
                }
            }
        }
        .environment(\.layoutDirection, .rightToLeft)
    }
}
