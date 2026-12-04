import Foundation
import Network
import SwiftUI

enum StreamResolution: String, CaseIterable, Identifiable {
    case hd720 = "1280 × 720"
    case fullHD = "1920 × 1080"

    var id: String { rawValue }
    var size: (width: Int, height: Int) {
        switch self {
        case .hd720: return (1280, 720)
        case .fullHD: return (1920, 1080)
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var receivers: [DiscoveredReceiver] = []
    @Published var selectedReceiverID: String?
    @Published var manualAddress: String = ""
    @Published var resolution: StreamResolution = .fullHD
    @Published var fps: Int = 60
    @Published var bitrateMbps: Double = 12
    @Published var status: String = "Idle"
    @Published var isStreaming = false
    @Published var isBusy = false

    private let browser = ReceiverBrowser()
    private var pipeline: StreamingPipeline?

    init() {
        browser.onChange = { [weak self] list in
            guard let self else { return }
            self.receivers = list
            if self.selectedReceiverID == nil || !list.contains(where: { $0.id == self.selectedReceiverID }) {
                self.selectedReceiverID = list.first?.id
            }
        }
        browser.start()
    }

    var canStart: Bool {
        !isBusy && (selectedReceiverID != nil || !manualAddress.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    func toggle() {
        if isStreaming { stop() } else { start() }
    }

    func start() {
        guard let endpoint = resolveEndpoint() else {
            status = "Pick a TV or type its IP address"
            return
        }
        let size = resolution.size
        let pipeline = StreamingPipeline(settings: .init(width: size.width, height: size.height,
                                                         fps: fps, bitrate: Int(bitrateMbps * 1_000_000)))
        pipeline.onStatus = { [weak self] text in
            DispatchQueue.main.async { self?.status = text }
        }
        pipeline.onEnded = { [weak self] reason in
            DispatchQueue.main.async {
                guard let self, self.isStreaming else { return }
                self.stop()
                if let reason { self.status = reason }
            }
        }
        self.pipeline = pipeline
        isBusy = true
        status = "Starting…"

        Task {
            do {
                try await pipeline.start(endpoint: endpoint)
                isStreaming = true
            } catch {
                self.pipeline = nil
                status = error.localizedDescription
            }
            isBusy = false
        }
    }

    func stop() {
        guard let pipeline else { return }
        self.pipeline = nil
        isStreaming = false
        isBusy = true
        Task {
            await pipeline.stop()
            status = "Stopped"
            isBusy = false
        }
    }

    private func resolveEndpoint() -> NWEndpoint? {
        let manual = manualAddress.trimmingCharacters(in: .whitespaces)
        if !manual.isEmpty {
            // Accept "192.168.1.20" or "192.168.1.20:47800"
            let parts = manual.split(separator: ":")
            let host = String(parts[0])
            let port = parts.count > 1 ? UInt16(parts[1]) ?? WireProtocol.defaultPort : WireProtocol.defaultPort
            return .hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        }
        return receivers.first { $0.id == selectedReceiverID }?.endpoint
    }
}
