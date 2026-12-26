import Darwin
import Foundation
import os
import Security

/// macOS UDP media listener for Wi-Fi media transport.
///
/// Opens a UDP datagram socket, advertises its port in session_answer,
/// and accepts encrypted media datagrams only from the first address
/// that sends a valid authenticated packet.
///
/// Control (NACKs, receiver reports, quality commands) and session setup
/// remain on the existing mutual-TLS TCP signaling connection.
final class UdpMediaTransport {
    private static let log = OSLog(subsystem: "com.mirroring.macos", category: "UdpMedia")

    private let crypto: UdpMediaCrypto
    private let socketFd: Int32
    private let port: UInt16
    private let receiveQueue = DispatchQueue(label: "com.mirroring.macos.udpmedia.receive")

    /// First address that sent a valid authenticated packet; nil until then.
    private(set) var authorizedAddress: String? = nil
    private var authorized = false

    /// Replay window: 128 packets.
    private let replayWindow = ReplayWindow(windowSize: 128)

    /// Callback when a valid video datagram is decrypted.
    /// Returns (headerBytes, payload).
    var onDatagram: (([UInt8], [UInt8]) -> Void)?

    /// Create and bind a UDP listener on an ephemeral port.
    init(crypto: UdpMediaCrypto) throws {
        self.crypto = crypto
        var sock: Int32 = -1
        sock = socket(AF_INET, SOCK_DGRAM, 0)
        guard sock >= 0 else {
            throw UdpMediaTransportError.socketCreationFailed(errno)
        }
        self.socketFd = sock

        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)

        var bindResult: Int32 = -1
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bindResult = bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            throw UdpMediaTransportError.bindFailed(errno)
        }

        // Query assigned port
        var queried = addr
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        var getResult: Int32 = -1
        withUnsafeMutablePointer(to: &queried) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getResult = getsockname(sock, $0, &len)
            }
        }
        guard getResult == 0 else {
            throw UdpMediaTransportError.getsocknameFailed(errno)
        }
        self.port = UInt16(queried.sin_port).bigEndian

        // Set non-blocking
        var flags = fcntl(socketFd, F_GETFL, 0)
        flags |= O_NONBLOCK
        _ = fcntl(socketFd, F_SETFL, flags)

        os_log("UdpMediaTransport: listening on UDP port %{public}d", log: Self.log, type: .info, self.port)
    }

    /// The assigned UDP port, for inclusion in session_answer.
    var udpPort: UInt16 { port }

    /// Start receiving datagrams on the receive queue.
    func startReceiving() {
        receiveQueue.async { [weak self] in
            self?.receiveLoop()
        }
    }

    /// Stop receiving and close the socket.
    func stop() {
        receiveQueue.async { [weak self] in
            self?._stop()
        }
    }

    private func _stop() {
        if socketFd >= 0 {
            close(socketFd)
        }
    }

    private func receiveLoop() {
        var buffer = [UInt8](repeating: 0, count: 65536)
        var fromAddr = sockaddr_storage()
        var fromLen = socklen_t(MemoryLayout<sockaddr_storage>.size)

        while socketFd >= 0 {
            var n: Int32 = -1
            withUnsafeMutablePointer(to: &fromAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    n = Int32(recvfrom(socketFd, &buffer, buffer.count, 0, $0, &fromLen))
                }
            }
            if n > 0 {
                let datagram = Array(buffer[0..<Int(n)])
                handleDatagram(datagram, from: fromAddr, len: fromLen)
            }
            // Brief sleep to avoid busy-waiting on non-blocking socket
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    private func handleDatagram(_ datagram: [UInt8], from fromAddr: sockaddr_storage, len: socklen_t) {
        // Extract sender IP address
        var senderIp: String = ""
        withUnsafePointer(to: fromAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                var addrBuffer = [Int8](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo($0, len, &addrBuffer, socklen_t(addrBuffer.count), nil, 0, NI_NUMERICHOST)
                senderIp = String(cString: addrBuffer)
            }
        }

        // If we already have an authorized address, reject datagrams from others
        if authorized, let authAddr = authorizedAddress, authAddr != senderIp {
            os_log("UdpMediaTransport: datagram from unauthorized address %{public}@", log: Self.log, type: .error, senderIp)
            return
        }

        // The header is the first 26 bytes; the rest is ciphertext + tag
        guard datagram.count >= UdpMediaHeader.headerSize + 16 else {
            os_log("UdpMediaTransport: datagram too short (%{public}d bytes)", log: Self.log, type: .error, datagram.count)
            return
        }

        let headerBytes = Array(datagram[0..<UdpMediaHeader.headerSize])

        do {
            let payload = try crypto.open(datagram: datagram)
            // Replay window check on the counter
            let header = try UdpMediaHeader.decode(headerBytes)
            guard replayWindow.accept(header.counter) else {
                os_log("UdpMediaTransport: replayed packet counter=%{public}llu", log: Self.log, type: .error, header.counter)
                return
            }

            // First valid packet authorizes this address
            if !authorized {
                authorized = true
                authorizedAddress = senderIp
                os_log("UdpMediaTransport: authorized address %{public}@", log: Self.log, type: .info, senderIp)
            }

            onDatagram?(headerBytes, payload)
        } catch {
            os_log("UdpMediaTransport: datagram authentication failed: %{public}@", log: Self.log, type: .error, String(describing: error))
        }
    }

    deinit {
        stop()
    }
}

enum UdpMediaTransportError: Error {
    case socketCreationFailed(Int32)
    case bindFailed(Int32)
    case getsocknameFailed(Int32)
}
