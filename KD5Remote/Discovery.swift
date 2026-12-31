import Foundation
import Combine

struct DiscoveredDevice: Identifiable, Hashable {
    var id: String { host }
    var name: String
    var host: String
}

/// Bonjour/mDNS discovery of `_androidtvremote2._tcp`, resolving each service
/// to an IPv4 address. Manual IP entry remains available as a fallback.
final class Discovery: NSObject, ObservableObject {
    @Published private(set) var devices: [DiscoveredDevice] = []
    @Published private(set) var isSearching = false

    private var browser: NetServiceBrowser?
    private var services: [NetService] = []

    func start() {
        stop()
        devices = []
        isSearching = true
        let browser = NetServiceBrowser()
        browser.delegate = self
        self.browser = browser
        browser.searchForServices(ofType: "_androidtvremote2._tcp.", inDomain: "local.")
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
            self?.isSearching = false
        }
    }

    func stop() {
        browser?.stop()
        browser = nil
        services.forEach { $0.stop() }
        services = []
        isSearching = false
    }
}

extension Discovery: NetServiceBrowserDelegate {
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        services.append(service)
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeAll { $0 == service }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        DispatchQueue.main.async { self.isSearching = false }
    }
}

extension Discovery: NetServiceDelegate {
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let addresses = sender.addresses else { return }
        for address in addresses {
            if let ip = Self.ipv4String(from: address) {
                let device = DiscoveredDevice(name: sender.name, host: ip)
                DispatchQueue.main.async {
                    if !self.devices.contains(device) {
                        self.devices.append(device)
                        self.devices.sort { $0.name < $1.name }
                    }
                }
                return
            }
        }
        if let hostName = sender.hostName {
            let device = DiscoveredDevice(name: sender.name, host: hostName)
            DispatchQueue.main.async {
                if !self.devices.contains(device) { self.devices.append(device) }
            }
        }
    }

    private static func ipv4String(from data: Data) -> String? {
        guard data.count >= MemoryLayout<sockaddr_in>.size else { return nil }
        var addr = sockaddr_in()
        _ = withUnsafeMutableBytes(of: &addr) { data.copyBytes(to: $0) }
        guard addr.sin_family == sa_family_t(AF_INET) else { return nil }
        let ip = UInt32(bigEndian: addr.sin_addr.s_addr)
        return "\((ip >> 24) & 0xFF).\((ip >> 16) & 0xFF).\((ip >> 8) & 0xFF).\(ip & 0xFF)"
    }
}
