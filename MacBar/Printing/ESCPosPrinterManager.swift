import Combine
import Darwin
import Foundation
import Network

struct ESCPosPrinter: Codable, Hashable, Identifiable, Sendable {
    struct BonjourService: Codable, Hashable, Sendable {
        let name: String
        let type: String
        let domain: String

        var endpoint: NWEndpoint { .service(name: name, type: type, domain: domain, interface: nil) }
    }
    enum DiscoveryMethod: String, Codable, Sendable {
        case bonjour
        case networkScan
        case manual
        case usb

        var title: String {
            switch self {
            case .bonjour: "Bonjour"
            case .networkScan: "Red local"
            case .manual: "Manual"
            case .usb: "USB"
            }
        }
    }

    let name: String
    let host: String
    let port: UInt16
    let discoveryMethod: DiscoveryMethod
    var macAddress: String? = nil
    var bonjourService: BonjourService? = nil
    var usbIdentity: USBPrinterIdentity? = nil

    var id: String { usbIdentity?.id ?? "\(host):\(port)" }
    var address: String {
        if let usbIdentity {
            return usbIdentity.serialNumber.map { "USB · Serie \($0)" }
                ?? "USB · Puerto \(String(usbIdentity.locationID, radix: 16))"
        }
        return host.isEmpty ? "Pendiente de localizar" : "\(host):\(port)"
    }

    func located(at candidate: ESCPosPrinter) -> ESCPosPrinter {
        ESCPosPrinter(name: name, host: candidate.host, port: candidate.port,
                      discoveryMethod: candidate.discoveryMethod,
                      macAddress: macAddress ?? candidate.macAddress,
                      bonjourService: bonjourService ?? candidate.bonjourService,
                      usbIdentity: candidate.usbIdentity ?? usbIdentity)
    }
}

enum ESCPosPrinterError: LocalizedError, Sendable {
    case noPrinterSelected
    case printerBusy
    case connectionFailed(String)
    case timedOut
    case invalidAddress
    case invalidMAC
    case noReachablePrinters(UInt16)
    case identityNotFound
    case needsSelection

    var errorDescription: String? {
        switch self {
        case .noPrinterSelected:
            "Selecciona una impresora en Ajustes."
        case .printerBusy:
            "Ya hay una impresión en curso."
        case .connectionFailed(let reason):
            "No se pudo conectar con la impresora. \(reason)"
        case .timedOut:
            "La impresora no respondió a tiempo. Si ya recibió datos, puede haber impreso parte del ticket; compruébalo antes de repetir."
        case .invalidAddress:
            "Introduce una dirección válida o una MAC, y un puerto entre 1 y 65535."
        case .invalidMAC:
            "La MAC debe tener seis pares hexadecimales, por ejemplo 00:61:9F:96:B4:27."
        case .noReachablePrinters(let port):
            "Ningún equipo respondió al puerto TCP \(port) en el escaneo local. Comprueba la IP actual en el ticket de red de la impresora e introdúcela en Configurar manualmente. Estar en el mismo Wi-Fi no garantiza que los dispositivos puedan comunicarse."
        case .identityNotFound:
            "Hay equipos accesibles, pero no se ha podido identificar uno de forma única con la MAC o el nombre guardado. Revisa los resultados en Buscar en la red local y la MAC del ticket de red."
        case .needsSelection:
            "La dirección guardada ya no responde y no hay una identidad que permita reconocer la impresora. Selecciónala de nuevo en Ajustes → Buscar en la red local."
        }
    }
}

@MainActor
final class ESCPosPrinterManager: ObservableObject {
    @Published private(set) var selectedPrinter: ESCPosPrinter?
    @Published private(set) var discoveredPrinters: [ESCPosPrinter] = []
    @Published private(set) var isDiscovering = false
    @Published private(set) var isPrinting = false
    @Published private(set) var isLocating = false
    @Published var statusMessage: String?

    private let defaults: UserDefaults
    private let storageKey = "macbar.escpos.selected-printer"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey) {
            selectedPrinter = try? JSONDecoder().decode(ESCPosPrinter.self, from: data)
        }
    }

    func discover() async {
        guard !isDiscovering, !isLocating, !isPrinting else { return }
        isDiscovering = true
        statusMessage = nil
        defer { isDiscovering = false }

        let port = selectedPrinter.flatMap { $0.usbIdentity == nil ? $0.port : nil } ?? 9100
        discoveredPrinters = await ESCPosDiscovery.discover(port: port)
        if discoveredPrinters.isEmpty {
            statusMessage = ESCPosPrinterError.noReachablePrinters(port).localizedDescription
        }
    }

    #if os(macOS)
    func discoverUSB() async {
        guard !isDiscovering, !isLocating, !isPrinting else { return }
        isDiscovering = true
        statusMessage = nil
        defer { isDiscovering = false }
        discoveredPrinters = await USBPrinterConnection.discover()
        if discoveredPrinters.isEmpty {
            statusMessage = "No se detectan impresoras USB. Comprueba el cable y enciende la impresora."
        }
    }
    #endif

    func select(_ printer: ESCPosPrinter) {
        selectedPrinter = printer
        persistSelection()
        statusMessage = "Impresora guardada: \(printer.name)."
    }

    func selectManual(name: String, host: String, port: UInt16, macAddress: String = "") throws {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanMAC = macAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let mac = PrinterMAC.normalize(cleanMAC)
        guard cleanMAC.isEmpty || mac != nil else { throw ESCPosPrinterError.invalidMAC }
        guard port > 0, (!cleanHost.isEmpty || mac != nil),
              !cleanHost.contains(where: { $0.isWhitespace }), !cleanHost.contains("/") else {
            throw ESCPosPrinterError.invalidAddress
        }
        select(ESCPosPrinter(
            name: cleanName.isEmpty ? "Impresora ESC/POS" : cleanName,
            host: cleanHost,
            port: port,
            discoveryMethod: .manual,
            macAddress: mac
        ))
    }

    func removeSelection() {
        selectedPrinter = nil
        defaults.removeObject(forKey: storageKey)
        statusMessage = "Se ha eliminado la impresora configurada."
    }

    func printTest() async throws {
        guard let selectedPrinter else { throw ESCPosPrinterError.noPrinterSelected }
        try await performPrint(ESCPosTicket.test(), on: selectedPrinter)
        statusMessage = "Ticket enviado a \(self.selectedPrinter?.address ?? selectedPrinter.address). Comprueba la salida de papel."
    }

    func printOrder(_ order: Order, positionName: String) async throws {
        guard let selectedPrinter else { throw ESCPosPrinterError.noPrinterSelected }
        try await performPrint(ESCPosTicket.order(order, positionName: positionName), on: selectedPrinter)
    }

    private func performPrint(_ data: Data, on printer: ESCPosPrinter) async throws {
        guard !isPrinting, !isLocating, !isDiscovering else { throw ESCPosPrinterError.printerBusy }
        isPrinting = true
        defer { isPrinting = false }
        let current = try await locate(printer)
        try Task.checkCancellation()
        // Recovery happens before sending bytes. Never retry a partially sent job automatically.
        if let usb = current.usbIdentity {
            #if os(macOS)
            try await USBPrinterConnection.send(data, to: usb)
            #else
            throw USBPrinterError.unavailable
            #endif
        } else {
            try await ESCPosConnection.send(data, to: current)
        }
    }

    func reconnect() async {
        guard let selectedPrinter, !isPrinting, !isLocating, !isDiscovering else { return }
        isLocating = true
        defer { isLocating = false }
        do {
            let current = try await locate(selectedPrinter)
            statusMessage = "Impresora localizada en \(current.address)."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func locate(_ printer: ESCPosPrinter) async throws -> ESCPosPrinter {
        statusMessage = "Localizando \(printer.name)…"
        if let usb = printer.usbIdentity {
            #if os(macOS)
            let matches = await USBPrinterConnection.discover().filter { candidate in
                candidate.usbIdentity.map { usb.matches($0) } ?? false
            }
            guard !matches.isEmpty else { throw USBPrinterError.unavailable }
            guard matches.count == 1 else { throw USBPrinterError.ambiguous }
            let current = printer.located(at: matches[0])
            try Task.checkCancellation()
            selectedPrinter = current
            persistSelection()
            return current
            #else
            throw USBPrinterError.unavailable
            #endif
        }
        let current: ESCPosPrinter
        if let service = printer.bonjourService,
           let resolved = await ESCPosDiscovery.resolveBonjour(service.endpoint),
           printer.macAddress == nil || resolved.macAddress == nil || printer.macAddress == resolved.macAddress {
            current = printer.located(at: resolved)
        } else if !printer.host.isEmpty,
                  await ESCPosConnection.isOpen(host: printer.host, port: printer.port),
                  printer.macAddress == nil || PrinterNeighbors.snapshot()[printer.host] == printer.macAddress {
            var candidate = printer
            candidate.macAddress = candidate.macAddress ?? PrinterNeighbors.snapshot()[printer.host]
            current = candidate
        } else {
            let candidates = await ESCPosDiscovery.discover(port: printer.port)
            discoveredPrinters = candidates
            guard !candidates.isEmpty else { throw ESCPosPrinterError.noReachablePrinters(printer.port) }
            current = try PrinterIdentity.match(printer, candidates: candidates)
        }
        try Task.checkCancellation()
        selectedPrinter = current
        persistSelection()
        return current
    }

    private func persistSelection() {
        guard let selectedPrinter,
              let data = try? JSONEncoder().encode(selectedPrinter) else { return }
        defaults.set(data, forKey: storageKey)
    }
}

private enum ESCPosTicket {
    static func test() -> Data {
        var ticket = Data()
        ticket.escpos([0x1B, 0x40])
        ticket.escpos([0x1B, 0x61, 0x01])
        ticket.escpos([0x1B, 0x45, 0x01])
        ticket.escposText("MACBAR\n")
        ticket.escpos([0x1B, 0x45, 0x00])
        ticket.escposText("Impresora configurada\n")
        ticket.escposText(Date.now.formatted(date: .numeric, time: .shortened))
        ticket.escposText("\n\n")
        ticket.escpos([0x1B, 0x61, 0x00])
        ticket.escposText("--------------------------------\n")
        ticket.escposText("Prueba ESC/POS correcta\n")
        finish(&ticket)
        return ticket
    }

    static func order(_ order: Order, positionName: String) -> Data {
        var ticket = Data()
        ticket.escpos([0x1B, 0x40])
        ticket.escpos([0x1B, 0x61, 0x01])
        ticket.escpos([0x1B, 0x45, 0x01])
        ticket.escposText("COMANDA\n")
        ticket.escpos([0x1B, 0x45, 0x00])
        ticket.escposText("\(positionName)\n")
        ticket.escposText(order.openedAt.formatted(date: .numeric, time: .shortened))
        ticket.escposText("\n")
        ticket.escpos([0x1B, 0x61, 0x00])
        ticket.escposText("--------------------------------\n")
        for line in order.lines {
            ticket.escposText("\(line.quantity) x \(line.name)\n")
        }
        ticket.escposText("--------------------------------\n")
        ticket.escpos([0x1B, 0x45, 0x01])
        ticket.escposText("TOTAL  \(order.total.currencyText)\n")
        ticket.escpos([0x1B, 0x45, 0x00])
        finish(&ticket)
        return ticket
    }

    private static func finish(_ ticket: inout Data) {
        // Sequence documented by MUNBYN for the ITPP047: feed 5 lines + partial cut.
        ticket.escpos([0x1B, 0x64, 0x05, 0x1D, 0x56, 0x01])
    }
}

private extension Data {
    mutating func escpos(_ bytes: [UInt8]) {
        append(contentsOf: bytes)
    }

    mutating func escposText(_ text: String) {
        append(text.data(using: .windowsCP1252) ?? Data(text.utf8))
    }
}

private enum ESCPosConnection {
    private static let queue = DispatchQueue(label: "com.macbar.escpos.network", attributes: .concurrent)

    static func send(_ data: Data, to printer: ESCPosPrinter) async throws {
        let result: Result<Void, ESCPosPrinterError> = await withCheckedContinuation { continuation in
            let completion = OneShot(continuation)
            let connection = NWConnection(
                host: NWEndpoint.Host(printer.host),
                port: NWEndpoint.Port(rawValue: printer.port)!,
                using: .tcp
            )

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(
                        content: data,
                        contentContext: .finalMessage,
                        isComplete: true,
                        completion: .contentProcessed { error in
                        if let error {
                            completion.resume(.failure(.connectionFailed(error.localizedDescription)))
                        } else {
                            completion.resume(.success(()))
                        }
                        connection.cancel()
                    })
                case .failed(let error):
                    completion.resume(.failure(.connectionFailed(error.localizedDescription)))
                    connection.cancel()
                case .waiting:
                    break
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 5) {
                completion.resume(.failure(.timedOut))
                connection.cancel()
            }
        }
        try result.get()
    }

    static func isOpen(host: String, port: UInt16 = 9100, timeout: TimeInterval = 1.5) async -> Bool {
        await withCheckedContinuation { continuation in
            let completion = OneShot(continuation)
            let connection = NWConnection(
                host: NWEndpoint.Host(host),
                port: NWEndpoint.Port(rawValue: port)!,
                using: .tcp
            )
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    completion.resume(true)
                    connection.cancel()
                case .failed:
                    completion.resume(false)
                    connection.cancel()
                case .waiting:
                    break
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) {
                completion.resume(false)
                connection.cancel()
            }
        }
    }
}

private final class OneShot<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    func resume(_ value: Value) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}

private enum ESCPosDiscovery {
    static func discover(port: UInt16 = 9100) async -> [ESCPosPrinter] {
        let bonjour = await discoverBonjour()
        let scanned = await scanLocalNetwork(port: port)
        let neighbors = PrinterNeighbors.snapshot()

        var printersByAddress: [String: ESCPosPrinter] = [:]
        for var printer in scanned {
            printer.macAddress = neighbors[printer.host]
            printersByAddress[printer.id] = printer
        }
        // Prefer the advertised name when Bonjour and the port scan find the same device.
        for var printer in bonjour {
            printer.macAddress = neighbors[printer.host] ?? printer.macAddress
            printersByAddress[printer.id] = printer
        }
        return printersByAddress.values.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    private static func discoverBonjour() async -> [ESCPosPrinter] {
        let collector = BonjourCollector()
        let browser = NWBrowser(
            for: .bonjour(type: "_pdl-datastream._tcp", domain: "local."),
            using: .tcp
        )
        browser.browseResultsChangedHandler = { results, _ in
            collector.replace(with: results.map(\.endpoint))
        }
        browser.start(queue: DispatchQueue(label: "com.macbar.escpos.bonjour"))
        try? await Task.sleep(for: .seconds(3))
        browser.cancel()

        return await withTaskGroup(of: ESCPosPrinter?.self) { group in
            for endpoint in collector.endpoints {
                group.addTask { await resolveBonjour(endpoint) }
            }
            var printers: [ESCPosPrinter] = []
            for await printer in group {
                if let printer { printers.append(printer) }
            }
            return printers
        }
    }

    static func resolveBonjour(_ endpoint: NWEndpoint) async -> ESCPosPrinter? {
        await withCheckedContinuation { continuation in
            let completion = OneShot(continuation)
            let connection = NWConnection(to: endpoint, using: .tcp)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard case let .hostPort(host, port)? = connection.currentPath?.remoteEndpoint else {
                        completion.resume(nil)
                        connection.cancel()
                        return
                    }
                    guard case let .service(name, type, domain, _) = endpoint else {
                        completion.resume(nil)
                        connection.cancel()
                        return
                    }
                    let address = String(describing: host)
                    completion.resume(ESCPosPrinter(
                        name: name,
                        host: address,
                        port: port.rawValue,
                        discoveryMethod: .bonjour,
                        macAddress: PrinterNeighbors.snapshot()[address],
                        bonjourService: .init(name: name, type: type, domain: domain)
                    ))
                    connection.cancel()
                case .failed:
                    completion.resume(nil)
                    connection.cancel()
                case .waiting:
                    break
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "com.macbar.escpos.resolve"))
            DispatchQueue.global().asyncAfter(deadline: .now() + 2.5) {
                completion.resume(nil)
                connection.cancel()
            }
        }
    }

    private static func scanLocalNetwork(port: UInt16) async -> [ESCPosPrinter] {
        let candidates = PrinterSubnet.candidates()
        return await withTaskGroup(of: (String, Bool).self) { group in
            var iterator = candidates.makeIterator()
            let concurrency = min(32, candidates.count)
            for _ in 0..<concurrency {
                guard let host = iterator.next() else { break }
                group.addTask {
                    return (host, await ESCPosConnection.isOpen(host: host, port: port, timeout: 2))
                }
            }

            var printers: [ESCPosPrinter] = []
            while let (host, isOpen) = await group.next() {
                if Task.isCancelled { group.cancelAll(); break }
                if isOpen {
                    printers.append(ESCPosPrinter(
                        name: "Posible impresora \(host)",
                        host: host,
                        port: port,
                        discoveryMethod: .networkScan
                    ))
                }
                if let next = iterator.next() {
                    group.addTask {
                        return (next, await ESCPosConnection.isOpen(host: next, port: port, timeout: 2))
                    }
                }
            }
            return printers
        }
    }

}

private final class BonjourCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var storedEndpoints: [NWEndpoint] = []

    var endpoints: [NWEndpoint] {
        lock.lock()
        defer { lock.unlock() }
        return storedEndpoints
    }

    func replace(with endpoints: [NWEndpoint]) {
        lock.lock()
        storedEndpoints = endpoints
        lock.unlock()
    }
}
