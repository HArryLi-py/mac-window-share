import SwiftUI
import AVFoundation
import CoreMedia
import CoreVideo
import AppKit
import Shared

/// Renders decoded frames for the peer's screen.
public final class PeerVideoRenderer: @unchecked Sendable {

    public let displayLayer: AVSampleBufferDisplayLayer

    public var bufferDepth: Int {
        lock.lock()
        defer { lock.unlock() }
        return _bufferDepth
    }

    private let lock = NSLock()
    private var _bufferDepth = 0
    private var _imageSize: CGSize?

    var imageSize: CGSize? {
        lock.withLock { _imageSize }
    }

    public init() {
        displayLayer = AVSampleBufferDisplayLayer()
        displayLayer.videoGravity = .resizeAspect
    }

    public func enqueue(_ pixelBuffer: CVPixelBuffer, pts: CMTime) {
        guard let sampleBuffer = Self.makeSampleBuffer(pixelBuffer, pts: pts) else { return }

        lock.lock()
        defer { lock.unlock() }
        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        if !displayLayer.isReadyForMoreMediaData {
            displayLayer.flush()
        }
        displayLayer.enqueue(sampleBuffer)
        _imageSize = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        _bufferDepth += 1
    }

    public func flush() {
        displayLayer.flush()
        lock.lock()
        _bufferDepth = 0
        _imageSize = nil
        lock.unlock()
    }

    private static func makeSampleBuffer(_ pixelBuffer: CVPixelBuffer, pts: CMTime) -> CMSampleBuffer? {
        var format: CMFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &format
        ) == noErr, let format else { return nil }

        var timing = CMSampleTimingInfo(duration: .invalid,
                                        presentationTimeStamp: pts,
                                        decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }

        return sampleBuffer
    }
}

/// AppKit view that hosts the peer's video layer.
public final class PeerVideoNSView: NSView {
    private let renderer: PeerVideoRenderer
    private var pointerTracking: NSTrackingArea?
    private var pressed = false
    private var pointerInImage = false
    private var lastHover = TimeInterval.zero
    var onInteraction: ((WindowInteraction) -> Void)?

    public override var acceptsFirstResponder: Bool { onInteraction != nil }

    public init(renderer: PeerVideoRenderer) {
        self.renderer = renderer
        super.init(frame: .zero)
        wantsLayer = true
        layer = renderer.displayLayer
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func layout() {
        super.layout()
        renderer.displayLayer.frame = bounds
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let pointerTracking { removeTrackingArea(pointerTracking) }
        let tracking = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                      owner: self)
        addTrackingArea(tracking)
        pointerTracking = tracking
    }

    public override func mouseMoved(with event: NSEvent) {
        guard let onInteraction, event.timestamp - lastHover >= 0.05 else { return }
        lastHover = event.timestamp
        if let point = imagePoint(for: event) {
            pointerInImage = true
            onInteraction(.hover(point))
        } else if pointerInImage {
            cancelInteraction()
        }
    }

    public override func mouseExited(with event: NSEvent) {
        if !pressed { cancelInteraction() }
    }

    public override func mouseDown(with event: NSEvent) {
        guard let onInteraction, let point = imagePoint(for: event), window?.makeFirstResponder(self) == true else { return }
        pressed = true
        onInteraction(.button(point, down: true, clicks: event.clickCount))
    }

    public override func mouseDragged(with event: NSEvent) {
        guard pressed else { return }
        guard let point = imagePoint(for: event) else { cancelInteraction(); return }
        onInteraction?(.drag(point))
    }

    public override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        pressed = false
        guard let point = imagePoint(for: event) else { cancelInteraction(); return }
        onInteraction?(.button(point, down: false, clicks: event.clickCount))
    }

    public override func scrollWheel(with event: NSEvent) {
        guard let point = imagePoint(for: event) else { return }
        let horizontal = Int32(min(max(event.scrollingDeltaX, -1000), 1000))
        let vertical = Int32(min(max(event.scrollingDeltaY, -1000), 1000))
        onInteraction?(.scroll(point, horizontal: horizontal, vertical: vertical))
    }

    public override func keyDown(with event: NSEvent) {
        guard onInteraction != nil, window?.isKeyWindow == true,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            cancelInteraction()
            window?.makeFirstResponder(nil)
            return
        }
        onInteraction?(.key(event.keyCode, down: true, shift: event.modifierFlags.contains(.shift)))
    }

    public override func keyUp(with event: NSEvent) {
        onInteraction?(.key(event.keyCode, down: false, shift: event.modifierFlags.contains(.shift)))
    }

    public override func resignFirstResponder() -> Bool {
        cancelInteraction()
        return super.resignFirstResponder()
    }

    func cancelInteraction() {
        pointerInImage = false
        pressed = false
        onInteraction?(.cancel)
    }

    private func imagePoint(for event: NSEvent) -> WindowPoint? {
        guard let size = renderer.imageSize, size.width > 0, size.height > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return Self.imagePoint(at: point, in: bounds, imageSize: size, isFlipped: isFlipped)
    }

    static func imagePoint(at point: CGPoint, in bounds: CGRect, imageSize: CGSize, isFlipped: Bool) -> WindowPoint? {
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        guard scale > 0, scale.isFinite else { return nil }
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        let image = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        guard image.contains(point) else { return nil }
        let y = (point.y - image.minY) / height
        return WindowPoint(x: (point.x - image.minX) / width, y: isFlipped ? y : 1 - y)
    }
}

public struct PeerVideoView: NSViewRepresentable {
    public let renderer: PeerVideoRenderer

    public init(renderer: PeerVideoRenderer) {
        self.renderer = renderer
    }

    var onInteraction: ((WindowInteraction) -> Void)?

    init(renderer: PeerVideoRenderer, onInteraction: ((WindowInteraction) -> Void)?) {
        self.renderer = renderer
        self.onInteraction = onInteraction
    }

    public func makeNSView(context: Context) -> PeerVideoNSView {
        let view = PeerVideoNSView(renderer: renderer)
        view.onInteraction = onInteraction
        return view
    }

    public func updateNSView(_ nsView: PeerVideoNSView, context: Context) {
        if onInteraction == nil && nsView.onInteraction != nil {
            nsView.cancelInteraction()
        }
        nsView.onInteraction = onInteraction
    }

    public static func dismantleNSView(_ nsView: PeerVideoNSView, coordinator: ()) {
        nsView.cancelInteraction()
    }
}