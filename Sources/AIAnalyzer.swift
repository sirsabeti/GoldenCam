import AVFoundation
import SwiftUI
import Vision

/// Result of one analysis. All geometry is normalized to the viewfinder (0...1, top-left origin).
struct CompositionAdvice: Equatable {
    var kind: String
    var subject: CGRect
    var focal: CGPoint
    var faceCenter: CGPoint?
    var target: CGPoint
    var crop: CGRect
    /// Multiply the current zoom by this to get a better subject size (1 = fine).
    var zoomSuggestion: CGFloat
    var positionScore: Double
    var fillScore: Double
}

/// Live composition assistant: finds the subject on device with Apple Vision
/// (faces, people, attention saliency) and works out where it should sit in the frame.
final class AIAnalyzer: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published var advice: CompositionAdvice?
    @Published var enabled = false {
        didSet {
            setConfig { $0.enabled = enabled }
            if !enabled { advice = nil }
        }
    }
    @Published var autoZoom = false
    @Published var smartLight = true

    private struct Config {
        var enabled = false
        var mirrored = false
        var usePhi = false
    }

    private var config = Config()
    private let lock = NSLock()

    // Used only on the frame queue
    private var lastRun: CFAbsoluteTime = 0
    private var previous: CompositionAdvice?
    private var misses = 0
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let humanRequest: VNDetectHumanRectanglesRequest = {
        let r = VNDetectHumanRectanglesRequest()
        r.upperBodyOnly = false
        return r
    }()
    private let saliencyRequest = VNGenerateAttentionBasedSaliencyImageRequest()

    func setMirrored(_ m: Bool) { setConfig { $0.mirrored = m } }
    func setUsePhi(_ p: Bool) { setConfig { $0.usePhi = p } }

    private func setConfig(_ change: (inout Config) -> Void) {
        lock.lock()
        change(&config)
        lock.unlock()
    }

    private func readConfig() -> Config {
        lock.lock()
        defer { lock.unlock() }
        return config
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let cfg = readConfig()
        guard cfg.enabled else {
            previous = nil
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastRun >= 0.18 else { return }
        lastRun = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Back camera frames arrive rotated; .right makes them upright portrait.
        let orientation: CGImagePropertyOrientation = cfg.mirrored ? .leftMirrored : .right
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([faceRequest, humanRequest, saliencyRequest])
        } catch {
            return
        }

        var result = analyze(usePhi: cfg.usePhi)
        if result == nil {
            misses += 1
            if misses < 4 { result = previous } // avoid flicker
        } else {
            misses = 0
            result = smooth(result!)
        }
        previous = result
        let final = result
        DispatchQueue.main.async {
            if self.enabled { self.advice = final }
        }
    }

    // MARK: Analysis

    private func analyze(usePhi: Bool) -> CompositionAdvice? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let faces = (faceRequest.results ?? []).map { flip($0.boundingBox) }
        let humans = (humanRequest.results ?? []).map { flip($0.boundingBox) }
        let salient = (saliencyRequest.results?.first?.salientObjects ?? []).map { flip($0.boundingBox) }

        var subject: CGRect
        var focal: CGPoint
        var faceCenter: CGPoint?
        var kind: String
        var fill: CGFloat
        var desiredFill: CGFloat

        if let face = faces.max(by: { area($0) < area($1) }) {
            let center = CGPoint(x: face.midX, y: face.midY)
            faceCenter = center
            focal = CGPoint(x: face.midX, y: face.minY + face.height * 0.4) // eye line
            if let body = humans.first(where: { $0.contains(center) }) {
                subject = body.union(face)
            } else {
                subject = CGRect(x: face.midX - face.width * 1.5,
                                 y: face.minY - face.height * 0.3,
                                 width: face.width * 3,
                                 height: face.height * 4).intersection(unit)
            }
            kind = "چهره"
            fill = subject.height
            desiredFill = 0.6
        } else if let body = humans.max(by: { area($0) < area($1) }) {
            subject = body
            focal = CGPoint(x: body.midX, y: body.minY + body.height * 0.12)
            kind = "آدم"
            fill = body.height
            desiredFill = 0.65
        } else if let first = salient.first {
            subject = salient.dropFirst().reduce(first) { $0.union($1) }
            focal = CGPoint(x: subject.midX, y: subject.midY)
            kind = "سوژه"
            fill = sqrt(subject.width * subject.height)
            desiredFill = 0.5
        } else {
            return nil
        }
        if subject.isNull || subject.isEmpty { return nil }

        // Power points of the chosen grid
        let a: CGFloat = usePhi ? 0.382 : 1.0 / 3.0
        var targets = [CGPoint(x: a, y: a), CGPoint(x: 1 - a, y: a),
                       CGPoint(x: a, y: 1 - a), CGPoint(x: 1 - a, y: 1 - a)]
        if kind != "سوژه" { targets = targets.filter { $0.y < 0.5 } } // eyes on the upper line
        guard let target = targets.min(by: { dist($0, focal) < dist($1, focal) }) else { return nil }

        // Size: how much to zoom so the subject fills the frame well
        var ratio = desiredFill / max(fill, 0.01)
        ratio = min(max(ratio, 0.5), 4)
        let edges = [abs(subject.minX - 0.5), abs(subject.maxX - 0.5),
                     abs(subject.minY - 0.5), abs(subject.maxY - 0.5)]
        let fitLimit = 0.5 / max(edges.max() ?? 0.5, 0.05) * 0.95
        if ratio > 1 { ratio = min(ratio, max(1, fitLimit)) }
        let zoom: CGFloat = abs(ratio - 1) < 0.12 ? 1 : ratio

        // Smart crop: same aspect as the frame, focal point on the power point
        var w: CGFloat = ratio > 1 ? 1 / ratio : 1
        w = min(w,
                focal.x / target.x,
                (1 - focal.x) / (1 - target.x),
                focal.y / target.y,
                (1 - focal.y) / (1 - target.y))
        w = max(w, subject.width * 1.05, subject.height * 1.05, 0.45)
        w = min(w, 1)
        let cx = min(max(focal.x - target.x * w, 0), 1 - w)
        let cy = min(max(focal.y - target.y * w, 0), 1 - w)
        let crop = CGRect(x: cx, y: cy, width: w, height: w)

        let d = dist(focal, target)
        let positionScore = Double(max(0, 1 - d / 0.35))
        let fillScore = Double(max(0, 1 - abs(log(ratio)) / log(3)))

        return CompositionAdvice(kind: kind,
                                 subject: subject,
                                 focal: focal,
                                 faceCenter: faceCenter,
                                 target: target,
                                 crop: crop,
                                 zoomSuggestion: zoom,
                                 positionScore: positionScore,
                                 fillScore: fillScore)
    }

    private func smooth(_ n: CompositionAdvice) -> CompositionAdvice {
        guard let o = previous, o.kind == n.kind else { return n }
        var s = n
        let k: CGFloat = 0.45
        s.subject = lerp(o.subject, n.subject, k)
        s.focal = lerp(o.focal, n.focal, k)
        s.crop = lerp(o.crop, n.crop, k)
        if let of = o.faceCenter, let nf = n.faceCenter { s.faceCenter = lerp(of, nf, k) }
        return s
    }

    // MARK: Helpers

    /// Vision uses a bottom-left origin.
    private func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    private func dist(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func lerp(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t,
               y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t,
               height: a.height + (b.height - a.height) * t)
    }
}

// MARK: - Overlay

struct AIOverlay: View {
    let advice: CompositionAdvice
    let levelDeviation: Double

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            ZStack(alignment: .top) {
                Path { p in
                    p.addRoundedRect(in: rect(advice.subject, s), cornerSize: CGSize(width: 6, height: 6))
                }
                .stroke(Color.white.opacity(0.55), lineWidth: 1)

                Path { p in p.addRect(rect(advice.crop, s)) }
                    .stroke(Color.red, style: StrokeStyle(lineWidth: 2, dash: [8, 5]))

                Path { p in
                    p.move(to: point(advice.focal, s))
                    p.addLine(to: point(advice.target, s))
                }
                .stroke(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

                Circle()
                    .stroke(Color.red, lineWidth: 2)
                    .frame(width: 22, height: 22)
                    .position(point(advice.target, s))

                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                    .position(point(advice.focal, s))

                hintBar
                    .padding(.top, 8)
                    .padding(.horizontal, 10)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: advice)
    }

    private var hintBar: some View {
        let h = hint
        return HStack(spacing: 8) {
            Image(systemName: h.icon)
            Text(h.text).font(.footnote.bold()).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 4)
            Text("\(advice.kind) · \(score)")
                .font(.caption.monospacedDigit().bold())
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(scoreColor))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(Capsule().fill(h.good ? Color.green.opacity(0.75) : Color.black.opacity(0.55)))
    }

    private var score: Int {
        let level = max(0, 1 - abs(levelDeviation) / 5)
        return Int((60 * advice.positionScore + 25 * advice.fillScore + 15 * level).rounded())
    }

    private var scoreColor: Color {
        score >= 80 ? .green : (score >= 55 ? .orange : .red)
    }

    private var hint: (icon: String, text: String, good: Bool) {
        let dx = advice.focal.x - advice.target.x
        let dy = advice.focal.y - advice.target.y
        var parts: [String] = []
        if abs(dx) > 0.04 { parts.append(dx > 0 ? "به راست" : "به چپ") }
        if abs(dy) > 0.04 { parts.append(dy > 0 ? "پایین" : "بالا") }
        var icon = "checkmark.circle.fill"
        if abs(dx) >= abs(dy), abs(dx) > 0.04 {
            icon = dx > 0 ? "arrow.right" : "arrow.left"
        } else if abs(dy) > 0.04 {
            icon = dy > 0 ? "arrow.down" : "arrow.up"
        }
        var texts: [String] = []
        if !parts.isEmpty { texts.append("دوربین رو کمی " + parts.joined(separator: " و ") + " ببر") }
        if advice.zoomSuggestion > 1.15 {
            texts.append("نزدیک‌تر شو")
            if parts.isEmpty { icon = "plus.magnifyingglass" }
        } else if advice.zoomSuggestion < 0.87 {
            texts.append("کمی عقب برو")
            if parts.isEmpty { icon = "minus.magnifyingglass" }
        }
        if texts.isEmpty { return ("checkmark.circle.fill", "کادر عالیه، بزن!", true) }
        return (icon, texts.joined(separator: " · "), false)
    }

    private func rect(_ r: CGRect, _ s: CGSize) -> CGRect {
        CGRect(x: r.minX * s.width, y: r.minY * s.height, width: r.width * s.width, height: r.height * s.height)
    }

    private func point(_ p: CGPoint, _ s: CGSize) -> CGPoint {
        CGPoint(x: p.x * s.width, y: p.y * s.height)
    }
}
