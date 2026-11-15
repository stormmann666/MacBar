import Foundation

struct USBPrinterIdentity: Codable, Hashable, Sendable {
    let vendorID: UInt16
    let productID: UInt16
    let serialNumber: String?
    let locationID: UInt32
    let interfaceNumber: UInt8

    var id: String {
        let device = serialNumber.map { "serial:\($0)" } ?? "location:\(locationID)"
        return "usb:\(vendorID):\(productID):\(device):\(interfaceNumber)"
    }

    func matches(_ other: Self) -> Bool { id == other.id }
}

enum USBPrinterError: LocalizedError {
    case unavailable
    case ambiguous
    case access(String)
    case transfer(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "No se encuentra la impresora USB guardada. Comprueba el cable y que esté encendida. Si no tiene número de serie, conéctala al mismo puerto USB o selecciónala de nuevo."
        case .ambiguous:
            "Hay varias impresoras USB con la misma identidad. Deja conectada solo la que quieres utilizar y vuelve a buscar."
        case .access(let reason):
            "No se pudo abrir la impresora USB. Cierra otras aplicaciones que la estén utilizando. \(reason)"
        case .transfer(let reason):
            "Falló el envío USB. Puede haberse impreso parte del ticket; comprueba el papel antes de repetir. \(reason)"
        }
    }
}

#if os(macOS)
import IOKit
import IOKit.usb

enum USBPrinterConnection {
    private static let queue = DispatchQueue(label: "macbar.printer.usb", qos: .userInitiated)

    static func discover() async -> [ESCPosPrinter] {
        await withCheckedContinuation { continuation in
            queue.async {
                var printers: [ESCPosPrinter] = []
                visitInterfaces { service in
                    guard let identity = identity(of: service) else { return }
                    let name = property(service, "USB Product Name") as? String ?? "Impresora USB"
                    printers.append(ESCPosPrinter(name: name, host: "", port: 0,
                                                  discoveryMethod: .usb, usbIdentity: identity))
                }
                continuation.resume(returning: printers.sorted { $0.name < $1.name })
            }
        }
    }

    static func send(_ data: Data, to identity: USBPrinterIdentity) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try write(data, to: identity)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString,
                                       kCFAllocatorDefault,
                                       IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
    }

    private static func identity(of service: io_service_t) -> USBPrinterIdentity? {
        guard (property(service, "bInterfaceClass") as? NSNumber)?.intValue == 7,
              let vendor = property(service, "idVendor") as? NSNumber,
              let product = property(service, "idProduct") as? NSNumber,
              let location = property(service, "locationID") as? NSNumber,
              let number = property(service, "bInterfaceNumber") as? NSNumber else { return nil }
        let serial = (property(service, "USB Serial Number") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return USBPrinterIdentity(vendorID: vendor.uint16Value, productID: product.uint16Value,
                                  serialNumber: serial?.isEmpty == false ? serial : nil,
                                  locationID: location.uint32Value, interfaceNumber: number.uint8Value)
    }

    private static func visitInterfaces(_ visit: (io_service_t) -> Void) {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostInterface"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            visit(service)
            IOObjectRelease(service)
        }
    }

    private static func write(_ data: Data, to saved: USBPrinterIdentity) throws {
        // Resolve again at send time: registry handles and USB addresses change after reconnecting.
        var matches: [io_service_t] = []
        visitInterfaces { service in
            if let candidate = identity(of: service), saved.matches(candidate) {
                IOObjectRetain(service)
                matches.append(service)
            }
        }
        defer { matches.forEach { IOObjectRelease($0) } }
        guard !matches.isEmpty else { throw USBPrinterError.unavailable }
        guard matches.count == 1 else { throw USBPrinterError.ambiguous }

        // UUIDs from Apple's IOCFPlugIn.h / IOUSBLib.h (these C macros aren't imported by Swift).
        let clientID = CFUUIDCreateFromString(nil, "2D9786C6-9EF3-11D4-AD51-000A27052861" as CFString)
        let pluginID = CFUUIDCreateFromString(nil, "C244E858-109C-11D4-91D4-0050E4C6426F" as CFString)
        let interfaceID = CFUUIDCreateFromString(nil, "8FDB8455-74A6-11D6-97B1-003065D3608E" as CFString)
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        let created = IOCreatePlugInInterfaceForService(matches[0], clientID, pluginID, &plugin, &score)
        guard created == kIOReturnSuccess, let plugin else {
            throw USBPrinterError.access(description(created))
        }
        var raw: UnsafeMutableRawPointer?
        let queried = plugin.pointee!.pointee.QueryInterface(plugin, CFUUIDGetUUIDBytes(interfaceID), &raw)
        IODestroyPlugInInterface(plugin)
        guard queried == 0, let raw else {
            throw USBPrinterError.access("Interfaz USB no disponible (\(queried)).")
        }
        let interface = raw.assumingMemoryBound(to: UnsafeMutablePointer<IOUSBInterfaceInterface190>?.self)
        defer { _ = interface.pointee!.pointee.Release(interface) }
        let opened = interface.pointee!.pointee.USBInterfaceOpen(interface)
        guard opened == kIOReturnSuccess else { throw USBPrinterError.access(description(opened)) }
        defer { _ = interface.pointee!.pointee.USBInterfaceClose(interface) }

        var count: UInt8 = 0
        let endpoints = interface.pointee!.pointee.GetNumEndpoints(interface, &count)
        guard endpoints == kIOReturnSuccess, count > 0 else {
            throw USBPrinterError.access("No hay canales USB disponibles.")
        }
        var output: UInt8?
        for pipe in 1...count {
            var direction: UInt8 = 0, number: UInt8 = 0, type: UInt8 = 0, interval: UInt8 = 0
            var packetSize: UInt16 = 0
            let status = interface.pointee!.pointee.GetPipeProperties(interface, pipe, &direction,
                                                                    &number, &type, &packetSize, &interval)
            if status == kIOReturnSuccess, direction == kUSBOut, type == kUSBBulk {
                output = pipe
                break
            }
        }
        guard let output else { throw USBPrinterError.access("No hay un canal de impresión USB compatible.") }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let size = min(4096, bytes.count - offset)
                let buffer = UnsafeMutableRawPointer(mutating: bytes.baseAddress!.advanced(by: offset))
                let sent = interface.pointee!.pointee.WritePipeTO(interface, output, buffer, UInt32(size), 2000, 5000)
                guard sent == kIOReturnSuccess else { throw USBPrinterError.transfer(description(sent)) }
                offset += size
            }
        }
    }

    private static func description(_ result: IOReturn) -> String {
        "\(String(cString: mach_error_string(result))) (\(String(format: "0x%08X", result)))"
    }
}
#endif
