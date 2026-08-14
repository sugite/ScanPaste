import Darwin
import Foundation
import SystemConfiguration

enum LocalAddresses {
    struct Entry: Hashable {
        let interface: String
        let address: String
        let isPrimary: Bool
        let isLinkLocal: Bool

        var displayName: String {
            var annotations: [String] = []
            if isPrimary { annotations.append(L10n.string("network.primary_interface")) }
            if isLinkLocal { annotations.append(L10n.string("network.link_local")) }
            let suffix = annotations.isEmpty ? "" : " · \(annotations.joined(separator: " · "))"
            return "\(address) · \(interface)\(suffix)"
        }
    }

    private struct Candidate {
        let entry: Entry
        let supportsBroadcast: Bool
        let isPointToPoint: Bool
    }

    static var entries: [Entry] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }

        let primaryInterface = primaryIPv4Interface
        var candidates: [Candidate] = []
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = item.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0,
                  flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0 else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let queryResult = getnameinfo(
                address,
                socklen_t(address.pointee.sa_len),
                &host,
                socklen_t(host.count),
                nil,
                0,
                NI_NUMERICHOST
            )
            guard queryResult == 0 else { continue }

            let value = String(cString: host)
            let name = String(cString: interface.ifa_name)
            let entry = Entry(
                interface: name,
                address: value,
                isPrimary: name == primaryInterface,
                isLinkLocal: isIPv4LinkLocal(address)
            )
            let candidate = Candidate(
                entry: entry,
                supportsBroadcast: flags & IFF_BROADCAST != 0,
                isPointToPoint: flags & IFF_POINTOPOINT != 0
            )
            if !candidates.contains(where: { $0.entry == entry }) {
                candidates.append(candidate)
            }
        }

        return candidates.sorted(by: isPreferred).map(\.entry)
    }

    static var ipv4: [String] {
        entries.map(\.address)
    }

    static var preferredIPv4: String? {
        entries.first?.address
    }

    private static var primaryIPv4Interface: String? {
        let key = SCDynamicStoreKeyCreateNetworkGlobalEntity(
            nil,
            kSCDynamicStoreDomainState,
            kSCEntNetIPv4
        )
        guard let store = SCDynamicStoreCreate(nil, "ScanPaste" as CFString, nil, nil),
              let state = SCDynamicStoreCopyValue(
                store,
                key
              ) as? [String: Any] else {
            return nil
        }

        return state[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }

    private static func isPreferred(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        let left = score(lhs)
        let right = score(rhs)
        if left != right { return left < right }
        if lhs.entry.interface != rhs.entry.interface {
            return lhs.entry.interface < rhs.entry.interface
        }
        return lhs.entry.address.localizedStandardCompare(rhs.entry.address) == .orderedAscending
    }

    private static func score(_ candidate: Candidate) -> Int {
        var result = candidate.entry.isPrimary ? 0 : 100
        if !candidate.supportsBroadcast { result += 20 }
        if candidate.isPointToPoint { result += 80 }
        if candidate.entry.isLinkLocal { result += 1_000 }
        return result
    }

    private static func isIPv4LinkLocal(_ address: UnsafePointer<sockaddr>) -> Bool {
        let socketAddress = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            $0.pointee
        }
        let value = UInt32(bigEndian: socketAddress.sin_addr.s_addr)
        return value & UInt32(IN_CLASSB_NET) == UInt32(IN_LINKLOCALNETNUM)
    }
}
