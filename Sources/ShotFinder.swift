import AVFoundation
import SwiftUI
import Vision

enum FinderPhase: Equatable {
    case idle      // waiting for ✦
    case scanning  // countdown, picking the subject
    case framing   // zooming so the subject has a good size
    case guiding   // moving the subject onto the chosen rule's power point
    case locked    // composition done, ready to shoot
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
    /// Composition the AI chose: rule, its variant and the power point for the subject.
    @Published private(set) var rule: OverlayKind?
    @Published private(set) var ruleVariant = 0
    @Published private(set) var target: CGPoint?
    /// The subject's point that should sit on the target (eyes for people).
    @Published private(set) var focal: CGPoint?
    /// The best size would need more zoom than the lenses give without losing quality.
    @Published private(set) var needsCloser = false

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
        var focalY: CGFloat // where the "eye" of the subject is, as a fraction of its height
    }

    private var tracked: CGRect?
    private var trackedIsPerson = false
    private var trackedFocalY: CGFloat = 0.5
    private var focalY: CGFloat = 0.5 // main-thread copy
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
        rule = nil
        target = nil
        focal = nil
        needsCloser = false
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
        rule = nil
        target = nil
        focal = nil
        needsCloser = false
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

    func setNeedsCloser(_ v: Bool) {
        needsCloser = v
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
        withShared {
            $0.stage = .framing
            $0.wantLabel = true
        }
        onFocusRequest?(CGPoint(x: b.midX, y: b.midY))
        startFraming(b)
    }

    private func receive(box newBox: CGRect?, isPerson person: Bool, focalY fy: CGFloat,
                         lost isLost: Bool, label newLabel: String?, labelDone: Bool) {
        guard phase != .idle else { return }
        if let newBox { box = newBox }
        isPerson = person
        focalY = fy
        lost = isLost
        if labelDone { label = newLabel ?? (person ? "person" : "subject") }
        if let b = box { focal = CGPoint(x: b.midX, y: b.minY + b.height * fy) }
        evaluate()
    }

    /// Step 1: give the subject a good size (zoom stays within real-lens quality).
    private func startFraming(_ b: CGRect) {
        phase = .framing
        framingToken += 1
        let token = framingToken

        // Leave room around the subject so it can sit on a power point.
        let desired: CGFloat = isPerson ? 0.5 : 0.38
        var ratio = desired / max(b.width, b.height, 0.02)
        ratio = min(max(ratio, 0.6), 3)
        // Never zoom so far that the subject leaves the frame.
        let edges = [abs(b.minX - 0.5), abs(b.maxX - 0.5), abs(b.minY - 0.5), abs(b.maxY - 0.5)]
        let fitLimit = 0.47 / max(edges.max() ?? 0.5, 0.05)
        if ratio > 1 { ratio = min(ratio, max(1, fitLimit)) }
        let zooming = abs(ratio - 1) > 0.12
        if zooming { onZoomRequest?(ratio) }

        DispatchQueue.main.asyncAfter(deadline: .now() + (zooming ? 1.1 : 0.3)) { [weak self] in
            guard let self, self.framingToken == token, self.phase == .framing else { return }
            self.chooseComposition()
        }
    }

    /// Step 2: try every power point of every rule and pick the best one for this subject.
    private func chooseComposition() {
        guard let b = box else { return }
        let f = CGPoint(x: b.midX, y: b.minY + b.height * focalY)
        let large = max(b.width, b.height) > 0.5

        var best: PowerPoint?
        var bestCost = CGFloat.greatestFiniteMagnitude
        for p in PowerPoints.all {
            let dx = p.point.x - f.x
            let dy = p.point.y - f.y
            var cost = hypot(dx, dy)

            // Where the subject box would end up; it must stay inside the frame.
            let moved = b.offsetBy(dx: dx, dy: dy)
            let out = max(0, -moved.minX, moved.maxX - 1, -moved.minY, moved.maxY - 1)
            cost += out * 4

            switch p.kind {
            case .thirds: cost += 0
            case .phi: cost += 0.015
            case .spiral: cost += large ? 0.2 : 0.03
            case .triangles: cost += 0.04
            case .center: cost += large ? -0.05 : 0.15
            default: cost += 0.1
            }
            // People: eyes belong in the upper part of the frame.
            if isPerson && p.point.y > 0.5 { cost += 1 }

            if cost < bestCost {
                bestCost = cost
                best = p
            }
        }
        guard let chosen = best else { return }
        rule = chosen.kind
        ruleVariant = chosen.variant
        target = chosen.point
        phase = .guiding
        withShared { $0.stage = .guiding }
        evaluate()
    }

    /// Step 3: follow the subject until its focal point sits on the target.
    private func evaluate() {
        guard let f = focal, let t = target, !lost else { return }
        let d = hypot(f.x - t.x, f.y - t.y)
        switch phase {
        case .guiding:
            if d < 0.035 {
                phase = .locked
                if let b = box { onFocusRequest?(CGPoint(x: b.midX, y: b.midY)) }
            }
        case .locked:
            if d > 0.08 { phase = .guiding }
        default:
            break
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
                trackedFocalY = best.focalY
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
        let fy = trackedFocalY
        let isLost = lostFrames > 6
        let labelText = newLabel
        let done = labelDone
        DispatchQueue.main.async {
            self.receive(box: out, isPerson: person, focalY: fy, lost: isLost, label: labelText, labelDone: done)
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
            if !r.isNull { out.append(Candidate(rect: r, score: 3 + area(f) * 5, isPerson: true, focalY: 0.35)) }
        }
        for h in humans where !faces.contains(where: { h.contains(CGPoint(x: $0.midX, y: $0.midY)) }) {
            out.append(Candidate(rect: h, score: 2 + area(h), isPerson: true, focalY: 0.1))
        }
        for o in objectRequest.results?.first?.salientObjects ?? [] {
            let r = flip(o.boundingBox)
            let a = area(r)
            guard a > 0.004, a < 0.6 else { continue }
            let centerWeight = 1 - min(1, hypot(r.midX - 0.5, r.midY - 0.5) * 1.2)
            let sizeWeight: CGFloat = a < 0.25 ? 1 : max(0.2, 1 - (a - 0.25) * 2)
            let score = CGFloat(o.confidence) * (0.6 + 0.4 * centerWeight) * sizeWeight
            out.append(Candidate(rect: r, score: score, isPerson: false, focalY: 0.5))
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
                // Small horizon level in the middle
                Rectangle()
                    .fill(Color.white.opacity(0.7))
                    .frame(width: s.width * 0.22, height: 1.2)
                    .rotationEffect(.degrees(-tilt))
                    .position(c)

                if let b = finder.box, finder.phase != .scanning {
                    let r = CGRect(x: b.minX * s.width, y: b.minY * s.height,
                                   width: b.width * s.width, height: b.height * s.height)

                    RoundedRectangle(cornerRadius: 12)
                        .stroke(color.opacity(0.9), lineWidth: 2)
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

                if let t = finder.target, let f = finder.focal {
                    let tp = CGPoint(x: t.x * s.width, y: t.y * s.height)
                    let fp = CGPoint(x: f.x * s.width, y: f.y * s.height)

                    if finder.phase == .guiding {
                        Path { p in
                            p.move(to: fp)
                            p.addLine(to: tp)
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    }
                    // Power point chosen by the AI
                    Circle()
                        .stroke(color, lineWidth: 2.5)
                        .frame(width: 30, height: 30)
                        .position(tp)
                    Circle()
                        .fill(color.opacity(0.25))
                        .frame(width: 30, height: 30)
                        .position(tp)
                    // Subject's focal point (eyes / center)
                    Circle()
                        .fill(Color.white)
                        .frame(width: 9, height: 9)
                        .shadow(radius: 2)
                        .position(fp)
                }
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.15), value: finder.box)
    }
}
