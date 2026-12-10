import AVFoundation
import SwiftUI
import Vision

enum FinderPhase: Equatable {
    case idle      // waiting for ✦
    case scanning  // 4 second countdown, picking the subject
    case guiding   // telling the user where to move the phone
    case framing   // subject centered, zooming in
    case locked    // ready to shoot
}

/// "Find my shot": picks a subject with Apple Vision (faces, people, objectness saliency),
/// names it with Vision's image classifier, follows it frame to frame and guides the user.
/// Everything runs on the phone.
final class ShotFinder: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    // MARK: Published (main thread)

    @Published private(set) var phase: FinderPhase = .idle
    @Published private(set) var countdown = 0
    /// Subject box, normalized to the viewfinder, top-left origin.
    @Published private(set) var box: CGRect?
    @Published private(set) var label: String?
    @Published private(set) var isPerson = false
    @Published private(set) var lost = false
    @Published private(set) var message: String?

    /// Ask the camera to multiply its zoom by this factor.
    var onZoomRequest: ((CGFloat) -> Void)?
    /// Ask the camera to focus / expose on this normalized point.
    var onFocusRequest: ((CGPoint) -> Void)?

    private var scanToken = 0
    private var framingToken = 0

    // MARK: Shared with the frame queue

    private struct Shared {
        var stage: FinderPhase = .idle
        var mirrored = false
        var pendingScale: CGFloat = 1
        var reset = false
        var wantLabel = false
    }

    private var shared = Shared()
    private let lock = NSLock()

    private func withShared(_ change: (inout Shared) -> Void) {
        lock.lock()
        change(&shared)
        lock.unlock()
    }

    // MARK: Frame queue only

    private struct Candidate {
        var rect: CGRect
        var score: CGFloat
        var isPerson: Bool
    }

    private var tracked: CGRect?
    private var trackedIsPerson = false
    private var lostFrames = 0
    private var lastRun: CFAbsoluteTime = 0
    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let humanRequest: VNDetectHumanRectanglesRequest = {
        let r = VNDetectHumanRectanglesRequest()
        r.upperBodyOnly = false
        return r
    }()
    private let objectRequest = VNGenerateObjectnessBasedSaliencyImageRequest()

    // MARK: - Main-thread API

    func setMirrored(_ m: Bool) {
        withShared { $0.mirrored = m }
    }

    func start() {
        scanToken += 1
        framingToken += 1
        let token = scanToken
        phase = .scanning
        countdown = 4
        box = nil
        label = nil
        isPerson = false
        lost = false
        message = nil
        withShared {
            $0.stage = .scanning
            $0.reset = true
            $0.wantLabel = false
            $0.pendingScale = 1
        }
        tick(token)
    }

    func cancel() {
        scanToken += 1
        framingToken += 1
        phase = .idle
        countdown = 0
        box = nil
        label = nil
        lost = false
        withShared {
            $0.stage = .idle
            $0.reset = true
            $0.wantLabel = false
        }
    }

    /// Tell the finder the camera zoom changed, so the tracked box can be predicted.
    func zoomed(by k: CGFloat) {
        guard k.isFinite, k > 0, abs(k - 1) > 0.001 else { return }
        if let b = box { box = ShotFinder.scale(b, k) }
        withShared { $0.pendingScale *= k }
    }

    private func tick(_ token: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.scanToken == token, self.phase == .scanning else { return }
            self.countdown -= 1
            if self.countdown > 0 {
                self.tick(token)
            } else {
                self.finishScan()
            }
        }
    }

    private func finishScan() {
        guard let b = box else {
            cancel()
            message = "سوژه‌ای پیدا نشد، دوباره امتحان کن"
            return
        }
        phase = .guiding
        withShared {
            $0.stage = .guiding
            $0.wantLabel = true
        }
        onFocusRequest?(CGPoint(x: b.midX, y: b.midY))
        evaluate()
    }

    private func receive(box newBox: CGRect?, isPerson person: Bool, lost isLost: Bool, label newLabel: String?, labelDone: Bool) {
        guard phase != .idle else { return }
        if let newBox { box = newBox }
        isPerson = person
        lost = isLost
        if labelDone { label = newLabel ?? (person ? "person" : "subject") }
        evaluate()
    }

    private func evaluate() {
        guard let b = box else { return }
        let dx = b.midX - 0.5
        let dy = b.midY - 0.5
        switch phase {
        case .guiding:
            if !lost && abs(dx) < 0.06 && abs(dy) < 0.06 { startFraming(b) }
        case .locked:
            if abs(dx) > 0.16 || abs(dy) > 0.16 { phase = .guiding }
        default:
            break
        }
    }

    private func startFraming(_ b: CGRect) {
        phase = .framing
        framingToken += 1
        let token = framingToken
        onFocusRequest?(CGPoint(x: b.midX, y: b.midY))

        let desired: CGFloat = isPerson ? 0.6 : 0.5
        var ratio = desired / max(b.width, b.height, 0.02)
        ratio = min(max(ratio, 0.6), 4)
        if abs(ratio - 1) > 0.15 { onZoomRequest?(ratio) }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) { [weak self] in
            guard let self, self.framingToken == token, self.phase == .framing else { return }
            self.phase = .locked
            if let nb = self.box { self.onFocusRequest?(CGPoint(x: nb.midX, y: nb.midY)) }
        }
    }

    // MARK: - Frames

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        lock.lock()
        let s = shared
        shared.pendingScale = 1
        shared.reset = false
        lock.unlock()

        if s.reset {
            tracked = nil
            lostFrames = 0
        }
        if s.pendingScale != 1, let t = tracked {
            tracked = ShotFinder.scale(t, s.pendingScale)
        }
        guard s.stage != .idle else { return }

        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastRun >= 0.12 else { return }
        lastRun = now
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Frames arrive in sensor orientation; these make them upright portrait.
        let orientation: CGImagePropertyOrientation = s.mirrored ? .leftMirrored : .right
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([faceRequest, humanRequest, objectRequest])
        } catch {
            return
        }
        let candidates = makeCandidates()

        var newLabel: String?
        var labelDone = false

        if s.stage == .scanning {
            if let best = pickBest(candidates) {
                if let t = tracked, iou(t, best.rect) > 0.2 {
                    tracked = lerp(t, best.rect, 0.4)
                } else {
                    tracked = best.rect
                }
                trackedIsPerson = best.isPerson
            }
        } else if let t = tracked {
            if let m = match(candidates, to: t) {
                tracked = lerp(t, m.rect, 0.5)
                lostFrames = 0
            } else {
                lostFrames += 1
            }
            if s.wantLabel, let current = tracked {
                newLabel = classify(pixelBuffer, rect: current, orientation: orientation, isPerson: trackedIsPerson)
                labelDone = true
                withShared { $0.wantLabel = false }
            }
        }

        let out = tracked
        let person = trackedIsPerson
        let isLost = lostFrames > 6
        let labelText = newLabel
        let done = labelDone
        DispatchQueue.main.async {
            self.receive(box: out, isPerson: person, lost: isLost, label: labelText, labelDone: done)
        }
    }

    private func makeCandidates() -> [Candidate] {
        var out: [Candidate] = []
        let faces = (faceRequest.results ?? []).map { flip($0.boundingBox) }
        let humans = (humanRequest.results ?? []).map { flip($0.boundingBox) }

        for f in faces {
            let r = CGRect(x: f.midX - f.width * 1.1,
                           y: f.minY - f.height * 0.5,
                           width: f.width * 2.2,
                           height: f.height * 2.6).intersection(unit)
            if !r.isNull { out.append(Candidate(rect: r, score: 3 + area(f) * 5, isPerson: true)) }
        }
        for h in humans where !faces.contains(where: { h.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
            out.append(Candidate(rect: h, score: 2 + area(h), isPerson: true))
        }
        for o in objectRequest.results?.first?.salientObjects ?? [] {
            let r = flip(o.boundingBox)
            let a = area(r)
            guard a > 0.004, a < 0.6 else { continue }
            let centerWeight = 1 - min(1, hypot(r.midX - 0.5, r.midY - 0.5) * 1.2)
            let sizeWeight: CGFloat = a < 0.25 ? 1 : max(0.2, 1 - (a - 0.25) * 2)
            let score = CGFloat(o.confidence) * (0.6 + 0.4 * centerWeight) * sizeWeight
            out.append(Candidate(rect: r, score: score, isPerson: false))
        }
        return out
    }

    private func pickBest(_ candidates: [Candidate]) -> Candidate? {
        candidates.max { a, b in
            bonus(a) < bonus(b)
        }
    }

    /// Prefer staying on the current subject to avoid jumping around.
    private func bonus(_ c: Candidate) -> CGFloat {
        guard let t = tracked else { return c.score }
        return c.score + (iou(t, c.rect) > 0.2 ? 0.3 : 0)
    }

    private func match(_ candidates: [Candidate], to t: CGRect) -> Candidate? {
        var best: Candidate?
        var bestScore: CGFloat = 0.3
        for c in candidates {
            let d = hypot(c.rect.midX - t.midX, c.rect.midY - t.midY)
            let score = iou(c.rect, t) * 2 + max(0, 1 - d / 0.25)
            if score > bestScore {
                bestScore = score
                best = c
            }
        }
        return best
    }

    private func classify(_ pixelBuffer: CVPixelBuffer,
                          rect: CGRect,
                          orientation: CGImagePropertyOrientation,
                          isPerson: Bool) -> String? {
        if isPerson { return "person" }
        let request = VNClassifyImageRequest()
        let r = rect.intersection(unit)
        guard !r.isNull, r.width > 0.02, r.height > 0.02 else { return nil }
        request.regionOfInterest = flip(r) // back to Vision's bottom-left origin
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        let generic: Set<String> = ["structure", "outdoor", "indoor", "sky", "blue_sky", "cloudy", "sunny",
                                    "water", "water_body", "land", "material", "textile", "wood_processed",
                                    "interior_room", "people", "adult", "consumer_electronics", "machine"]
        guard let results = request.results else { return nil }
        let top = results.first { $0.confidence > 0.08 && !generic.contains($0.identifier) } ?? results.first
        return top.map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }

    // MARK: - Geometry

    /// Vision uses a bottom-left origin; flipping twice gives the original rect back.
    private func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        if i.isNull || i.isEmpty { return 0 }
        let inter = i.width * i.height
        return inter / (area(a) + area(b) - inter)
    }

    private func lerp(_ a: CGRect, _ b: CGRect, _ t: CGFloat) -> CGRect {
        CGRect(x: a.minX + (b.minX - a.minX) * t,
               y: a.minY + (b.minY - a.minY) * t,
               width: a.width + (b.width - a.width) * t,
               height: a.height + (b.height - a.height) * t)
    }

    /// Where a rect ends up after zooming by k around the frame center.
    static func scale(_ r: CGRect, _ k: CGFloat) -> CGRect {
        CGRect(x: (r.minX - 0.5) * k + 0.5,
               y: (r.minY - 0.5) * k + 0.5,
               width: r.width * k,
               height: r.height * k)
    }
}

// MARK: - Overlay

struct FinderOverlay: View {
    @ObservedObject var finder: ShotFinder
    let tilt: Double
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let s = geo.size
            let c = CGPoint(x: s.width / 2, y: s.height / 2)
            let color: Color = finder.phase == .locked ? .green : accent

            ZStack {
                // Horizon line through the center crosshair
                Rectangle()
                    .fill(color.opacity(0.9))
                    .frame(width: s.width * 0.38, height: 1.5)
                    .rotationEffect(.degrees(-tilt))
                    .position(c)
                Rectangle()
                    .fill(color)
                    .frame(width: 1.5, height: 14)
                    .position(c)

                if let b = finder.box, finder.phase != .scanning {
                    let r = CGRect(x: b.minX * s.width, y: b.minY * s.height,
                                   width: b.width * s.width, height: b.height * s.height)

                    if finder.phase == .guiding {
                        Path { p in
                            p.move(to: c)
                            p.addLine(to: CGPoint(x: r.midX, y: r.midY))
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    }

                    RoundedRectangle(cornerRadius: 12)
                        .stroke(color, lineWidth: 2.5)
                        .frame(width: max(r.width, 10), height: max(r.height, 10))
                        .position(x: r.midX, y: r.midY)

                    if let label = finder.label {
                        HStack(spacing: 4) {
                            Circle().fill(color).frame(width: 5, height: 5)
                            Text(label).font(.caption2.bold()).foregroundStyle(color)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.5)))
                        .fixedSize()
                        .position(x: min(max(r.minX + 55, 55), s.width - 55),
                                  y: min(max(r.maxY - 14, 14), s.height - 14))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.15), value: finder.box)
    }
}
