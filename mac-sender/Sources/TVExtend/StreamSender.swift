import Foundation
import Network

/// TCP connection to the Google TV receiver.
/// Handles framing, back-pressure (dropping frames when Wi-Fi can't keep up)
/// and keyframe requests coming back from the TV.
final class StreamSender: @unchecked Sendable {
    enum State {
        case connecting
        case connected
        case waiting(String)
        case failed(String)
        case closed
    }

    var onStateChange: ((State) -> Void)?
    /// The encoder must produce a keyframe as soon as possible.
    var onKeyframeNeeded: (() -> Void)?

    private let queue = DispatchQueue(label: "tvextend.sender", qos: .userInteractive)
    private var connection: NWConnection?
    private var isReady = false
    private var inFlight = 0
    private var waitingForKeyframe = true

    /// If more than this many frames are queued in the socket, the network is
    /// behind — drop frames instead of letting latency pile up.
    private let maxInFlight = 3

    private let width: Int
    private let height: Int
    private let fps: Int

    init(width: Int, height: Int, fps: Int) {
        self.width = width
        self.height = height
        self.fps = fps
    }

    func connect(to endpoint: NWEndpoint) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 6
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let params = NWParameters(tls: nil, tcp: tcp)
        params.serviceClass = .interactiveVideo

        let conn = NWConnection(to: endpoint, using: params)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .preparing:
                self.onStateChange?(.connecting)
            case .ready:
                self.isReady = true
                self.waitingForKeyframe = true
                conn.send(content: WireProtocol.hello(width: self.width, height: self.height, fps: self.fps),
                          completion: .contentProcessed { _ in })
                self.onStateChange?(.connected)
                self.onKeyframeNeeded?()
                self.receiveHeader(on: conn)
            case .waiting(let error):
                self.isReady = false
                self.onStateChange?(.waiting(error.localizedDescription))
            case .failed(let error):
                self.isReady = false
                self.onStateChange?(.failed(error.localizedDescription))
            case .cancelled:
                self.isReady = false
                self.onStateChange?(.closed)
            default:
                break
            }
        }
        connection = conn
        conn.start(queue: queue)
    }

    func close() {
        queue.async {
            self.connection?.cancel()
            self.connection = nil
            self.isReady = false
        }
    }

    /// Called from the encoder thread.
    func send(_ annexB: Data, isKeyframe: Bool, ptsMicros: UInt64) {
        queue.async {
            guard self.isReady, let conn = self.connection else { return }

            if self.waitingForKeyframe && !isKeyframe { return }

            if self.inFlight >= self.maxInFlight && !isKeyframe {
                // Dropping a P-frame breaks every frame after it until the next
                // keyframe, so skip forward to a fresh keyframe.
                self.waitingForKeyframe = true
                self.onKeyframeNeeded?()
                return
            }
            if isKeyframe { self.waitingForKeyframe = false }

            self.inFlight += 1
            conn.send(content: WireProtocol.frame(annexB, isKeyframe: isKeyframe, ptsMicros: ptsMicros),
                      completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.inFlight -= 1
                if let error { NSLog("[TVExtend] send error: \(error)") }
            })
        }
    }

    // MARK: - Messages from the TV

    private func receiveHeader(on conn: NWConnection) {
        conn.receive(minimumIncompleteLength: WireProtocol.headerSize,
                     maximumLength: WireProtocol.headerSize) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, data.count == WireProtocol.headerSize {
                let type = data[data.startIndex]
                let length = data.dropFirst().reduce(0) { ($0 << 8) | Int($1) }
                if length > 0 {
                    self.skip(length, on: conn) { self.handle(type: type); self.receiveHeader(on: conn) }
                    return
                }
                self.handle(type: type)
            }
            if isComplete || error != nil {
                self.peerClosed(conn)
                return
            }
            self.receiveHeader(on: conn)
        }
    }

    private func skip(_ count: Int, on conn: NWConnection, then next: @escaping () -> Void) {
        conn.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                self?.peerClosed(conn)
                return
            }
            next()
        }
    }

    /// The TV app was closed or the network dropped.
    private func peerClosed(_ conn: NWConnection) {
        guard conn === connection, isReady else { return }
        isReady = false
        onStateChange?(.failed("the TV closed the connection"))
    }

    private func handle(type: UInt8) {
        if type == WireProtocol.typeKeyframeRequest {
            waitingForKeyframe = true
            onKeyframeNeeded?()
        }
    }
}
