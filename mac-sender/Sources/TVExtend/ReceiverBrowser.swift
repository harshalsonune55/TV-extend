import Foundation
import Network

struct DiscoveredReceiver: Identifiable, Hashable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
}

/// Finds TVs running the receiver app on the local network (Bonjour / mDNS).
final class ReceiverBrowser: @unchecked Sendable {
    var onChange: (([DiscoveredReceiver]) -> Void)?
    private var browser: NWBrowser?

    func start() {
        let browser = NWBrowser(for: .bonjour(type: WireProtocol.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let receivers = results.compactMap { result -> DiscoveredReceiver? in
                guard case let .service(name, _, _, _) = result.endpoint else { return nil }
                return DiscoveredReceiver(id: name, name: name, endpoint: result.endpoint)
            }
            .sorted { $0.name < $1.name }
            DispatchQueue.main.async { self?.onChange?(receivers) }
        }
        browser.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("[TVExtend] Bonjour browse failed: \(error)") }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
    }
}
