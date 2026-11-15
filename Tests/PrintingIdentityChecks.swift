import Darwin
import Foundation

// Standalone checks: see the command in README.md. No physical ticket is sent.
@main
struct PrintingIdentityChecks {
    @MainActor
    static func main() async throws {
        let mac = "00:61:9F:96:B4:27"
        precondition(PrinterMAC.normalize(" 00-61-9f-96-b4-27 ") == mac)
        precondition(PrinterMAC.normalize("00619f96b427") == mac)
        for invalid in ["", "bad", "00:61:GG:96:B4:27", "02:00:00:00:00:00", "FF:FF:FF:FF:FF:FF", "00:00:00:00:00:00"] {
            precondition(PrinterMAC.normalize(invalid) == nil)
        }

        let saved = ESCPosPrinter(name: "Cocina", host: "192.168.1.53", port: 9100,
                                  discoveryMethod: .manual, macAddress: mac)
        let moved = ESCPosPrinter(name: "Posible impresora", host: "192.168.1.77", port: 9100,
                                  discoveryMethod: .networkScan, macAddress: mac)
        let reusedIP = ESCPosPrinter(name: "Otra impresora", host: saved.host, port: 9100,
                                     discoveryMethod: .networkScan, macAddress: "00:11:22:33:44:55")
        let match = try PrinterIdentity.match(saved, candidates: [reusedIP, moved])
        precondition(match.host == moved.host && match.name == "Cocina" && match.macAddress == mac)
        expectFailure { _ = try PrinterIdentity.match(saved, candidates: [reusedIP]) }
        expectFailure { _ = try PrinterIdentity.match(saved, candidates: [moved, moved]) }
        let unknown = ESCPosPrinter(name: "Legacy", host: saved.host, port: 9100, discoveryMethod: .manual)
        expectFailure { _ = try PrinterIdentity.match(unknown, candidates: [moved]) }
        var serviceSaved = unknown
        serviceSaved.bonjourService = .init(name: "Kitchen", type: "_pdl-datastream._tcp", domain: "local.")
        var serviceMoved = moved
        serviceMoved.bonjourService = serviceSaved.bonjourService
        let serviceMatch = try PrinterIdentity.match(serviceSaved, candidates: [serviceMoved])
        precondition(serviceMatch.host == moved.host)

        let legacy = Data(#"{"name":"Old","host":"192.168.1.53","port":9100,"discoveryMethod":"manual"}"#.utf8)
        let decoded = try JSONDecoder().decode(ESCPosPrinter.self, from: legacy)
        precondition(decoded.macAddress == nil && decoded.bonjourService == nil && decoded.usbIdentity == nil)

        let usb = USBPrinterIdentity(vendorID: 8137, productID: 8214, serialNumber: "9553036D3730",
                                     locationID: 1, interfaceNumber: 0)
        let reconnected = USBPrinterIdentity(vendorID: 8137, productID: 8214, serialNumber: "9553036D3730",
                                             locationID: 2, interfaceNumber: 0)
        let otherUSB = USBPrinterIdentity(vendorID: 8137, productID: 8214, serialNumber: "ANOTHER",
                                         locationID: 1, interfaceNumber: 0)
        precondition(usb.matches(reconnected) && !usb.matches(otherUSB))
        let noSerial = USBPrinterIdentity(vendorID: 8137, productID: 8214, serialNumber: nil,
                                         locationID: 1, interfaceNumber: 0)
        let otherPort = USBPrinterIdentity(vendorID: 8137, productID: 8214, serialNumber: nil,
                                          locationID: 2, interfaceNumber: 0)
        precondition(!noSerial.matches(otherPort) && !noSerial.matches(usb))
        let usbPrinter = ESCPosPrinter(name: "USB", host: "", port: 0, discoveryMethod: .usb, usbIdentity: usb)
        precondition(usbPrinter.id != unknown.id && usbPrinter.address.contains("9553036D3730"))

        let suite = "MacBar.PrintingChecks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = ESCPosPrinterManager(defaults: defaults)
        try manager.selectManual(name: "MUNBYN", host: "", port: 9100, macAddress: mac)
        let restored = ESCPosPrinterManager(defaults: defaults)
        precondition(restored.selectedPrinter?.macAddress == mac && restored.selectedPrinter?.host == "")
        expectFailure { try manager.selectManual(name: "X", host: "", port: 0, macAddress: mac) }
        expectFailure { try manager.selectManual(name: "X", host: "", port: 9100) }
        manager.removeSelection()
        precondition(ESCPosPrinterManager(defaults: defaults).selectedPrinter == nil)
        manager.select(usbPrinter)
        precondition(ESCPosPrinterManager(defaults: defaults).selectedPrinter == usbPrinter)
        try manager.selectManual(name: "Wi-Fi", host: "192.168.1.77", port: 9100)
        precondition(manager.selectedPrinter?.usbIdentity == nil && manager.selectedPrinter?.port == 9100)

        let hosts = PrinterSubnet.hosts(address: 0xC0A80135, mask: 0xFFFFFF00)
        precondition(hosts.count == 253 && hosts.first == 0xC0A80101 && hosts.last == 0xC0A801FE)
        precondition(!hosts.contains(0xC0A80135))
        let wide = PrinterSubnet.hosts(address: 0x0A000535, mask: 0xFFFF0000)
        precondition(wide.first == 0x0A000501 && wide.last == 0x0A0005FE)
        for mask: UInt32 in [0xFFFFFFFF, 0xFFFFFFFE, 0, 0xFF00FF00] {
            precondition(PrinterSubnet.hosts(address: 0xC0A80135, mask: mask).isEmpty)
        }

        #if os(macOS)
        if CommandLine.arguments.contains("--usb-list") {
            await manager.discoverUSB()
            for printer in manager.discoveredPrinters { print("USB: \(printer.name) · \(printer.address)") }
            print("USB candidates: \(manager.discoveredPrinters.count)")
        }
        let frame = route(ip: [192, 168, 1, 77], mac: [0, 0x61, 0x9F, 0x96, 0xB4, 0x27])
        precondition(PrinterNeighbors.parse(frame)["192.168.1.77"] == mac)
        for count in 0..<frame.count { precondition(PrinterNeighbors.parse(Array(frame.prefix(count))).isEmpty) }
        let conflict = route(ip: [192, 168, 1, 77], mac: [0, 0x11, 0x22, 0x33, 0x44, 0x55])
        precondition(PrinterNeighbors.parse(frame + conflict).isEmpty)
        let redacted = route(ip: [192, 168, 1, 77], mac: [2, 0, 0, 0, 0, 0])
        precondition(PrinterNeighbors.parse(redacted).isEmpty)
        if CommandLine.arguments.contains("--neighbors") {
            let neighbors = PrinterNeighbors.snapshot()
            print("Readable neighbor entries: \(neighbors.count)")
            print("Target MAC IP: \(neighbors.first(where: { $0.value == mac })?.key ?? "not present")")
        }
        if CommandLine.arguments.contains("--locate") {
            try manager.selectManual(name: "MUNBYN", host: "", port: 9100, macAddress: mac)
            await manager.reconnect()
            print("Live discovery: \(manager.statusMessage ?? "no result")")
            print("Candidates: \(manager.discoveredPrinters.count)")
        }
        #endif
        print("PASS: IP changes, identity mismatch, ambiguity, Bonjour, persistence, migration, validation, subnet bounds and route parsing.")
    }

    static func expectFailure(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Expected failure") } catch { }
    }

    #if os(macOS)
    static func route(ip: [UInt8], mac: [UInt8]) -> [UInt8] {
        var header = rt_msghdr()
        header.rtm_version = UInt8(RTM_VERSION)
        header.rtm_addrs = RTA_DST | RTA_GATEWAY
        var ipv4 = [UInt8](repeating: 0, count: 16)
        ipv4[0] = 16
        ipv4[1] = UInt8(AF_INET)
        ipv4.replaceSubrange(4..<8, with: ip)
        // sockaddr_dl: 8-byte header + "en0" + MAC + 3 bytes of alignment padding.
        let link: [UInt8] = [17, UInt8(AF_LINK), 1, 0, 6, 3, 6, 0] + Array("en0".utf8) + mac + [0, 0, 0]
        header.rtm_msglen = UInt16(MemoryLayout<rt_msghdr>.size + ipv4.count + link.count)
        return withUnsafeBytes(of: header, Array.init) + ipv4 + link
    }
    #endif
}
