import Foundation
import Network

struct DiscoveredMacServer: Identifiable, Hashable, Sendable {
    let id: String
    let serviceName: String
    let hostDisplayName: String
    let endpoint: NWEndpoint
}

/// Discovers macOS `iPhoneDeckAgent` instances over local Wi-Fi via Bonjour (`_iphonedeck._tcp`)
/// using Apple's native `NWBrowser` (no Android-style MulticastLock required on iOS).
final class BonjourBrowser: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.iphonedeck.bonjour.browser", qos: .utility)
    private var browser: NWBrowser?
    private let onServersChanged: @Sendable ([DiscoveredMacServer]) -> Void

    init(onServersChanged: @escaping @Sendable ([DiscoveredMacServer]) -> Void) {
        self.onServersChanged = onServersChanged
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.browser == nil else { return }
            let params = NWParameters()
            params.includePeerToPeer = false
            let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: "_iphonedeck._tcp", domain: nil)
            let newBrowser = NWBrowser(for: descriptor, using: params)

            newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                let mapped: [DiscoveredMacServer] = results.compactMap { result in
                    guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                    var hostLabel = name.replacingOccurrences(of: "iPhoneDeck-", with: "")
                    if case .bonjour(let txt) = result.metadata,
                       let hostFromTxt = txt["host"], !hostFromTxt.isEmpty {
                        hostLabel = hostFromTxt
                    }
                    return DiscoveredMacServer(
                        id: name,
                        serviceName: name,
                        hostDisplayName: hostLabel,
                        endpoint: result.endpoint
                    )
                }.sorted { $0.hostDisplayName.localizedCaseInsensitiveCompare($1.hostDisplayName) == .orderedAscending }

                self.onServersChanged(mapped)
            }

            newBrowser.stateUpdateHandler = { [weak self] state in
                if case .failed = state {
                    self?.stopInternal()
                }
            }

            newBrowser.start(queue: self.queue)
            self.browser = newBrowser
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        browser?.cancel()
        browser = nil
    }
}
