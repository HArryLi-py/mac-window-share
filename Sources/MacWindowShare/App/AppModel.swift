import Foundation
import Combine
import AppKit
import Network
import CoreMedia
import CoreVideo
import Shared

public struct SessionStats: Equatable, Sendable {
    public var fps: Double = 0
    public var bitrateKbps: Int = 0
    public var latencyMs: Int = 0

    public init(fps: Double = 0, bitrateKbps: Int = 0, latencyMs: Int = 0) {
        self.fps = fps
        self.bitrateKbps = bitrateKbps
        self.latencyMs = latencyMs
    }
}

// MARK: - Video pipelines (off the main actor)

final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flagged = false

    func set() {
        lock.lock()
        flagged = true
        lock.unlock()
    }

    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let value = flagged
        flagged = false
        return value
    }
}

final class SampleStats: @unchecked Sendable {
    private let lock = NSLock()
    private var frames = 0
    private var bytes = 0

    func record(bytes: Int) {
        lock.lock()
        frames += 1
        self.bytes += bytes
        lock.unlock()
    }

    func take() -> (frames: Int, bytes: Int) {
        lock.lock()
        defer { lock.unlock() }
        let result = (frames, bytes)
        frames = 0
        bytes = 0
        return result
    }
}

/// Owns the H.264 encoder and feeds encoded samples to the peer.
final class VideoSendPipeline: @unchecked Sendable {
    var onSample: ((VideoEncoder.Sample) -> Void)?
    var onParameterSets: ((VideoEncoder.ParameterSets) -> Void)?

    var parameterSets: VideoEncoder.ParameterSets? {
        lock.lock()
        defer { lock.unlock() }
        return _parameterSets
    }

    private let lock = NSLock()
    private var encoder: VideoEncoder?
    private var configuredSize = CGSize.zero
    private var _parameterSets: VideoEncoder.ParameterSets?
    private var targetFPS = 30
    private var targetBitrate = 10_000_000
    private var appliedBitrate = 0

    func setTargets(fps: Int, bitrate: Int) {
        lock.lock()
        targetFPS = fps
        targetBitrate = bitrate
        lock.unlock()
    }

    func encode(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)

        lock.lock()
        let fps = targetFPS
        let bitrate = targetBitrate
        var bitrateToApply: Int?

        if encoder == nil || Int(configuredSize.width) != width || Int(configuredSize.height) != height {
            let newEncoder = VideoEncoder()
            newEncoder.onSample = { [weak self] sample in
                self?.onSample?(sample)
            }
            newEncoder.onParameterSets = { [weak self] parameterSets in
                guard let self else { return }
                self.lock.lock()
                self._parameterSets = parameterSets
                self.lock.unlock()
                self.onParameterSets?(parameterSets)
            }
            try? newEncoder.configure(width: width, height: height, fps: fps, bitrate: bitrate)
            encoder?.invalidate()
            encoder = newEncoder
            configuredSize = CGSize(width: width, height: height)
            appliedBitrate = bitrate
        } else if appliedBitrate != bitrate {
            appliedBitrate = bitrate
            bitrateToApply = bitrate
        }

        let active = encoder
        lock.unlock()

        if let bitrateToApply {
            active?.updateBitrate(bitrateToApply)
        }
        active?.encode(pixelBuffer, presentationTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
    }

    func requestKeyframe() {
        lock.lock()
        let active = encoder
        lock.unlock()
        active?.requestKeyframe()
    }

    func reset() {
        lock.lock()
        let active = encoder
        encoder = nil
        configuredSize = .zero
        _parameterSets = nil
        lock.unlock()
        active?.invalidate()
    }
}

/// Owns the H.264 decoder and renders decoded frames.
final class VideoReceivePipeline: @unchecked Sendable {
    let renderer: PeerVideoRenderer
    var onDecodeFailure: (() -> Void)?

    private let queue = DispatchQueue(label: "com.macwindowshare.v2.video.receive")
    private var decoder: VideoDecoder?

    init(renderer: PeerVideoRenderer = PeerVideoRenderer()) {
        self.renderer = renderer
    }

    func handle(_ envelope: MessageEnvelope) {
        queue.async { [weak self] in
            guard let self else { return }
            switch envelope.type {
            case .videoConfig:
                guard let config = VideoConfigMessage.decode(from: envelope.payload) else { return }
                let newDecoder = VideoDecoder()
                newDecoder.onFrame = { [weak self] pixelBuffer, pts in
                    self?.renderer.enqueue(pixelBuffer, pts: pts)
                }
                newDecoder.onDecodeFailure = { [weak self] in
                    self?.onDecodeFailure?()
                }
                try? newDecoder.configure(sps: config.sps, pps: config.pps)
                self.decoder?.invalidate()
                self.decoder = newDecoder
                // A new format description invalidates queued samples in the layer.
                self.renderer.flush()

            case .videoSample:
                guard let header = VideoSampleHeader.decode(from: envelope.payload),
                      envelope.payload.count > 13 else { return }
                let avcc = Data(envelope.payload.dropFirst(13))
                self.decoder?.decode(avcc, ptsMicros: header.ptsMicros, isKeyframe: header.isKeyframe)

            default:
                break
            }
        }
    }

    func reset() {
        queue.async { [weak self] in
            self?.decoder?.invalidate()
            self?.decoder = nil
            self?.renderer.flush()
        }
    }
}

// MARK: - AppModel

@MainActor
public final class AppModel: ObservableObject {

    public enum SessionState: Equatable {
        case idle
        case hosting
        case connecting
        case connected(peerName: String)
        case reconnecting
        case failed(String)
    }

    public enum ManualConnectError: LocalizedError {
        case invalidFormat

        public var errorDescription: String? {
            "请输入 IP:端口，例如 192.168.1.5:59002"
        }
    }

    @Published public private(set) var state: SessionState = .idle
    @Published public private(set) var stats = SessionStats()
    @Published public private(set) var controlRole: ControlRole = .idle

    public var onRemoteControlChanged: ((ControlRole) -> Void)?

    public let videoRenderer: PeerVideoRenderer
    public let settings: SettingsStore
    public let pairingList = PairingListModel()
    let transferCenter = TransferCenter()
    @Published var sharesVideo = false {
        didSet {
            if !sharesVideo { selectedWindow = nil }
        }
    }
    @Published var selectedWindow: ShareableWindow?
    @Published private(set) var peerSharesVideo = false
    @Published private(set) var controlIssue: String?
    @Published private(set) var sessionKey: PairingKey?
    @Published var joiningCode = ""
    @Published private(set) var peerAllowsControl = false
    @Published private(set) var peerSupportsWindowCollaboration = false
    @Published private(set) var peerWindowPermission: UUID?
    @Published private(set) var allowsWindowCollaboration = false
    private var localWindowPermission: UUID?
    private var sharedWindowInput: SharedWindowInput?
    private var edgeNeedsExit = false


    public var peerSide: PeerSide {
        Self.effectivePeerSide(auto: settings.autoPeerSide,
                               configured: settings.peerSide,
                               isHosting: isHosting)
    }

    /// The host keeps its peer on the right; the joining Mac keeps its peer on
    /// the left. So an exit through one Mac's right edge enters the other at
    /// its left edge.
    public nonisolated static func effectivePeerSide(auto: Bool, configured: PeerSide, isHosting: Bool) -> PeerSide {
        guard auto else { return configured }
        return isHosting ? .right : .left
    }

    public var listenerPort: NWEndpoint.Port? {
        connection.listenerPort
    }

    public var isConnected: Bool {
        connection.isConnected
    }

    @Published public var allowRemoteControl = false {
        didSet {
            let granted = allowRemoteControl && selectedWindow == nil
            if !granted && controlState.role == .controlled { releaseControl() }
            if connection.isConnected {
                connection.send(.controlPermission, payload: Data([granted ? 1 : 0]))
            }
        }
    }

    private let connection = PeerConnection()
    private let capture = ScreenCaptureEngine()
    private let sendPipeline: VideoSendPipeline
    private let receivePipeline: VideoReceivePipeline
    private var deviceName = "Mac"

    private let sampleStats = SampleStats()
    private let decodeFailureFlag = AtomicFlag()
    private var adaptive: AdaptiveQualityController
    private var statsTimer: Timer?
    private var lastCaptureFPS = 0
    private var lastCaptureScale: Double = 0
    private var lastEndpoint: NWEndpoint?
    private var reconnectTask: Task<Void, Never>?
    private var reconnecting = false
    private var leaving = false
    private var isHosting = false

    private var controlState = RemoteControlState()
    private let desktop: DesktopControl
    private var heldButtons: [MouseButton] = []
    private var enteredEdge: PeerSide?
    private var lastHeartbeat = Date()
    private var edgeDetector = EdgeTakeoverDetector(dwell: 0.08)
    private var departureY = 0.5
    private var heldKeys = Set<UInt16>()
    private var edgeTimer: Timer?
    private var suppressIdleState = false

    public convenience init(settings: SettingsStore? = nil) {
        self.init(settings: settings, desktop: MacDesktopControl())
    }

    init(settings: SettingsStore?, desktop: DesktopControl,
         approveIncoming: (@MainActor (String) -> Bool)? = nil) {
        self.desktop = desktop
        let resolvedSettings = settings ?? SettingsStore()
        self.settings = resolvedSettings
        self.adaptive = AdaptiveQualityController(initialBitrate: resolvedSettings.bitrateMbps * 1_000_000,
                                                  maxFPS: resolvedSettings.fps)
        let send = VideoSendPipeline()
        let receive = VideoReceivePipeline()
        sendPipeline = send
        receivePipeline = receive
        videoRenderer = receive.renderer

        transferCenter.send = { [weak self] data in
            guard let self, self.connection.isConnected else { return }
            self.connection.send(.transfer, payload: data)
        }

        connection.approveIncoming = approveIncoming ?? { [weak self] address in
            let alert = NSAlert()
            if self?.sharesVideo == true {
                alert.messageText = self?.selectedWindow == nil ? "允许对方查看整个主屏幕？" : "允许对方查看所选窗口？"
            } else {
                alert.messageText = "允许对方建立键鼠连接？"
            }
            alert.informativeText = "来源地址 " + address + "。对方已通过配对码验证。请核对地址，远程控制需要另行开启。"
            alert.addButton(withTitle: "拒绝")
            alert.addButton(withTitle: "允许共享")
            return alert.runModal() == .alertSecondButtonReturn
        }
        connection.onMessage = { envelope in
            switch envelope.type {
            case .videoConfig, .videoSample:
                receive.handle(envelope)
            default:
                Task { @MainActor [weak self] in
                    self?.handleControl(envelope)
                }
            }
        }

        connection.onStateChange = { state in
            Task { @MainActor [weak self] in
                self?.handleConnectionState(state)
            }
        }

        let connection = self.connection
        let sampleStats = self.sampleStats
        send.onSample = { sample in
            sampleStats.record(bytes: sample.data.count)
            let header = VideoSampleHeader(
                isKeyframe: sample.isKeyframe,
                ptsMicros: sample.ptsMicros,
                width: UInt16(clamping: sample.width),
                height: UInt16(clamping: sample.height)
            )
            var payload = header.encode()
            payload.append(sample.data)
            connection.send(.videoSample, payload: payload)
        }
        send.onParameterSets = { parameterSets in
            connection.send(.videoConfig,
                            payload: VideoConfigMessage(sps: parameterSets.sps,
                                                        pps: parameterSets.pps).encode())
        }

        send.setTargets(fps: resolvedSettings.fps,
                        bitrate: resolvedSettings.bitrateMbps * 1_000_000)

        let failureFlag = self.decodeFailureFlag
        receive.onDecodeFailure = {
            failureFlag.set()
            connection.send(.requestKeyframe, payload: Data())
        }

        let captureEngine = self.capture
        captureEngine.onFrame = { sampleBuffer in
            guard connection.isConnected else { return }
            send.encode(sampleBuffer)
        }
        captureEngine.onStopped = { [weak self] error in
            Task { @MainActor in
                self?.handleCaptureStopped(error)
            }
        }
    }

    // MARK: - Session lifecycle

    /// Connects without Bonjour, using the address shown on the host's screen.
    public func connectManually(_ input: String) async throws {
        guard let endpoint = ManualEndpoint.parse(input) else {
            throw ManualConnectError.invalidFormat
        }
        try await join(endpoint: endpoint)
    }

    public func startBrowsing() {
        guard case .idle = state else { return }
        pairingList.replace(with: [])
        connection.onPeersChanged = { [weak self] peers in
            Task { @MainActor in
                guard let self, case .idle = self.state else { return }
                self.pairingList.replace(with: peers)
            }
        }
        try? connection.startBrowsing()
    }

    public func host(deviceName: String, port: NWEndpoint.Port? = nil, key: PairingKey = PairingKey()) async throws {
        guard case .idle = state else { return }
        state = .connecting
        self.deviceName = deviceName
        joiningCode = ""
        sessionKey = key
        suppressIdleState = false
        do {
            if sharesVideo {
                try await capture.start(fps: settings.fps, scale: settings.resolutionScale,
                                        showsCursor: settings.showRemoteCursor, window: selectedWindow)
            }
            guard sessionKey == key else { throw CancellationError() }
            try connection.startAdvertising(deviceName: deviceName, key: key, port: port)
        } catch {
            guard sessionKey == key else { throw CancellationError() }
            await capture.stop()
            guard sessionKey == key else { throw CancellationError() }
            suppressIdleState = true
            sessionKey = nil
            connection.stop()
            state = .failed(error.localizedDescription)
            throw error
        }
        isHosting = true
        state = .hosting
        lastCaptureFPS = settings.fps
        lastCaptureScale = settings.resolutionScale
        startStatsTimer()
        startEdgeTimer()
    }

    public func join(endpoint: NWEndpoint) async throws {
        guard case .idle = state, let key = PairingKey(code: joiningCode) else {
            throw NWError.posix(.EINVAL)
        }
        joiningCode = ""
        sessionKey = key
        deviceName = ProcessInfo.processInfo.hostName
        suppressIdleState = false
        state = .connecting
        do {
            try await connection.connect(to: endpoint, key: key)
            guard sessionKey == key else { throw CancellationError() }
            if sharesVideo {
                try await capture.start(fps: settings.fps, scale: settings.resolutionScale,
                                        showsCursor: settings.showRemoteCursor, window: selectedWindow)
            }
        } catch {
            guard sessionKey == key else { throw CancellationError() }
            suppressIdleState = true
            sessionKey = nil
            connection.stop()
            state = .failed(error.localizedDescription)
            throw error
        }
        guard sessionKey == key else { throw CancellationError() }
        guard connection.isConnected else {
            await capture.stop()
            throw NWError.posix(.ECONNRESET)
        }
        lastEndpoint = endpoint
        lastCaptureFPS = settings.fps
        lastCaptureScale = settings.resolutionScale
        startStatsTimer()
        startEdgeTimer()
    }

    public func leave() async {
        guard !leaving else { return }
        leaving = true
        sessionKey = nil
        joiningCode = ""
        transferCenter.reset()
        resetWindowCollaboration()
        peerSharesVideo = false
        peerAllowsControl = false
        allowRemoteControl = false
        reconnecting = false
        reconnectTask?.cancel()
        reconnectTask = nil
        lastEndpoint = nil
        isHosting = false
        suppressIdleState = false
        stopStatsTimer()
        stopEdgeTimer()
        abortControl()
        connection.stop()
        await capture.stop()
        receivePipeline.reset()
        sendPipeline.reset()
        state = .idle
        leaving = false
    }

    func setWindowCollaboration(_ enabled: Bool) {
        if enabled {
            guard localWindowPermission == nil, connection.isConnected,
                  peerSupportsWindowCollaboration, let selectedWindow else { return }
            guard let input = SharedWindowInput(window: selectedWindow) else {
                controlIssue = "请在共享方开启辅助功能权限后重试。"
                return
            }
            controlIssue = nil
            sharedWindowInput = input
            localWindowPermission = UUID()
        } else {
            sharedWindowInput?.reset()
            sharedWindowInput = nil
            localWindowPermission = nil
        }
        allowsWindowCollaboration = enabled
        sendWindowCollaboration(.permission(localWindowPermission))
    }

    func sendWindowInteraction(_ input: WindowInteraction, permission: UUID) {
        guard controlRole == .idle, permission == peerWindowPermission else { return }
        sendWindowCollaboration(.input(permission, input))
    }

    private func sendWindowCollaboration(_ message: WindowCollaborationMessage) {
        guard connection.isConnected, peerSupportsWindowCollaboration,
              let payload = message.encode() else { return }
        connection.send(.windowCollaboration, payload: payload)
    }

    private func resetWindowCollaboration() {
        sharedWindowInput?.reset()
        sharedWindowInput = nil
        localWindowPermission = nil
        allowsWindowCollaboration = false
        peerWindowPermission = nil
        peerSupportsWindowCollaboration = false
    }

    // MARK: - Remote control

    public func takeControl() {
        guard connection.isConnected, peerAllowsControl else { return }
        guard sharedWindowInput == nil, controlState.beginControlling() else { return }

        let entryCursor = desktop.position
        let controlTap = desktop.tap

        controlTap.onMouseDelta = { [weak self] dx, dy in
            Task { @MainActor in self?.sendMouseDelta(dx: dx, dy: dy) }
        }
        controlTap.onButton = { [weak self] button, pressed in
            Task { @MainActor in self?.sendButton(button, pressed: pressed) }
        }
        controlTap.onKey = { [weak self] keyCode, pressed, modifiers in
            Task { @MainActor in self?.sendKey(keyCode: keyCode, pressed: pressed, modifiers: modifiers) }
        }
        controlTap.onScroll = { [weak self] dx, dy, phase in
            Task { @MainActor in self?.sendScroll(dx: dx, dy: dy, phase: phase) }
        }
        controlTap.onEscape = { [weak self] in
            Task { @MainActor in self?.releaseControl(reason: 2) }
        }

        controlIssue = nil
        let screen = CursorBoundary.linkedScreen(edge: peerSide)
        guard desktop.startCapture(at: CGPoint(x: screen.midX, y: screen.midY)) else {
            controlIssue = "请在本机开启辅助功能，并检查输入监控权限。"
            controlState.end()
            return
        }

        setControlRole(.controlling)

        let normalizedY = screen.height > 0
            ? Double((entryCursor.y - screen.minY) / screen.height)
            : 0.5
        departureY = min(max(normalizedY, 0), 1)
        lastHeartbeat = Date()
        connection.send(.takeControl,
                        payload: TakeControlMessage(edge: peerSide,
                                                    normalizedY: min(max(normalizedY, 0), 1)).encode())
    }

    public func releaseControl(reason: UInt8 = 0) {
        switch controlState.role {
        case .idle:
            break
        case .controlling:
            endControlling()
            connection.send(.releaseControl, payload: ReleaseControlMessage(reason: reason).encode())
        case .controlled:
            endControlled(notifyPeer: true, reason: reason)
        }
    }

    // MARK: - Private

    private func handleConnectionState(_ peerState: PeerConnection.State) {
        if case .browsing = peerState { return }
        if case .connected = peerState, !connection.isConnected { return }
        if case .idle = peerState, connection.isConnected { return }
        if case .advertising = peerState, connection.isConnected { return }
        allowRemoteControl = false
        resetWindowCollaboration()
        peerAllowsControl = false
        peerSharesVideo = false
        controlIssue = nil
        transferCenter.reset()
        switch peerState {
        case .connected(let peerName):
            reconnecting = false
            state = .connected(peerName: peerName)
            sendHello()
            connection.send(.sharingMode, payload: Data([sharesVideo ? 1 : 0]))
            if let parameterSets = sendPipeline.parameterSets {
                connection.send(.videoConfig,
                                payload: VideoConfigMessage(sps: parameterSets.sps,
                                                            pps: parameterSets.pps).encode())
            }
            sendPipeline.requestKeyframe()

        case .failed(let message):
            receivePipeline.reset()
            abortControl()
            if reconnecting { return }
            if let endpoint = lastEndpoint, settings.autoReconnect {
                beginReconnecting(to: endpoint)
            } else if isHosting {
                state = .hosting
            } else {
                stopDisconnectedSession()
                state = .failed(message)
            }

        case .idle:
            receivePipeline.reset()
            abortControl()
            if reconnecting || leaving || suppressIdleState { return }
            if isHosting {
                state = .hosting
                return
            }
            if let endpoint = lastEndpoint, settings.autoReconnect {
                beginReconnecting(to: endpoint)
            } else if lastEndpoint != nil {
                stopDisconnectedSession()
                state = .failed("对方已断开连接")
            } else {
                state = .idle
            }

        case .advertising:
            if isHosting && !reconnecting { state = .hosting }

        case .browsing, .connecting:
            break
        }
    }

    private func stopDisconnectedSession() {
        stopStatsTimer()
        stopEdgeTimer()
        lastEndpoint = nil
        sessionKey = nil
        sendPipeline.reset()
        let capture = self.capture
        Task { @MainActor [weak self] in
            guard self?.sessionKey == nil else { return }
            await capture.stop()
        }
    }

    private func beginReconnecting(to endpoint: NWEndpoint) {
        guard reconnectTask == nil else { return }
        reconnecting = true
        state = .reconnecting

        reconnectTask = Task { [weak self] in
            guard let self else { return }
            for _ in 0..<10 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                do {
                    guard let key = self.sessionKey else { break }
                    try await self.connection.connect(to: endpoint, key: key)
                    self.reconnectTask = nil
                    return
                } catch {
                    if Task.isCancelled { return }
                    continue
                }
            }
            guard !Task.isCancelled else { return }
            self.reconnectTask = nil
            self.reconnecting = false
            if case .reconnecting = self.state {
                self.stopDisconnectedSession()
                self.state = .failed("连接已断开")
            }
        }
    }

    private func handleControl(_ envelope: MessageEnvelope) {
        guard connection.isConnected else { return }
        switch envelope.type {
        case .windowCollaboration:
            guard peerSupportsWindowCollaboration,
                  let message = WindowCollaborationMessage.decode(from: envelope.payload) else { return }
            switch message {
            case .permission(let permission):
                peerWindowPermission = permission
            case .input(let permission, let input):
                guard permission == localWindowPermission, input == .cancel || controlRole == .idle else { return }
                sharedWindowInput?.apply(input)
            }

        case .sharingMode:
            peerSharesVideo = envelope.payload == Data([1])

        case .transfer:
            transferCenter.receive(envelope.payload)

        case .controlPermission:
            peerAllowsControl = envelope.payload == Data([1])
            if !peerAllowsControl && controlState.role == .controlling {
                releaseControl()
            }

        case .hello:
            guard let hello = HelloMessage.decode(from: envelope.payload) else { return }
            guard HelloMessage.isCompatible(version: hello.protocolVersion) else {
                connection.send(.bye, payload: Data([1]))
                state = .failed("协议版本不兼容，请升级两台 Mac 上的 App")
                connection.stop()
                return
            }
            peerSupportsWindowCollaboration = hello.supportsWindowCollaboration
            if case .connected = state {
                state = .connected(peerName: hello.deviceName)
            }

        case .takeControl:
            handleTakeControl(envelope)

        case .releaseControl:
            if controlState.role == .controlling {
                endControlling(y: ReleaseControlMessage.decode(from: envelope.payload)?.normalizedY)
            } else if controlState.role == .controlled {
                endControlled(notifyPeer: false, reason: 0)
            }

        case .rejectControl:
            if controlState.role == .controlling {
                controlIssue = "对方未接受接管，请检查对方的控制开关和辅助功能权限。"
                endControlling()
            }

        case .mouseDelta:
            guard controlState.role == .controlled,
                  let message = MouseDeltaMessage.decode(from: envelope.payload) else { return }
            guard message.dx.isFinite, message.dy.isFinite, let edge = enteredEdge else { return }
            let screen = CursorBoundary.linkedScreen(edge: edge)
            let point = desktop.move(dx: message.dx, dy: message.dy, dragging: heldButtons.last)
            let movingOut = edge == .left ? message.dx < 0 : message.dx > 0
            if heldButtons.isEmpty, movingOut,
               CursorBoundary.isAtExitEdge(point, screen: screen, edge: edge) {
                endControlled(notifyPeer: true, reason: 1, y: Double((point.y - screen.minY) / screen.height))
            }

        case .input:
            guard controlState.role == .controlled,
                  let event = InputEvent.decode(from: envelope.payload) else { return }
            switch event {
            case .mouse(_, _, let button, let pressed):
                heldButtons.removeAll { $0 == button }
                if pressed { heldButtons.append(button) }
                desktop.button(button, pressed: pressed)
            case .mouseDrag(_, _, let button):
                guard heldButtons.contains(button) else { return }
                _ = desktop.move(dx: 0, dy: 0, dragging: button)
            case .key(let keyCode, let pressed, let modifiers):
                if pressed { heldKeys.insert(keyCode) } else { heldKeys.remove(keyCode) }
                desktop.key(keyCode, pressed: pressed, modifiers: modifiers)
            }

        case .scroll:
            guard controlState.role == .controlled,
                  let message = ScrollMessage.decode(from: envelope.payload) else { return }
            guard message.dx.isFinite, message.dy.isFinite else { return }
            desktop.scroll(dx: message.dx, dy: message.dy, phase: message.phase)

        case .requestKeyframe:
            sendPipeline.requestKeyframe()

        case .stats:
            lastHeartbeat = Date()

        case .ping:
            lastHeartbeat = Date()
            connection.send(.pong, payload: envelope.payload)

        case .pong:
            lastHeartbeat = Date()
            guard let pong = PingMessage.decode(from: envelope.payload) else { return }
            let nowMicros = UInt64(Date().timeIntervalSince1970 * 1_000_000)
            let rttMillis = nowMicros > pong.sentMicros
                ? Int((nowMicros - pong.sentMicros) / 1000)
                : 0
            stats.latencyMs = rttMillis

        default:
            break
        }
    }

    // MARK: - Stats & adaptive quality

    private func startStatsTimer() {
        stopStatsTimer()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickStats()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        statsTimer = timer
    }

    private func stopStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = nil
    }

    private func startEdgeTimer() {
        stopEdgeTimer()
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.tickEdge()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeTimer = timer
    }

    private func stopEdgeTimer() {
        edgeTimer?.invalidate()
        edgeTimer = nil
    }

    private func tickEdge() {
        let now = Date()
        guard settings.edgeTakeover, peerAllowsControl, sharedWindowInput == nil,
              NSEvent.pressedMouseButtons == 0,
              connection.isConnected,
              controlState.role == .idle else {
            _ = edgeDetector.update(isAtEdge: false, now: now)
            return
        }
        let point = desktop.position
        let atEdge = CursorBoundary.isAtExitEdge(point, screen: CursorBoundary.linkedScreen(edge: peerSide), edge: peerSide)
        if !atEdge { edgeNeedsExit = false }
        if edgeDetector.update(isAtEdge: atEdge && !edgeNeedsExit, now: now) {
            takeControl()
        }
    }

    private func handleCaptureStopped(_ error: Error?) {
        guard !leaving, sessionKey != nil else { return }
        sessionKey = nil
        suppressIdleState = true
        resetWindowCollaboration()
        abortControl()
        stopStatsTimer()
        stopEdgeTimer()
        lastEndpoint = nil
        connection.stop()
        state = .failed(error.map { "屏幕采集停止：\($0.localizedDescription)" } ?? "屏幕采集停止")
    }

    private func tickStats() {
        let sample = sampleStats.take()
        stats = SessionStats(fps: Double(sample.frames),
                             bitrateKbps: sample.bytes * 8 / 1000,
                             latencyMs: 0)

        if controlState.role == .controlling {
            guard ControlledInputLock.isHeartbeatFresh(lastHeartbeat: lastHeartbeat) else {
                releaseControl(reason: 3)
                return
            }
            // Ping doubles as the heartbeat: the controlled Mac unlocks itself
            // after 5s without one, and the pong measures RTT.
            let nowMicros = UInt64(Date().timeIntervalSince1970 * 1_000_000)
            connection.send(.ping, payload: PingMessage(sentMicros: nowMicros).encode())
        } else if controlState.role == .controlled {
            let fresh = ControlledInputLock.isHeartbeatFresh(lastHeartbeat: lastHeartbeat)
            if !ControlledInputLock.shouldRemainLocked(controlActive: true,
                                                       connectionAlive: connection.isConnected,
                                                       heartbeatFresh: fresh) {
                endControlled(notifyPeer: true, reason: 3)
                return
            }
        }

        guard sharesVideo else { return }
        if decodeFailureFlag.take() {
            adaptive.recordDecodeFailure()
        }

        if settings.autoQuality {
            adaptive.record(queueDepth: connection.sendQueueDepth)
        }

        let targetFPS = settings.autoQuality ? adaptive.recommendedFPS : settings.fps
        let targetBitrate = settings.autoQuality
            ? adaptive.recommendedBitrate
            : settings.bitrateMbps * 1_000_000

        sendPipeline.setTargets(fps: targetFPS, bitrate: targetBitrate)

        if targetFPS != lastCaptureFPS || settings.resolutionScale != lastCaptureScale {
            lastCaptureFPS = targetFPS
            lastCaptureScale = settings.resolutionScale
            capture.update(fps: targetFPS, scale: settings.resolutionScale)
        }

        if adaptive.shouldRequestKeyframe {
            sendPipeline.requestKeyframe()
            adaptive.clearKeyframeRequest()
        }
    }

    private func handleTakeControl(_ envelope: MessageEnvelope) {
        guard let message = TakeControlMessage.decode(from: envelope.payload) else { return }
        guard connection.isConnected else { return }

        guard selectedWindow == nil, allowRemoteControl, message.normalizedY.isFinite, controlState.beginControlled() else {
            connection.send(.rejectControl, payload: RejectControlMessage(reason: 1).encode())
            return
        }

        // Enter on the side where the controller sits on *this* Mac's screen.
        let entryEdge = peerSide
        enteredEdge = entryEdge
        lastHeartbeat = Date()
        setControlRole(.controlled)

        let screen = CursorBoundary.linkedScreen(edge: entryEdge)
        let normalizedY = min(max(message.normalizedY, 0), 1)
        let y = screen.minY + CGFloat(normalizedY) * (screen.height - 1)
        let point: CGPoint
        switch entryEdge {
        case .left:
            point = CGPoint(x: screen.minX + 40, y: y)
        case .right:
            point = CGPoint(x: screen.maxX - 40, y: y)
        }
        let peerName: String
        if case .connected(let name) = state {
            peerName = name
        } else {
            peerName = "另一台 Mac"
        }
        let engaged = desktop.engage(at: point, peerName: peerName) { [weak self] in
            Task { @MainActor in self?.releaseControl(reason: 2) }
        }
        if !engaged {
            controlIssue = "无法启用键鼠控制，请检查辅助功能权限。"
            endControlled(notifyPeer: true, reason: 4)
            allowRemoteControl = false
        }
    }

    private func endControlled(notifyPeer: Bool, reason: UInt8, y: Double? = nil) {
        guard controlState.role == .controlled else { return }
        for button in heldButtons { desktop.button(button, pressed: false) }
        heldButtons.removeAll()
        for key in heldKeys { desktop.key(key, pressed: false, modifiers: []) }
        heldKeys.removeAll()
        desktop.release()
        controlState.end()
        edgeNeedsExit = true
        enteredEdge = nil
        setControlRole(.idle)
        if notifyPeer {
            connection.send(.releaseControl, payload: ReleaseControlMessage(reason: reason, normalizedY: y).encode())
        }
    }

    private func abortControl() {
        switch controlState.role {
        case .idle:
            break
        case .controlling:
            endControlling()
        case .controlled:
            endControlled(notifyPeer: false, reason: 3)
        }
    }

    private func setControlRole(_ role: ControlRole) {
        controlRole = role
        onRemoteControlChanged?(role)
    }

    // MARK: - Input forwarding

    private func sendMouseDelta(dx: Double, dy: Double) {
        guard controlState.role == .controlling else { return }
        let sensitivity = settings.sensitivity
        connection.send(.mouseDelta,
                        payload: MouseDeltaMessage(dx: InputMath.scaledDelta(dx, sensitivity: sensitivity),
                                                   dy: InputMath.scaledDelta(dy, sensitivity: sensitivity)).encode())
    }

    private func sendButton(_ button: MouseButton, pressed: Bool) {
        guard controlState.role == .controlling else { return }
        let event = InputEvent.mouse(x: 0, y: 0, button: button, pressed: pressed)
        connection.send(.input, payload: event.encode())
    }

    private func sendKey(keyCode: UInt16, pressed: Bool, modifiers: KeyModifiers) {
        guard controlState.role == .controlling else { return }
        let event = InputEvent.key(keyCode: keyCode, pressed: pressed, modifiers: modifiers)
        connection.send(.input, payload: event.encode())
    }

    private func sendScroll(dx: Double, dy: Double, phase: UInt8) {
        guard controlState.role == .controlling else { return }
        connection.send(.scroll, payload: ScrollMessage(dx: dx, dy: dy, phase: phase).encode())
    }

    // MARK: - Coordinates / windows

    /// Put the local cursor back on the boundary we left through, so handing
    /// control back feels like returning from the peer's screen.
    private func endControlling(y: Double? = nil) {
        let screen = CursorBoundary.linkedScreen(edge: peerSide)
        let height = screen.minY + (screen.height - 1) * CGFloat(y ?? departureY)
        let point: CGPoint
        switch peerSide {
        case .left:
            point = CGPoint(x: screen.minX + 12, y: height)
        case .right:
            point = CGPoint(x: screen.maxX - 12, y: height)
        }
        desktop.stopCapture(returningTo: point)
        controlState.end()
        setControlRole(.idle)
    }

    private func sendHello() {
        let size = NSScreen.main?.frame.size ?? .zero
        let hello = HelloMessage(
            protocolVersion: 2,
            deviceName: deviceName,
            screenWidth: UInt16(clamping: Int(size.width)),
            screenHeight: UInt16(clamping: Int(size.height)),
            peerSide: peerSide,
            supportsWindowCollaboration: true
        )
        connection.send(.hello, payload: hello.encode())
    }
}