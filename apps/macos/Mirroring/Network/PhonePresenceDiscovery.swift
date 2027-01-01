import Combine
import Foundation
import Network
import os

/// Discovers Android phones that are open on the same Wi-Fi network by
/// browsing the `_mirroring-phone._tcp` Bonjour service they advertise.
/// Matches the `device_id` TXT record against paired devices.
///
/// mDNS entries can outlive an abrupt Wi-Fi disconnect, so each discovered
/// phone is also verified with a TCP probe to its advertised port. Two failed
/// probes remove the device even if Bonjour still lists it.
final class PhonePresenceDiscovery: ObservableObject {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "PhonePresence")

    static let serviceType = AppVariant.phonePresenceServiceType
    private static let probeInterval: TimeInterval = 2.0
    private static let probeTimeout: TimeInterval = 1.5
    private static let maxMissedProbes = 2

    @Published private(set) var presentDeviceIds: Set<String> = []
    @Published private(set) var isBrowsing = false

    private let queue = DispatchQueue(label: "com.mirroring.macos.phone-presence")
    private var browser: NWBrowser?
    private var probeTimer: DispatchSourceTimer?
    private var discoveredEndpoints: [String: NWEndpoint] = [:]
    private var probeConnections: [String: NWConnection] = [:]
    private var missedProbes: [String: Int] = [:]
    private var presentOnQueue: Set<String> = []

    init(enabled: Bool = true) {
        if enabled {
            start()
        }
    }

    deinit {
        browser?.cancel()
        probeTimer?.cancel()
        probeConnections.values.forEach { $0.cancel() }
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
            var endpoints: [String: NWEndpoint] = [:]
            for result in results {
                guard case .bonjour(let txt) = result.metadata,
                      let id = Self.deviceId(fromTXTRecord: txt.dictionary) else { continue }
                endpoints[id] = result.endpoint
            }
            DispatchQueue.main.async {
                self?.isBrowsing = true
            }
            self?.queue.async { [weak self] in
                self?.applyDiscoveredEndpoints(endpoints)
            }
        }
        browser.start(queue: queue)
        self.browser = browser
        startProbeTimer()
    }

    func stop() {
        queue.sync {
            browser?.cancel()
            browser = nil
            probeTimer?.cancel()
            probeTimer = nil
            probeConnections.values.forEach { $0.cancel() }
            probeConnections.removeAll()
            discoveredEndpoints.removeAll()
            missedProbes.removeAll()
            presentOnQueue.removeAll()
        }
        DispatchQueue.main.async { [weak self] in
            self?.isBrowsing = false
            self?.presentDeviceIds = []
        }
    }

    // MARK: - Probe loop

    private func startProbeTimer() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.probeInterval, repeating: Self.probeInterval)
        timer.setEventHandler { [weak self] in
            self?.probeAll()
        }
        timer.resume()
        probeTimer = timer
    }

    private func applyDiscoveredEndpoints(_ endpoints: [String: NWEndpoint]) {
        let removed = discoveredEndpoints.keys.filter { endpoints[$0] == nil }
        for id in removed {
            discoveredEndpoints.removeValue(forKey: id)
            missedProbes.removeValue(forKey: id)
            cancelProbe(for: id)
            publishPresent(id, present: false)
        }
        for (id, endpoint) in endpoints {
            if discoveredEndpoints[id] == nil {
                discoveredEndpoints[id] = endpoint
                missedProbes[id] = 0
                publishPresent(id, present: true)
                probe(id)
            } else {
                discoveredEndpoints[id] = endpoint
            }
        }
    }

    private func probeAll() {
        for id in discoveredEndpoints.keys {
            probe(id)
        }
    }

    private func probe(_ id: String) {
        guard probeConnections[id] == nil, let endpoint = discoveredEndpoints[id] else { return }
        let connection = NWConnection(to: endpoint, using: .tcp)
        probeConnections[id] = connection
        var finished = false

        let finish: (Bool) -> Void = { [weak self] alive in
            guard let self else { return }
            self.queue.async {
                guard !finished else { return }
                finished = true
                guard self.probeConnections[id] === connection else { return }
                self.probeConnections.removeValue(forKey: id)
                connection.cancel()
                self.handleProbeResult(id: id, alive: alive)
            }
        }

        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                finish(true)
            case .failed, .waiting, .cancelled:
                finish(false)
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.probeTimeout) { finish(false) }
    }

    private func cancelProbe(for id: String) {
        if let connection = probeConnections.removeValue(forKey: id) {
            connection.cancel()
        }
    }

    private func handleProbeResult(id: String, alive: Bool) {
        if alive {
            missedProbes[id] = 0
            publishPresent(id, present: true)
            return
        }
        let misses = (missedProbes[id] ?? 0) + 1
        missedProbes[id] = misses
        if misses >= Self.maxMissedProbes {
            publishPresent(id, present: false)
        }
    }

    private func publishPresent(_ id: String, present: Bool) {
        let changed: Bool
        if present {
            changed = presentOnQueue.insert(id).inserted
        } else {
            changed = presentOnQueue.remove(id) != nil
        }
        guard changed else { return }
        let ids = presentOnQueue
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.presentDeviceIds != ids {
                os_log("PhonePresence: present devices=%{public}d",
                       log: Self.log, type: .info, ids.count)
                self.presentDeviceIds = ids
            }
        }
    }

    // MARK: - Parsing

    static func deviceId(fromTXTRecord record: [String: String]) -> String? {
        guard let raw = record["device_id"]?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return nil
        }
        let id = raw.lowercased()
        guard id.count == 32, id.allSatisfy({ $0.isHexDigit }) else { return nil }
        return id
    }

    static func deviceIds(fromTXTRecords records: [[String: String]]) -> Set<String> {
        Set(records.compactMap { deviceId(fromTXTRecord: $0) })
    }
}
