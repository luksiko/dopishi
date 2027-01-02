import Foundation
import AppKit
import AVFoundation

// MARK: - Dictation Audio Meter

enum DictationAudioMeter {
    struct Metrics: Equatable {
        /// Overall voice loudness in [0.0, 1.0].
        let level: CGFloat
        /// High-frequency / transient vocal detail (consonants, modulation) in [0.0, 1.0].
        let detail: CGFloat
    }

    /// Computes loudness and high-frequency vocal detail from an audio buffer.
    static func metrics(from buffer: AVAudioPCMBuffer) -> Metrics {
        guard let channelData = buffer.floatChannelData else { return Metrics(level: 0, detail: 0) }
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 1 else { return Metrics(level: 0, detail: 0) }

        let samples = channelData[0]
        var sumSquares: Float = 0
        var diffSquares: Float = 0
        var prev = samples[0]
        sumSquares += prev * prev
        for i in 1..<frameCount {
            let s = samples[i]
            sumSquares += s * s
            let d = s - prev
            diffSquares += d * d
            prev = s
        }
        let rms = sqrt(sumSquares / Float(frameCount))
        let diffRms = sqrt(diffSquares / Float(frameCount - 1))
        let level = normalizedLevel(fromRMS: rms)
        // High-frequency energy ratio scaled by loudness so silence stays calm.
        let ratio = rms > 0.0001 ? min(1.0, (diffRms / rms) * 0.7) : 0
        let detail = min(1.0, level * CGFloat(ratio) * 1.35)
        return Metrics(level: level, detail: detail)
    }

    /// Computes a normalized [0.0, 1.0] voice loudness level from an audio buffer using RMS in dB.
    /// Maps [-50 dB, -10 dB] linearly into [0.0, 1.0].
    static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> CGFloat {
        metrics(from: buffer).level
    }

    static func normalizedLevel(fromRMS rms: Float) -> CGFloat {
        guard rms > 0.00001 else { return 0 }
        let db = 20 * log10(rms)
        let minDb: Float = -50.0
        let maxDb: Float = -10.0
        let normalized = (db - minDb) / (maxDb - minDb)
        return CGFloat(min(1.0, max(0.0, normalized)))
    }
}

// MARK: - Fluid Multi-Ribbon Voice Waveform View

@MainActor
private final class DictationWaveformView: NSView {
    enum Mode {
        case listening
        case transcribing
        case idle
    }

    private struct RGBA {
        let r: CGFloat
        let g: CGFloat
        let b: CGFloat
        let a: CGFloat

        func blended(with other: RGBA, t: CGFloat) -> CGColor {
            let k = min(1.0, max(0.0, t))
            return CGColor(
                colorSpace: DictationWaveformView.rgbColorSpace,
                components: [
                    r + (other.r - r) * k,
                    g + (other.g - g) * k,
                    b + (other.b - b) * k,
                    a + (other.a - a) * k
                ]
            ) ?? NSColor.white.cgColor
        }
    }

    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()

    private static let backWarm: [RGBA] = [
        RGBA(r: 0.48, g: 0.35, b: 1.00, a: 0.55),
        RGBA(r: 1.00, g: 0.24, b: 0.52, a: 0.65),
        RGBA(r: 0.48, g: 0.35, b: 1.00, a: 0.55)
    ]
    private static let backCool: [RGBA] = [
        RGBA(r: 0.38, g: 0.40, b: 0.98, a: 0.50),
        RGBA(r: 0.20, g: 0.78, b: 0.98, a: 0.65),
        RGBA(r: 0.38, g: 0.40, b: 0.98, a: 0.50)
    ]

    private static let midWarm: [RGBA] = [
        RGBA(r: 1.00, g: 0.32, b: 0.48, a: 0.82),
        RGBA(r: 1.00, g: 0.54, b: 0.34, a: 0.92),
        RGBA(r: 0.78, g: 0.34, b: 1.00, a: 0.82)
    ]
    private static let midCool: [RGBA] = [
        RGBA(r: 0.44, g: 0.48, b: 1.00, a: 0.82),
        RGBA(r: 0.22, g: 0.85, b: 0.88, a: 0.92),
        RGBA(r: 0.52, g: 0.42, b: 1.00, a: 0.82)
    ]

    private static let heroWarm: [RGBA] = [
        RGBA(r: 1.00, g: 0.65, b: 0.75, a: 0.90),
        RGBA(r: 1.00, g: 0.96, b: 0.98, a: 1.00),
        RGBA(r: 1.00, g: 0.72, b: 0.62, a: 0.90)
    ]
    private static let heroCool: [RGBA] = [
        RGBA(r: 0.68, g: 0.88, b: 1.00, a: 0.90),
        RGBA(r: 0.94, g: 0.99, b: 1.00, a: 1.00),
        RGBA(r: 0.65, g: 0.96, b: 0.88, a: 0.90)
    ]

    private static let heroGlowWarm = RGBA(r: 1.00, g: 0.38, b: 0.54, a: 0.75)
    private static let heroGlowCool = RGBA(r: 0.32, g: 0.82, b: 1.00, a: 0.75)

    private var timer: Timer?
    private var phase: CGFloat = 0
    private var modeBlend: CGFloat = 0 // 0 = listening (warm aurora), 1 = transcribing (cool aurora)
    private var targetLevel: CGFloat = 0
    private var targetDetail: CGFloat = 0
    private var smoothedLevel: CGFloat = 0
    private var smoothedDetail: CGFloat = 0
    private var mode: Mode = .idle

    // Ring buffer of recent loudness values so energy flows across the wave organically.
    private var energyHistory: [CGFloat] = Array(repeating: 0, count: 24)
    private var historyIndex: Int = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        timer?.invalidate()
    }

    override var isOpaque: Bool { false }

    func setMode(_ newMode: Mode) {
        mode = newMode
        switch newMode {
        case .listening:
            startTimerIfNeeded()
        case .transcribing:
            targetLevel = 0.25
            targetDetail = 0.15
            startTimerIfNeeded()
        case .idle:
            stopTimer()
            targetLevel = 0
            targetDetail = 0
            smoothedLevel = 0
            smoothedDetail = 0
            energyHistory = Array(repeating: 0, count: energyHistory.count)
            needsDisplay = true
        }
    }

    func updateAudioMetrics(_ metrics: DictationAudioMeter.Metrics) {
        targetLevel = min(1.0, max(0.0, metrics.level))
        targetDetail = min(1.0, max(0.0, metrics.detail))
    }

    func stop() {
        stopTimer()
        mode = .idle
        targetLevel = 0
        targetDetail = 0
        smoothedLevel = 0
        smoothedDetail = 0
        modeBlend = 0
        energyHistory = Array(repeating: 0, count: energyHistory.count)
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let speed: CGFloat = (mode == .transcribing) ? 0.11 : (0.065 + smoothedLevel * 0.085)
        phase += speed

        let targetBlend: CGFloat = (mode == .transcribing) ? 1.0 : 0.0
        modeBlend += (targetBlend - modeBlend) * 0.12

        // Fast attack, silky decay for organic voice feel.
        let levelAlpha: CGFloat = targetLevel > smoothedLevel ? 0.36 : 0.11
        smoothedLevel += (targetLevel - smoothedLevel) * levelAlpha

        let detailAlpha: CGFloat = targetDetail > smoothedDetail ? 0.32 : 0.12
        smoothedDetail += (targetDetail - smoothedDetail) * detailAlpha

        // Decay target slightly between mic callbacks so silence settles smoothly.
        if mode == .listening {
            targetLevel *= 0.94
            targetDetail *= 0.92
        }

        energyHistory[historyIndex] = smoothedLevel
        historyIndex = (historyIndex + 1) % energyHistory.count

        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        guard mode != .idle else { return }

        let width = bounds.width
        let height = bounds.height
        let midY = height / 2
        let horizontalInset: CGFloat = 9
        let drawableWidth = max(1, width - horizontalInset * 2)

        // 1. Soft ambient core glow reactive to voice energy.
        drawAmbientGlow(in: ctx, width: width, height: height, midY: midY)

        // 2. Three overlapping tapered fluid ribbons (back aura -> mid harmonic -> crisp hero line).
        let baseAmplitude: CGFloat
        if mode == .transcribing {
            baseAmplitude = height * 0.24
        } else {
            let idleBreath = 0.10 + 0.04 * sin(phase * 0.6)
            baseAmplitude = height * min(0.42, idleBreath + smoothedLevel * 0.36)
        }

        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * 1.08,
            frequency: 2.1,
            phaseOffset: -phase * 0.85,
            harmonicWeight: 0.30 + smoothedDetail * 0.35,
            lineWidth: 1.5,
            colors: blendedPalette(warm: Self.backWarm, cool: Self.backCool),
            fillAlpha: 0.16 + smoothedLevel * 0.12,
            glowColor: nil
        )

        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * (0.78 + smoothedDetail * 0.30),
            frequency: 3.2,
            phaseOffset: phase * 1.15 + 1.1,
            harmonicWeight: 0.42 + smoothedDetail * 0.40,
            lineWidth: 1.35,
            colors: blendedPalette(warm: Self.midWarm, cool: Self.midCool),
            fillAlpha: 0.09,
            glowColor: nil
        )

        let heroGlow = Self.heroGlowWarm.blended(with: Self.heroGlowCool, t: modeBlend)
        drawRibbon(
            in: ctx,
            xStart: horizontalInset,
            width: drawableWidth,
            midY: midY,
            amplitude: baseAmplitude * 0.92,
            frequency: 2.6,
            phaseOffset: phase * 1.45,
            harmonicWeight: 0.25 + smoothedDetail * 0.45,
            lineWidth: 1.6,
            colors: blendedPalette(warm: Self.heroWarm, cool: Self.heroCool),
            fillAlpha: 0,
            glowColor: heroGlow
        )
    }

    private func drawAmbientGlow(in ctx: CGContext, width: CGFloat, height: CGFloat, midY: CGFloat) {
        let glowAlpha: CGFloat = mode == .transcribing ? 0.22 : (0.12 + smoothedLevel * 0.26)
        let centerColor = RGBA(r: 1.0, g: 0.28, b: 0.48, a: glowAlpha)
            .blended(with: RGBA(r: 0.28, g: 0.72, b: 1.0, a: glowAlpha), t: modeBlend)
        let edgeColor = centerColor.copy(alpha: 0) ?? centerColor
        guard let gradient = CGGradient(
            colorsSpace: Self.rgbColorSpace,
            colors: [centerColor, edgeColor] as CFArray,
            locations: [0.0, 1.0]
        ) else { return }

        ctx.saveGState()
        let center = CGPoint(x: width / 2, y: midY)
        ctx.translateBy(x: center.x, y: center.y)
        ctx.scaleBy(x: 1.8, y: 0.85)
        ctx.drawRadialGradient(
            gradient,
            startCenter: .zero,
            startRadius: 0,
            endCenter: .zero,
            endRadius: height * 0.72,
            options: []
        )
        ctx.restoreGState()
    }

    private func drawRibbon(
        in ctx: CGContext,
        xStart: CGFloat,
        width: CGFloat,
        midY: CGFloat,
        amplitude: CGFloat,
        frequency: CGFloat,
        phaseOffset: CGFloat,
        harmonicWeight: CGFloat,
        lineWidth: CGFloat,
        colors: [CGColor],
        fillAlpha: CGFloat,
        glowColor: CGColor?
    ) {
        let steps = 72
        let path = CGMutablePath()

        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = xStart + t * width

            // Smooth Hann taper: 0 at both ends, 1 in the center.
            let s = sin(.pi * t)
            let envelope = s * s

            // Sample traveling history energy from center outward for living motion.
            let distFromCenter = abs(t - 0.5) * 2.0
            let lag = Int(distFromCenter * CGFloat(energyHistory.count - 1))
            let histIdx = (historyIndex - 1 - lag + energyHistory.count * 2) % energyHistory.count
            let localEnergy = mode == .transcribing ? 0.65 : (0.35 + 0.65 * energyHistory[histIdx])

            let primary = sin(t * .pi * 2 * frequency + phaseOffset)
            let secondary = sin(t * .pi * 2 * (frequency * 1.85) - phaseOffset * 1.3) * harmonicWeight
            let yOffset = (primary + secondary * 0.55) / (1.0 + harmonicWeight * 0.55)
            let y = midY + yOffset * amplitude * envelope * localEnergy

            if i == 0 {
                path.move(to: CGPoint(x: x, y: y))
            } else {
                path.addLine(to: CGPoint(x: x, y: y))
            }
        }

        if fillAlpha > 0 {
            let fillPath = path.mutableCopy()!
            fillPath.addLine(to: CGPoint(x: xStart + width, y: midY))
            fillPath.addLine(to: CGPoint(x: xStart, y: midY))
            fillPath.closeSubpath()

            ctx.saveGState()
            ctx.addPath(fillPath)
            ctx.clip()
            let fillColors = colors.map { $0.copy(alpha: fillAlpha) ?? $0 }
            if let gradient = CGGradient(
                colorsSpace: Self.rgbColorSpace,
                colors: fillColors as CFArray,
                locations: [0.0, 0.5, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: xStart, y: midY),
                    end: CGPoint(x: xStart + width, y: midY),
                    options: []
                )
            }
            ctx.restoreGState()
        }

        ctx.saveGState()
        if let glowColor {
            ctx.setShadow(offset: .zero, blur: 5, color: glowColor)
        }
        ctx.addPath(path)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.replacePathWithStrokedPath()
        ctx.clip()

        if let gradient = CGGradient(
            colorsSpace: Self.rgbColorSpace,
            colors: colors as CFArray,
            locations: [0.0, 0.5, 1.0]
        ) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: xStart, y: midY),
                end: CGPoint(x: xStart + width, y: midY),
                options: []
            )
        }
        ctx.restoreGState()
    }

    private func blendedPalette(warm: [RGBA], cool: [RGBA]) -> [CGColor] {
        zip(warm, cool).map { $0.blended(with: $1, t: modeBlend) }
    }
}

// MARK: - Notch Geometry & Overlay Layout

struct DictationNotchGeometry: Equatable {
    let originX: CGFloat
    let width: CGFloat
    let height: CGFloat
    let screenTopY: CGFloat

    static func resolve(
        screenFrame: NSRect,
        safeAreaTop: CGFloat,
        auxiliaryTopLeft: NSRect?,
        auxiliaryTopRight: NSRect?
    ) -> DictationNotchGeometry? {
        guard safeAreaTop > 0,
              let topLeft = auxiliaryTopLeft,
              let topRight = auxiliaryTopRight else {
            return nil
        }
        let notchWidth = topRight.minX - topLeft.maxX
        guard notchWidth > 40, notchWidth < screenFrame.width * 0.5 else {
            return nil
        }
        return DictationNotchGeometry(
            originX: topLeft.maxX,
            width: notchWidth,
            height: ceil(safeAreaTop),
            screenTopY: screenFrame.maxY
        )
    }

    static func from(screen: NSScreen) -> DictationNotchGeometry? {
        if #available(macOS 12.0, *) {
            return resolve(
                screenFrame: screen.frame,
                safeAreaTop: screen.safeAreaInsets.top,
                auxiliaryTopLeft: screen.auxiliaryTopLeftArea,
                auxiliaryTopRight: screen.auxiliaryTopRightArea
            )
        }
        return nil
    }
}

enum DictationOverlayStyle: String, CaseIterable, Identifiable, Codable {
    case notch = "notch"
    case floating = "floating"

    var id: String { rawValue }

    @MainActor var displayName: String {
        let l10n = LocalizationManager.shared
        switch self {
        case .notch: return l10n.t("dictation.overlayStyle.notch")
        case .floating: return l10n.t("dictation.overlayStyle.floating")
        }
    }
}

enum DictationOverlayMode: Equatable {
    case wave
    case message
}

struct DictationOverlayLayout: Equatable {
    let panelFrame: NSRect
    let activeAreaHeight: CGFloat
    let cornerRadius: CGFloat
    let isNotchAttached: Bool
    let slideOffset: CGFloat

    static let notchWaveDropHeight: CGFloat = 30
    static let notchMessageDropHeight: CGFloat = 34
    static let notchMinMessageWidth: CGFloat = 300
    static let notchBottomCornerRadius: CGFloat = 14
    static let floatingTopMargin: CGFloat = 10

    static func compute(
        mode: DictationOverlayMode,
        visibleFrame: NSRect,
        notch: DictationNotchGeometry?,
        style: DictationOverlayStyle = .notch
    ) -> DictationOverlayLayout {
        let effectiveNotch = (style == .notch) ? notch : nil
        if let notch = effectiveNotch {
            switch mode {
            case .wave:
                let width = notch.width
                let activeHeight = notchWaveDropHeight
                let totalHeight = notch.height + activeHeight
                return DictationOverlayLayout(
                    panelFrame: NSRect(
                        x: notch.originX,
                        y: notch.screenTopY - totalHeight,
                        width: width,
                        height: totalHeight
                    ),
                    activeAreaHeight: activeHeight,
                    cornerRadius: notchBottomCornerRadius,
                    isNotchAttached: true,
                    slideOffset: activeHeight
                )
            case .message:
                let width = max(notch.width, notchMinMessageWidth)
                let activeHeight = notchMessageDropHeight
                let totalHeight = notch.height + activeHeight
                return DictationOverlayLayout(
                    panelFrame: NSRect(
                        x: notch.originX + (notch.width - width) / 2,
                        y: notch.screenTopY - totalHeight,
                        width: width,
                        height: totalHeight
                    ),
                    activeAreaHeight: activeHeight,
                    cornerRadius: notchBottomCornerRadius,
                    isNotchAttached: true,
                    slideOffset: activeHeight
                )
            }
        } else {
            let size: NSSize
            switch mode {
            case .wave:
                size = DictationOverlayPanel.wavePillSize
            case .message:
                size = DictationOverlayPanel.messagePillSize
            }
            return DictationOverlayLayout(
                panelFrame: NSRect(
                    x: visibleFrame.midX - size.width / 2,
                    y: visibleFrame.maxY - size.height - floatingTopMargin,
                    width: size.width,
                    height: size.height
                ),
                activeAreaHeight: size.height,
                cornerRadius: size.height / 2,
                isNotchAttached: false,
                slideOffset: 0
            )
        }
    }
}

// MARK: - Pure Black Surface View

@MainActor
private final class DictationSurfaceView: NSView {
    private var cornerRadius: CGFloat = DictationOverlayLayout.notchBottomCornerRadius
    private var roundTopCorners: Bool = true

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.borderWidth = 0
        layer?.borderColor = nil
        layer?.masksToBounds = true
        applyCornerMask()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    func configure(cornerRadius: CGFloat, roundTopCorners: Bool) {
        self.cornerRadius = cornerRadius
        self.roundTopCorners = roundTopCorners
        applyCornerMask()
    }

    private func applyCornerMask() {
        layer?.cornerRadius = cornerRadius
        layer?.maskedCorners = roundTopCorners
            ? [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
            : [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }
}

// MARK: - Floating / Notch-Attached Dictation HUD

@MainActor
final class DictationOverlayPanel {
    private(set) var panel: NSPanel?
    private(set) var currentLayout: DictationOverlayLayout?
    private let surfaceView = DictationSurfaceView(frame: NSRect(origin: .zero, size: DictationOverlayPanel.wavePillSize))
    private let waveformView = DictationWaveformView(frame: NSRect(origin: .zero, size: DictationOverlayPanel.wavePillSize))
    private let messageLabel = NSTextField(labelWithString: "")
    private let activeAreaGuide = NSLayoutGuide()
    private var activeAreaHeightConstraint: NSLayoutConstraint?
    private var hideTimer: DispatchWorkItem?
    private var presentGeneration: UInt64 = 0

    static let wavePillSize = NSSize(width: 112, height: 28)
    static let messagePillSize = NSSize(width: 340, height: 42)

    func showListening() {
        hideTimer?.cancel()
        hideTimer = nil

        let panel = ensurePanel()
        let wasVisible = panel.isVisible
        messageLabel.isHidden = true
        waveformView.isHidden = false
        waveformView.setMode(.listening)

        let layout = applyLayout(for: .wave, on: panel)
        presentPanel(panel, layout: layout, wasVisible: wasVisible)
    }

    func updateAudioMetrics(_ metrics: DictationAudioMeter.Metrics) {
        waveformView.updateAudioMetrics(metrics)
    }

    func showTranscribing() {
        hideTimer?.cancel()
        hideTimer = nil

        let panel = ensurePanel()
        let wasVisible = panel.isVisible
        messageLabel.isHidden = true
        waveformView.isHidden = false
        waveformView.setMode(.transcribing)

        let layout = applyLayout(for: .wave, on: panel)
        presentPanel(panel, layout: layout, wasVisible: wasVisible)
    }

    func showTemporaryMessage(_ message: String) {
        let panel = ensurePanel()
        let wasVisible = panel.isVisible
        waveformView.setMode(.idle)
        waveformView.isHidden = true
        messageLabel.stringValue = message
        messageLabel.isHidden = false

        let layout = applyLayout(for: .message, on: panel)
        presentPanel(panel, layout: layout, wasVisible: wasVisible)

        hideTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: item)
    }

    func hide() {
        hideTimer?.cancel()
        hideTimer = nil
        waveformView.stop()
        presentGeneration &+= 1
        let hideGen = presentGeneration
        guard let panel, panel.isVisible else { return }

        if let layout = currentLayout, layout.isNotchAttached, let surfaceLayer = surfaceView.layer {
            let fromTransform = surfaceLayer.presentation()?.transform ?? surfaceLayer.transform
            let toTransform = CATransform3DMakeTranslation(0, layout.slideOffset, 0)
            surfaceLayer.removeAllAnimations()

            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self, weak panel, weak surfaceLayer] in
                Task { @MainActor in
                    guard let self, self.presentGeneration == hideGen, let panel else { return }
                    panel.orderOut(nil)
                    surfaceLayer?.removeAllAnimations()
                    surfaceLayer?.transform = CATransform3DIdentity
                }
            }
            let anim = CABasicAnimation(keyPath: "transform")
            anim.fromValue = NSValue(caTransform3D: fromTransform)
            anim.toValue = NSValue(caTransform3D: toTransform)
            anim.duration = 0.11
            anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
            surfaceLayer.transform = toTransform
            surfaceLayer.add(anim, forKey: "notchSlide")
            CATransaction.commit()
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.10
                panel.animator().alphaValue = 0
            }, completionHandler: { [weak self, weak panel] in
                Task { @MainActor in
                    guard let self, self.presentGeneration == hideGen, let panel else { return }
                    panel.orderOut(nil)
                }
            })
        }
    }

    private func presentPanel(_ panel: NSPanel, layout: DictationOverlayLayout, wasVisible: Bool) {
        presentGeneration &+= 1

        if layout.isNotchAttached, let surfaceLayer = surfaceView.layer {
            panel.alphaValue = 1
            surfaceLayer.removeAllAnimations()

            if !wasVisible {
                let startTransform = CATransform3DMakeTranslation(0, layout.slideOffset, 0)
                surfaceLayer.transform = startTransform
                panel.orderFrontRegardless()

                let anim = CASpringAnimation(keyPath: "transform")
                anim.fromValue = NSValue(caTransform3D: startTransform)
                anim.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                anim.mass = 0.7
                anim.stiffness = 950
                anim.damping = 52
                anim.initialVelocity = 0
                anim.duration = anim.settlingDuration
                surfaceLayer.transform = CATransform3DIdentity
                surfaceLayer.add(anim, forKey: "notchSlide")
            } else {
                surfaceLayer.transform = CATransform3DIdentity
                panel.orderFrontRegardless()
            }
        } else {
            surfaceView.layer?.removeAllAnimations()
            surfaceView.layer?.transform = CATransform3DIdentity

            if !wasVisible {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    panel.animator().alphaValue = 0
                }
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.10
                    panel.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0
                    panel.animator().alphaValue = 1
                }
                panel.orderFrontRegardless()
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let existing = panel {
            return existing
        }

        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.wavePillSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.level = .floating
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.ignoresMouseEvents = true
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let rootView = NSView(frame: NSRect(origin: .zero, size: Self.wavePillSize))
        rootView.wantsLayer = true
        rootView.layer?.backgroundColor = NSColor.clear.cgColor
        rootView.layer?.masksToBounds = true

        surfaceView.translatesAutoresizingMaskIntoConstraints = false
        waveformView.translatesAutoresizingMaskIntoConstraints = false

        messageLabel.font = .systemFont(ofSize: 13, weight: .medium)
        messageLabel.textColor = .white
        messageLabel.alignment = .center
        messageLabel.lineBreakMode = .byTruncatingTail
        messageLabel.maximumNumberOfLines = 1
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false

        rootView.addSubview(surfaceView)
        surfaceView.addLayoutGuide(activeAreaGuide)
        surfaceView.addSubview(waveformView)
        surfaceView.addSubview(messageLabel)

        let heightConstraint = activeAreaGuide.heightAnchor.constraint(equalToConstant: Self.wavePillSize.height)
        activeAreaHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            surfaceView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            surfaceView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            surfaceView.topAnchor.constraint(equalTo: rootView.topAnchor),
            surfaceView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            activeAreaGuide.leadingAnchor.constraint(equalTo: surfaceView.leadingAnchor),
            activeAreaGuide.trailingAnchor.constraint(equalTo: surfaceView.trailingAnchor),
            activeAreaGuide.bottomAnchor.constraint(equalTo: surfaceView.bottomAnchor),
            heightConstraint,

            waveformView.leadingAnchor.constraint(equalTo: activeAreaGuide.leadingAnchor),
            waveformView.trailingAnchor.constraint(equalTo: activeAreaGuide.trailingAnchor),
            waveformView.topAnchor.constraint(equalTo: activeAreaGuide.topAnchor),
            waveformView.bottomAnchor.constraint(equalTo: activeAreaGuide.bottomAnchor),

            messageLabel.leadingAnchor.constraint(equalTo: activeAreaGuide.leadingAnchor, constant: 16),
            messageLabel.trailingAnchor.constraint(equalTo: activeAreaGuide.trailingAnchor, constant: -16),
            messageLabel.centerYAnchor.constraint(equalTo: activeAreaGuide.centerYAnchor)
        ])

        newPanel.contentView = rootView
        self.panel = newPanel
        return newPanel
    }

    private func applyLayout(for mode: DictationOverlayMode, on panel: NSPanel) -> DictationOverlayLayout {
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first

        let style = SettingsManager.shared.dictationOverlayStyle
        let layout: DictationOverlayLayout
        if let screen {
            let notch = DictationNotchGeometry.from(screen: screen)
            layout = DictationOverlayLayout.compute(
                mode: mode,
                visibleFrame: screen.visibleFrame,
                notch: notch,
                style: style
            )
        } else {
            let fallbackVisible = NSRect(origin: .zero, size: NSSize(width: 1440, height: 900))
            layout = DictationOverlayLayout.compute(
                mode: mode,
                visibleFrame: fallbackVisible,
                notch: nil,
                style: style
            )
        }

        currentLayout = layout
        panel.level = layout.isNotchAttached ? .statusBar : .floating
        panel.hasShadow = !layout.isNotchAttached
        panel.setFrame(layout.panelFrame, display: true)
        surfaceView.configure(cornerRadius: layout.cornerRadius, roundTopCorners: !layout.isNotchAttached)
        activeAreaHeightConstraint?.constant = layout.activeAreaHeight
        panel.contentView?.layoutSubtreeIfNeeded()
        return layout
    }
}
