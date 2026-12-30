import Combine
import Foundation
import Network
import os

/// Discovers Android phones that are open on the same Wi-Fi network by
/// browsing the `_mirroring-phone._tcp` Bonjour service they advertise.
/// Matches the `device_id` TXT record against paired devices.
final class PhonePresenceDiscovery: ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "PhonePresence")

    static let serviceType = "_mirroring-phone._tcp"

    @Published private(set) var presentDeviceIds: Set<String> = []
    @Published private(set) var isBrowsing = false

    private let queue = DispatchQueue(label: "com.mirroring.macos.phone-presence")
    private var browser: NWBrowser?

    init(enabled: Bool = true) {
        if enabled {
            start()
        }
    }

    deinit {
        browser?.cancel()
    }

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters.tcp
        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: Self.serviceType, domain: nil)
        let browser = NWBrowser(for: descriptor, using: parameters)
        browser.stateUpdateHandler = { state in
            switch state {
            case .ready:
                os_log("PhonePresence: browser ready type=%{public}@",
                       log: Self.log, type: .info, Self.serviceType)
            case .failed(let error):
                os_log("PhonePresence: browser failed: %{public}@",
                       log: Self.log, type: .error, String(describing: error))
            case .waiting(let error):
                os_log("PhonePresence: browser waiting: %{public}@",
                       log: Self.log, type: .info, String(describing: error))
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let records: [[String: String]] = results.compactMap { result in
                if case .bonjour(let txt) = result.metadata {
                    return txt.dictionary
                }
                return nil
            }
            let ids = Self.deviceIds(fromTXTRecords: records)
            DispatchQueue.main.async {
                self.isBrowsing = true
                if self.presentDeviceIds != ids {
                    os_log("PhonePresence: present devices=%{public}d",
                           log: Self.log, type: .info, ids.count)
                    self.presentDeviceIds = ids
                }
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        DispatchQueue.main.async { [weak self] in
            self?.isBrowsing = false
            self?.presentDeviceIds = []
        }
    }

    static func deviceIds(fromTXTRecords records: [[String: String]]) -> Set<String> {
        var ids = Set<String>()
        for record in records {
            guard let raw = record["device_id"]?.trimmingCharacters(in: .whitespacesAndNewlines) else {
                continue
            }
            let id = raw.lowercased()
            guard id.count == 32, id.allSatisfy({ $0.isHexDigit }) else { continue }
            ids.insert(id)
        }
        return ids
    }
}
