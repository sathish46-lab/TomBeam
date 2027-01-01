import Foundation

enum AppVariant {
#if MIRRORING_DEV
    static let isDev = true
    static let displayName = "Mirroring Dev"
    static let applicationSupportFolder = "Mirroring Dev"
    static let tlsPort = 18090
    static let usbMediaPort = 18091
    static let bonjourServiceType = "_mirroring-dev._tcp"
    static let phonePresenceServiceType = "_mirr-phone-dev._tcp"
    static let updatesEnabled = false
    static let keychainNames = CertificateStore.Names.dev
#else
    static let isDev = false
    static let displayName = "Mirroring"
    static let applicationSupportFolder = "Mirroring"
    static let tlsPort = 18080
    static let usbMediaPort = 18081
    static let bonjourServiceType = "_mirroring._tcp"
    static let phonePresenceServiceType = "_mirroring-phone._tcp"
    static let updatesEnabled = true
    static let keychainNames = CertificateStore.Names.production
#endif
}
