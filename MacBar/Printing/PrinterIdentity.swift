import Darwin
import Foundation

enum PrinterMAC {
    static func normalize(_ value: String) -> String? {
        let compact = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
        guard compact.utf8.count == 12, compact.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        let bytes = Array(compact.uppercased())
        let normalized = stride(from: 0, to: 12, by: 2).map { String(bytes[$0...($0 + 1)]) }.joined(separator: ":")
        // Ignore unresolved, broadcast, multicast and privacy-redacted addresses.
        guard let first = UInt8(String(bytes[0...1]), radix: 16), first & 1 == 0,
              normalized != "00:00:00:00:00:00", normalized != "02:00:00:00:00:00" else { return nil }
        return normalized
    }
}

enum PrinterIdentity {
    static func match(_ saved: ESCPosPrinter, candidates: [ESCPosPrinter]) throws -> ESCPosPrinter {
        let matches = candidates.filter { candidate in
            if let mac = saved.macAddress { return candidate.macAddress == mac }
            if let service = saved.bonjourService { return candidate.bonjourService == service }
            return false
        }
        guard matches.count == 1, let match = matches.first else {
            throw saved.macAddress == nil ? ESCPosPrinterError.needsSelection : ESCPosPrinterError.identityNotFound
        }
        return saved.located(at: match)
    }
}

enum PrinterNeighbors {
    /// No shell commands, root access or router credentials. macOS may redact this table.
    static func snapshot() -> [String: String] {
        #if os(macOS)
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_INET, NET_RT_FLAGS, RTF_LLINFO]
        for _ in 0..<2 {
            var size = 0
            guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0,
                  size > 0, size <= 4_194_304 else { return [:] }
            var bytes = [UInt8](repeating: 0, count: size)
            let result = bytes.withUnsafeMutableBytes {
                sysctl(&mib, u_int(mib.count), $0.baseAddress, &size, nil, 0)
            }
            if result == 0 { return parse(Array(bytes.prefix(size))) }
            if errno != ENOMEM { return [:] } // Table may grow between the two calls.
        }
        #endif
        return [:]
    }

    #if os(macOS)
    static func parse(_ bytes: [UInt8]) -> [String: String] {
        var result: [String: String] = [:]
        var ambiguous: Set<String> = []
        var cursor = 0
        let headerSize = MemoryLayout<rt_msghdr>.size
        while cursor + headerSize <= bytes.count {
            let header = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: rt_msghdr.self) }
            let end = cursor + Int(header.rtm_msglen)
            guard end > cursor, end <= bytes.count, Int(header.rtm_msglen) >= headerSize else { break }
            defer { cursor = end }
            guard header.rtm_version == RTM_VERSION else { continue }
            var offset = cursor + headerSize
            var ip: String?
            var mac: String?
            for index in 0..<Int(RTAX_MAX) where header.rtm_addrs & (1 << index) != 0 {
                guard offset + 2 <= end else { break }
                let length = Int(bytes[offset])
                let family = Int32(bytes[offset + 1])
                guard offset + length <= end else { break }
                if index == Int(RTAX_DST), family == AF_INET, length >= 8 {
                    ip = bytes[(offset + 4)..<(offset + 8)].map(String.init).joined(separator: ".")
                }
                if index == Int(RTAX_GATEWAY), family == AF_LINK, length >= 8 {
                    let nameLength = Int(bytes[offset + 5])
                    let addressLength = Int(bytes[offset + 6])
                    let start = offset + 8 + nameLength
                    if addressLength == 6, start + 6 <= offset + length {
                        mac = PrinterMAC.normalize(bytes[start..<(start + 6)].map { String(format: "%02X", $0) }.joined())
                    }
                }
                // Darwin's routing socket ABI aligns sockaddr entries to UInt32 boundaries.
                offset += length == 0 ? 4 : (length + 3) & ~3
            }
            if let ip, let mac {
                if let previous = result[ip], previous != mac { ambiguous.insert(ip) }
                result[ip] = mac
            }
        }
        for ip in ambiguous { result.removeValue(forKey: ip) }
        return result
    }
    #endif
}

enum PrinterSubnet {
    struct Interface: Sendable {
        let name: String
        let address: UInt32
        let mask: UInt32
    }

    static func interfaces() -> [Interface] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [] }
        defer { freeifaddrs(pointer) }
        return sequence(first: first, next: { $0.pointee.ifa_next }).compactMap { node in
            let interface = node.pointee
            guard let address = interface.ifa_addr, let mask = interface.ifa_netmask,
                  address.pointee.sa_family == UInt8(AF_INET) else { return nil }
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0,
                  flags & IFF_LOOPBACK == 0, flags & IFF_POINTOPOINT == 0,
                  flags & IFF_BROADCAST != 0 else { return nil }
            let name = String(cString: interface.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { return nil }
            let ip = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            let netmask = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            return Interface(name: name, address: ip, mask: netmask)
        }.sorted { $0.name < $1.name }
    }

    static func hosts(address: UInt32, mask: UInt32) -> [UInt32] {
        let inverse = ~mask
        // Validate contiguous masks; /31 and /32 have no broadcast LAN to scan.
        guard mask != 0, inverse >= 3, (UInt64(inverse) & (UInt64(inverse) + 1)) == 0 else { return [] }
        let effectiveMask: UInt32 = inverse > 1023 ? 0xFFFF_FF00 : mask
        let network = address & effectiveMask
        let broadcast = network | ~effectiveMask
        return Array((network + 1)..<broadcast).filter { $0 != address }
    }

    static func candidates() -> [String] {
        let local = interfaces()
        let ownAddresses = Set(local.map(\.address))
        var seen: Set<UInt32> = []
        return local.flatMap { hosts(address: $0.address, mask: $0.mask) }
            .filter { !ownAddresses.contains($0) && seen.insert($0).inserted }
            .prefix(4096).map(ipString)
    }

    static func ipString(_ value: UInt32) -> String {
        "\((value >> 24) & 255).\((value >> 16) & 255).\((value >> 8) & 255).\(value & 255)"
    }
}
