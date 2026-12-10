import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import SwiftUI
import UIKit

enum EditFilter: String, CaseIterable, Identifiable {
    case original, clean, harbor, dusk, relic, mono
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

enum EditFrame: String, CaseIterable, Identifiable {
    case none, white, paper, specs, date
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "بدون"
        case .white: return "سفید"
        case .paper: return "کاغذی"
        case .specs: return "مشخصات"
        case .date: return "تاریخ"
        }
    }
    var icon: String {
        switch self {
        case .none: return "circle.slash"
        case .white: return "square"
        case .paper: return "rectangle.portrait"
        case .specs: return "text.below.photo"
        case .date: return "calendar"
        }
    }
}

/// Renders filters and frames for one photo.
final class EditRenderer {
    let data: Data
    private let full: CIImage
    private let small: CIImage
    private let tiny: CIImage
    private let model: String
    private let specsLine: String
    private let context = CIContext()
    /// Apple's portrait blur, built from the depth data embedded in the photo.
    private let depthFilter: CIFilter?
    private let smallScale: CGFloat
    let queue = DispatchQueue(label: "goldencam.editor")
    var hasDepth: Bool { depthFilter != nil }

    init?(data: Data) {
        guard let image = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        self.data = data
        full = image
        small = EditRenderer.scaled(image, maxSide: 1400)
        tiny = EditRenderer.scaled(image, maxSide: 180)
        smallScale = small.extent.width / max(image.extent.width, 1)
        let ctx = CIContext()
        depthFilter = ctx.depthBlurEffectFilter(forImageData: data,
                                                options: [CIImageOption.applyOrientationProperty: true])

        let props = image.properties
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
        model = tiff[kCGImagePropertyTIFFModel as String] as? String ?? "iPhone"

        var parts: [String] = []
        if let f = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? NSNumber {
            parts.append("\(f.intValue)mm")
        }
        if let n = exif[kCGImagePropertyExifFNumber as String] as? NSNumber {
            parts.append(String(format: "f/%.1f", n.doubleValue))
        }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? NSNumber, t.doubleValue > 0 {
            let v = t.doubleValue
            parts.append(v >= 0.5 ? String(format: "%.1fs", v) : "1/\(Int((1 / v).rounded()))s")
        }
        if let isos = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let iso = isos.first {
            parts.append("ISO\(iso.intValue)")
        }
        specsLine = parts.joined(separator: "   ")
    }

    // MARK: Output

    /// The photo with the portrait blur applied (blur 0 = none).
    private func base(_ fallback: CIImage, scale: CGFloat, blur: Float) -> CIImage {
        guard blur > 0, let f = depthFilter else { return fallback }
        f.setValue(blur, forKey: "inputAperture")
        f.setValue(scale, forKey: "inputScaleFactor")
        guard let out = f.outputImage else { return fallback }
        let moved = out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
        return moved.cropped(to: CGRect(origin: .zero, size: fallback.extent.size))
    }

    func preview(filter: EditFilter, frame: EditFrame, blur: Float = 0) -> UIImage? {
        let source = base(small, scale: smallScale, blur: blur)
        let img = EditRenderer.apply(filter, to: source)
        guard let cg = context.createCGImage(img, from: source.extent) else { return nil }
        return compose(cg, frame: frame)
    }

    func thumbnail(filter: EditFilter) -> UIImage? {
        let img = EditRenderer.apply(filter, to: tiny)
        guard let cg = context.createCGImage(img, from: tiny.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    func export(filter: EditFilter, frame: EditFrame, blur: Float = 0) -> Data? {
        if filter == .original && frame == .none && blur == 0 { return data }
        let img = EditRenderer.apply(filter, to: base(full, scale: 1, blur: blur))
        let cs = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = context.createCGImage(img, from: full.extent, format: .RGBA8, colorSpace: cs) else { return nil }
        return compose(cg, frame: frame).jpegData(compressionQuality: 0.93)
    }

    // MARK: Filters

    static func apply(_ filter: EditFilter, to input: CIImage) -> CIImage {
        let e = input.extent
        var img = input
        switch filter {
        case .original:
            return input
        case .clean:
            for f in img.autoAdjustmentFilters(options: [.redEye: false]) {
                f.setValue(img, forKey: kCIInputImageKey)
                if let o = f.outputImage { img = o }
            }
            let v = CIFilter.vibrance()
            v.inputImage = img
            v.amount = 0.25
            img = v.outputImage ?? img
        case .harbor:
            img = temperature(img, target: 5200)
            img = colorControls(img, saturation: 1.05, contrast: 1.08, brightness: 0)
        case .dusk:
            img = temperature(img, target: 8200)
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = img
            hs.highlightAmount = 0.8
            hs.shadowAmount = 0.25
            img = hs.outputImage ?? img
            img = vignette(img, extent: e, intensity: 0.5)
        case .relic:
            let t = CIFilter.photoEffectTransfer()
            t.inputImage = img
            img = t.outputImage ?? img
            img = colorControls(img, saturation: 0.85, contrast: 0.92, brightness: 0.02)
            img = vignette(img, extent: e, intensity: 0.7)
        case .mono:
            let n = CIFilter.photoEffectNoir()
            n.inputImage = img
            img = n.outputImage ?? img
        }
        return img.cropped(to: e)
    }

    private static func temperature(_ img: CIImage, target: CGFloat) -> CIImage {
        let t = CIFilter.temperatureAndTint()
        t.inputImage = img
        t.neutral = CIVector(x: 6500, y: 0)
        t.targetNeutral = CIVector(x: target, y: 0)
        return t.outputImage ?? img
    }

    private static func colorControls(_ img: CIImage, saturation: Float, contrast: Float, brightness: Float) -> CIImage {
        let c = CIFilter.colorControls()
        c.inputImage = img
        c.saturation = saturation
        c.contrast = contrast
        c.brightness = brightness
        return c.outputImage ?? img
    }

    private static func vignette(_ img: CIImage, extent e: CGRect, intensity: Float) -> CIImage {
        let v = CIFilter.vignetteEffect()
        v.inputImage = img
        v.center = CGPoint(x: e.midX, y: e.midY)
        v.radius = Float(max(e.width, e.height) * 0.6)
        v.intensity = intensity
        return v.outputImage ?? img
    }

    private static func scaled(_ img: CIImage, maxSide: CGFloat) -> CIImage {
        let e = img.extent
        let s = min(1, maxSide / max(e.width, e.height))
        let out = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    }

    // MARK: Frames

    private func compose(_ cg: CGImage, frame: EditFrame) -> UIImage {
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        let s = min(w, h)
        let photo = UIImage(cgImage: cg)

        var top: CGFloat = 0, side: CGFloat = 0, bottom: CGFloat = 0
        var background = UIColor.white
        switch frame {
        case .none, .date:
            break
        case .white:
            top = s * 0.04; side = s * 0.04; bottom = s * 0.04
        case .paper:
            top = s * 0.06; side = s * 0.06; bottom = s * 0.2
            background = UIColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
        case .specs:
            top = s * 0.04; side = s * 0.04; bottom = s * 0.15
        }
        if frame == .none { return photo }

        let size = CGSize(width: w + side * 2, height: h + top + bottom)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            background.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            photo.draw(in: CGRect(x: side, y: top, width: w, height: h))

            switch frame {
            case .specs:
                let gray = UIColor(white: 0.45, alpha: 1)
                let line1 = NSMutableAttributedString(
                    string: "Shot on ",
                    attributes: [.font: UIFont.systemFont(ofSize: s * 0.032), .foregroundColor: gray])
                line1.append(NSAttributedString(
                    string: model,
                    attributes: [.font: UIFont.systemFont(ofSize: s * 0.032, weight: .bold), .foregroundColor: UIColor.black]))
                let line2 = NSAttributedString(
                    string: specsLine,
                    attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: s * 0.022, weight: .regular),
                                 .foregroundColor: gray])
                let y = top + h + bottom * 0.28
                let s1 = line1.size()
                line1.draw(at: CGPoint(x: (size.width - s1.width) / 2, y: y))
                let s2 = line2.size()
                line2.draw(at: CGPoint(x: (size.width - s2.width) / 2, y: y + s1.height * 1.25))
            case .paper:
                let text = NSAttributedString(
                    string: "GoldenCam",
                    attributes: [.font: UIFont.italicSystemFont(ofSize: s * 0.035),
                                 .foregroundColor: UIColor(white: 0.35, alpha: 1)])
                let ts = text.size()
                text.draw(at: CGPoint(x: (size.width - ts.width) / 2, y: top + h + (bottom - ts.height) / 2))
            case .date:
                let f = DateFormatter()
                f.locale = Locale(identifier: "en_US_POSIX")
                f.dateFormat = "''yy MM dd"
                let shadow = NSShadow()
                shadow.shadowColor = UIColor(red: 1, green: 0.35, blue: 0, alpha: 0.9)
                shadow.shadowBlurRadius = s * 0.012
                let text = NSAttributedString(
                    string: f.string(from: Date()),
                    attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: s * 0.045, weight: .semibold),
                                 .foregroundColor: UIColor(red: 1, green: 0.6, blue: 0.2, alpha: 1),
                                 .shadow: shadow])
                let ts = text.size()
                text.draw(at: CGPoint(x: size.width - ts.width - s * 0.06, y: size.height - ts.height - s * 0.06))
            default:
                break
            }
        }
    }
}

// MARK: - Editor screen

struct PhotoEditorView: View {
    let renderer: EditRenderer
    let accent: Color
    let onSave: (Data) -> Void
    let onDiscard: () -> Void

    @State private var filter: EditFilter = .original
    @State private var frame: EditFrame = .none
    @State private var preview: UIImage?
    @State private var thumbs: [EditFilter: UIImage] = [:]
    @State private var busy = false
    @State private var renderID = 0
    @State private var blur: Float = 0

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 14) {
                ZStack {
                    if let preview {
                        Image(uiImage: preview)
                            .resizable()
                            .scaledToFit()
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 16)
                .padding(.top, 8)

                if renderer.hasDepth {
                    HStack(spacing: 10) {
                        Image(systemName: "f.cursive")
                        Text("پرتره").font(.caption.bold())
                        Slider(value: Binding(get: { Double(blur) }, set: { blur = Float($0) }),
                               in: 0...16, step: 0.5) { editing in
                            if !editing { refresh() }
                        }
                        .tint(accent)
                        Text(blur == 0 ? "خاموش" : String(format: "%.1f", blur))
                            .font(.caption.monospacedDigit())
                            .frame(width: 40)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                }
                filterRow
                frameRow

                HStack {
                    Button(action: onDiscard) {
                        Image(systemName: "trash")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(width: 48, height: 48)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    Spacer()
                    Button(action: save) {
                        HStack(spacing: 6) {
                            if busy {
                                ProgressView().tint(.black)
                            } else {
                                Image(systemName: "checkmark")
                            }
                            Text("ذخیره").bold()
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 22).padding(.vertical, 12)
                        .background(Capsule().fill(accent))
                    }
                    .disabled(busy)
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 8)
        }
        .statusBarHidden(true)
        .onAppear {
            if renderer.hasDepth { blur = 5 }
            refresh()
            makeThumbs()
        }
        .onChange(of: filter) { _, _ in refresh() }
        .onChange(of: frame) { _, _ in refresh() }
    }

    private var filterRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(EditFilter.allCases) { f in
                    Button {
                        filter = f
                    } label: {
                        VStack(spacing: 4) {
                            ZStack {
                                if let t = thumbs[f] {
                                    Image(uiImage: t).resizable().scaledToFill()
                                } else {
                                    Color.white.opacity(0.1)
                                }
                            }
                            .frame(width: 62, height: 62)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(filter == f ? accent : Color.clear, lineWidth: 2))
                            Text(f.title)
                                .font(.caption2.bold())
                                .foregroundStyle(filter == f ? accent : .white.opacity(0.7))
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var frameRow: some View {
        HStack(spacing: 18) {
            ForEach(EditFrame.allCases) { f in
                Button {
                    frame = f
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: f.icon)
                            .font(.title3)
                            .frame(width: 40, height: 32)
                            .background(RoundedRectangle(cornerRadius: 6)
                                .fill(frame == f ? accent.opacity(0.25) : Color.white.opacity(0.08)))
                        Text(f.title).font(.caption2)
                    }
                    .foregroundStyle(frame == f ? accent : .white.opacity(0.75))
                }
            }
        }
    }

    private func refresh() {
        renderID += 1
        let id = renderID
        let f = filter
        let fr = frame
        let b = blur
        let r = renderer
        r.queue.async {
            let img = r.preview(filter: f, frame: fr, blur: b)
            DispatchQueue.main.async {
                if id == renderID { preview = img }
            }
        }
    }

    private func makeThumbs() {
        let r = renderer
        r.queue.async {
            var result: [EditFilter: UIImage] = [:]
            for f in EditFilter.allCases {
                if let t = r.thumbnail(filter: f) { result[f] = t }
            }
            DispatchQueue.main.async { thumbs = result }
        }
    }

    private func save() {
        busy = true
        let f = filter
        let fr = frame
        let b = blur
        let r = renderer
        r.queue.async {
            let data = r.export(filter: f, frame: fr, blur: b)
            DispatchQueue.main.async {
                busy = false
                if let data { onSave(data) } else { onDiscard() }
            }
        }
    }
}
