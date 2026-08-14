import Darwin
import Foundation

enum LocalAddresses {
    struct Entry: Hashable {
        let interface: String
        let address: String
    }

    static var entries: [Entry] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }

        var result: [Entry] = []
        for item in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = item.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else {
                continue
            }

            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }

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
            guard !value.hasPrefix("169.254.") else { continue }
            let name = String(cString: interface.ifa_name)
            let entry = Entry(interface: name, address: value)
            if !result.contains(entry) { result.append(entry) }
        }

        return result.sorted {
            let left = priority(for: $0.interface)
            let right = priority(for: $1.interface)
            return left == right ? $0.address < $1.address : left < right
        }
    }

    static var ipv4: [String] {
        entries.map(\.address)
    }

    static var preferredIPv4: String? {
        entries.first?.address
    }

    private static func priority(for interface: String) -> Int {
        if interface == "en0" { return 0 }
        if interface == "en1" { return 1 }
        if interface.hasPrefix("en") { return 2 }
        if interface.hasPrefix("bridge") { return 10 }
        if interface.hasPrefix("utun") { return 20 }
        return 5
    }
}
