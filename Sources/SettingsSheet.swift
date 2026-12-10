import SwiftUI

struct SettingsSheet: View {
    @ObservedObject var camera: CameraModel
    @ObservedObject var ai: AIAnalyzer
    @Binding var overlayColorRaw: String
    @Binding var showLevel: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("دستیار کادربندی زنده", isOn: $ai.enabled)
                    Toggle("زوم خودکار", isOn: $ai.autoZoom)
                    Toggle("نور هوشمند (نوردهی روی چهره)", isOn: $ai.smartLight)
                    Toggle("ذخیره نسخه کراپ هوشمند", isOn: $camera.saveSmartCrop)
                    Toggle("بهبود خودکار نور و رنگ", isOn: $camera.autoEnhance)
                } header: {
                    Text("هوش مصنوعی")
                } footer: {
                    Text("همه روی خود گوشی اجرا می‌شود. کراپ هوشمند فقط در عکس عمودی با دوربین پشت ذخیره می‌شود و عکس اصلی هم می‌ماند.")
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
