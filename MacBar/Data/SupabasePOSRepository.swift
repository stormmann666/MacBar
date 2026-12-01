import Foundation
import Supabase

struct SupabaseConfiguration: Sendable {
    let url: URL
    let key: String

    static var current: SupabaseConfiguration? {
        let environment = ProcessInfo.processInfo.environment
        let rawURL = environment["SUPABASE_URL"] ?? Bundle.main.object(forInfoDictionaryKey: "SUPABASE_URL") as? String
        let rawKey = environment["SUPABASE_ANON_KEY"] ?? Bundle.main.object(forInfoDictionaryKey: "SUPABASE_ANON_KEY") as? String
        guard let rawURL, !rawURL.isEmpty else {
            DebugLog.message("Configuration", "Falta SUPABASE_URL")
            return nil
        }
        guard let url = URL(string: rawURL), url.scheme == "https", url.host != nil else {
            DebugLog.message("Configuration", "SUPABASE_URL no es una URL HTTPS válida")
            return nil
        }
        guard let rawKey, !rawKey.isEmpty else {
            DebugLog.message("Configuration", "Falta SUPABASE_ANON_KEY")
            return nil
        }
        guard !rawURL.contains("YOUR_PROJECT"), !rawKey.contains("YOUR_") else {
            DebugLog.message("Configuration", "La configuración de Supabase todavía contiene marcadores de ejemplo")
            return nil
        }
        DebugLog.message("Configuration", "Configuración válida (host=\(url.host ?? "desconocido"), keyLength=\(rawKey.count))")
        return SupabaseConfiguration(url: url, key: rawKey)
    }
}

final class SupabasePOSRepository: POSRepository, @unchecked Sendable {
    let authenticationRequired = true
    private let client: SupabaseClient
    private let decoder = DatabaseDate.decoder
    private let encoder = DatabaseDate.encoder
    private let lock = NSLock()
    private var channel: RealtimeChannelV2?

    init(configuration: SupabaseConfiguration) {
        client = SupabaseClient(supabaseURL: configuration.url, supabaseKey: configuration.key)
        DebugLog.message("Supabase", "Cliente inicializado para \(configuration.url.host ?? "host desconocido")")
    }

    func restoredStaff() async -> StaffMember? {
        do {
            let session = try await client.auth.session
            DebugLog.message("Auth", "Sesión restaurada (user=\(DebugLog.shortID(session.user.id)))")
            return try await profile(for: session.user.id)
        } catch {
            DebugLog.message("Auth", "No hay una sesión restaurable")
            return nil
        }
    }

    func signIn(email: String, password: String) async throws -> StaffMember {
        DebugLog.message("Auth", "Iniciando sesión con email y contraseña")
        do {
            let session = try await client.auth.signIn(email: email, password: password)
            DebugLog.message("Auth", "Autenticación correcta (user=\(DebugLog.shortID(session.user.id)))")
            return try await profile(for: session.user.id)
        } catch {
            DebugLog.error("Auth", error, context: "Falló el inicio de sesión o la carga del perfil")
            throw error
        }
    }

    func signOut() async throws {
        DebugLog.message("Auth", "Cerrando sesión")
        try await client.auth.signOut()
        DebugLog.message("Auth", "Sesión cerrada")
    }

    private func profile(for id: UUID) async throws -> StaffMember {
        DebugLog.message("Auth", "Cargando profiles para user=\(DebugLog.shortID(id))")
        do {
            let row: ProfileRow = try await client.from("profiles").select().eq("id", value: id).single().execute().value
            DebugLog.message("Auth", "Perfil cargado (rol=\(row.role.rawValue))")
            return row.model
        } catch {
            DebugLog.error("Auth", error, context: "No se pudo cargar public.profiles")
            throw error
        }
    }

    func load() async throws -> POSSnapshot {
        DebugLog.message("Supabase", "Cargando snapshot inicial")
        async let familyRows: [FamilyRow] = client.from("families").select().order("sort_order").execute().value
        async let productRows: [ProductRow] = client.from("products").select().eq("is_active", value: true).execute().value
        // Se cargan también los puestos desactivados para poder nombrarlos en ventas históricas.
        async let positionRows: [PositionRow] = client.from("service_positions").select().order("sort_order").execute().value
        async let orderRows = loadAllOrders()
        async let dayRows = loadAllBusinessDays()
        async let auditRows: [AuditRow] = client.from("audit_events").select().order("created_at", ascending: false).limit(200).execute().value

        do {
            let (families, products, positions, orders, days, audits) = try await (familyRows, productRows, positionRows, orderRows, dayRows, auditRows)
            let snapshot = POSSnapshot(
                families: families.map(\.model), products: products.map(\.model), positions: positions.map(\.model),
                orders: try orders.map { try $0.model(using: decoder) },
                businessDays: try days.map { try $0.model(using: decoder) },
                audits: try audits.map { try $0.model(using: decoder) }
            )
            DebugLog.message("Supabase", "Snapshot cargado: familias=\(snapshot.families.count), productos=\(snapshot.products.count), mesas/puestos=\(snapshot.positions.count), comandas=\(snapshot.orders.count), jornadas=\(snapshot.businessDays.count)")
            return snapshot
        } catch {
            DebugLog.error("Supabase", error, context: "Falló la carga del snapshot")
            throw error
        }
    }

    /// PostgREST limita por defecto el número de filas de una respuesta. El histórico
    /// se pagina expresamente para no dejar fuera jornadas antiguas al crecer el negocio.
    private func loadAllOrders() async throws -> [OrderRow] {
        var result: [OrderRow] = []
        let pageSize = 500
        while true {
            let page: [OrderRow] = try await client.from("orders")
                .select("*, order_lines(*)")
                .order("updated_at", ascending: false)
                .range(from: result.count, to: result.count + pageSize - 1)
                .execute()
                .value
            result.append(contentsOf: page)
            if page.count < pageSize { return result }
        }
    }

    private func loadAllBusinessDays() async throws -> [BusinessDayRow] {
        var result: [BusinessDayRow] = []
        let pageSize = 500
        while true {
            let page: [BusinessDayRow] = try await client.from("business_days")
                .select()
                .order("opened_at", ascending: false)
                .range(from: result.count, to: result.count + pageSize - 1)
                .execute()
                .value
            result.append(contentsOf: page)
            if page.count < pageSize { return result }
        }
    }

    func save(order: Order) async throws {
        DebugLog.message("Supabase", "RPC save_order inicio (order=\(DebugLog.shortID(order.id)), position=\(DebugLog.shortID(order.positionID)), líneas=\(order.lines.count), versión=\(order.version))")
        do {
            let payload = try encoder.encode(order)
            let json = try JSONSerialization.jsonObject(with: payload)
            let encodable = try AnyJSON(json)
            try await client.rpc("save_order", params: ["payload": encodable]).execute()
            DebugLog.message("Supabase", "RPC save_order correcta (order=\(DebugLog.shortID(order.id)))")
        } catch {
            DebugLog.error("Supabase", error, context: "RPC save_order falló para order=\(DebugLog.shortID(order.id))")
            throw error
        }
    }

    func openDay(for businessDate: Date, preferredID: UUID) async throws -> BusinessDay {
        let candidate = BusinessDay(id: preferredID, businessDate: businessDate, openedAt: .now, closedAt: nil, operationCount: 0)
        let row = BusinessDayRow(candidate, encoder: encoder)
        DebugLog.message("Supabase", "Abriendo jornada para business_date=\(row.businessDate)")

        do {
            if let existing = try await businessDay(on: row.businessDate) {
                let day = try existing.model(using: decoder)
                guard day.isOpen else { throw POSFailure.businessDayAlreadyExists }
                return day
            }
            let created: BusinessDayRow = try await client.from("business_days")
                .insert(row)
                .select()
                .single()
                .execute()
                .value
            DebugLog.message("Supabase", "Jornada creada (day=\(DebugLog.shortID(created.id)))")
            return try created.model(using: decoder)
        } catch let error as PostgrestError where error.code == "23505" {
            // Otra sesión puede haber insertado la misma fecha entre la consulta y el insert.
            if let existing = try await businessDay(on: row.businessDate) {
                let day = try existing.model(using: decoder)
                guard day.isOpen else { throw POSFailure.businessDayAlreadyExists }
                return day
            }
            DebugLog.error("Supabase", error, context: "Otra jornada abierta impide crear la fecha \(row.businessDate)")
            throw POSFailure.businessDayAlreadyExists
        }
    }

    private func businessDay(on date: String) async throws -> BusinessDayRow? {
        let rows: [BusinessDayRow] = try await client.from("business_days")
            .select()
            .eq("business_date", value: date)
            .limit(1)
            .execute()
            .value
        return rows.first
    }

    func close(day: BusinessDay) async throws -> BusinessDay {
        DebugLog.message("Supabase", "RPC close_business_day inicio (day=\(DebugLog.shortID(day.id)))")
        try await client.rpc("close_business_day", params: ["day_id": day.id]).execute()
        let row: BusinessDayRow = try await client.from("business_days")
            .select()
            .eq("id", value: day.id)
            .single()
            .execute()
            .value
        let closed = try row.model(using: decoder)
        guard !closed.isOpen else {
            throw POSFailure.sync("La jornada no se ha podido cerrar.")
        }
        return closed
    }

    func save(day: BusinessDay) async throws {
        DebugLog.message("Supabase", "Guardando jornada (day=\(DebugLog.shortID(day.id)), abierta=\(day.isOpen))")
        do {
            try await client.from("business_days")
                .update(BusinessDayUpdate(day, encoder: encoder))
                .eq("id", value: day.id)
                .execute()
            DebugLog.message("Supabase", "Jornada guardada (day=\(DebugLog.shortID(day.id)))")
        } catch {
            DebugLog.error("Supabase", error, context: "No se pudo guardar la jornada")
            if let error = error as? PostgrestError {
                DebugLog.message("Supabase", "Detalle PostgREST: code=\(error.code ?? "-") message=\(error.message) details=\(error.details ?? "-")")
            }
            throw error
        }
    }

    func save(audit: AuditEvent) async throws {
        do {
            try await client.from("audit_events").insert(AuditRow(audit, encoder: encoder)).execute()
        } catch let error as PostgrestError {
            // Una operación de la cola puede llegar a confirmarse justo antes de que la app
            // se cierre. Repetir el mismo UUID de auditoría se considera éxito.
            if error.code == "23505" { return }
            // Las instalaciones anteriores no conocen todavía las nuevas acciones del enum.
            // Conservamos la auditoría con una acción compatible hasta que se aplique la migración.
            guard error.message.localizedCaseInsensitiveContains("audit_action"),
                  let legacyAction = audit.action.legacyFallback else {
                throw error
            }
            let compatibleAudit = AuditEvent(
                id: audit.id,
                orderID: audit.orderID,
                action: legacyAction,
                actorID: audit.actorID,
                actorName: audit.actorName,
                reason: audit.reason,
                createdAt: audit.createdAt,
                details: "[\(audit.action.rawValue)] \(audit.details)"
            )
            do {
                try await client.from("audit_events")
                    .insert(AuditRow(compatibleAudit, encoder: encoder))
                    .execute()
            } catch let fallbackError as PostgrestError where fallbackError.code == "23505" {
                return
            }
        }
    }

    func events() async -> AsyncStream<RepositoryEvent> {
        AsyncStream { continuation in
            Task { [weak self] in await self?.subscribe(continuation) }
        }
    }

    private func subscribe(_ continuation: AsyncStream<RepositoryEvent>.Continuation) async {
        DebugLog.message("Realtime", "Creando suscripción a cambios")
        let channel = client.channel("macbar-live")
        lock.withLock { self.channel = channel }
        let tables = ["orders", "order_lines", "business_days", "families", "products", "service_positions", "audit_events"]
        let streams = tables.map { channel.postgresChange(AnyAction.self, schema: "public", table: $0) }
        let changeTasks = streams.map { stream in
            Task {
                for await _ in stream { continuation.yield(.changed) }
            }
        }
        let statusTask = Task {
            for await status in channel.statusChange {
                switch status {
                case .subscribed:
                    DebugLog.message("Realtime", "Canal conectado o reconectado")
                    continuation.yield(.connection(true))
                    continuation.yield(.changed)
                case .unsubscribed:
                    DebugLog.message("Realtime", "Canal desconectado")
                    continuation.yield(.connection(false))
                case .subscribing, .unsubscribing:
                    break
                }
            }
        }
        continuation.onTermination = { _ in
            changeTasks.forEach { $0.cancel() }
            statusTask.cancel()
            Task { await channel.unsubscribe() }
        }
        do {
            try await channel.subscribeWithError()
            DebugLog.message("Realtime", "Suscripción conectada")
        } catch {
            DebugLog.error("Realtime", error, context: "Falló la suscripción")
            continuation.yield(.connection(false))
        }
    }
}

private enum DatabaseDate {
    private static func formatter() -> ISO8601DateFormatter {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return value
    }
    static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            if let date = formatter().date(from: value) ?? ISO8601DateFormatter().date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Fecha ISO-8601 inválida")
        }
        return decoder
    }
    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatter().string(from: date))
        }
        return encoder
    }
}

private struct FamilyRow: Codable {
    let id: UUID, name: String, colorHex: String
    let sortOrder: Int
    enum CodingKeys: String, CodingKey { case id, name; case colorHex = "color_hex"; case sortOrder = "sort_order" }
    var model: ProductFamily { ProductFamily(id: id, name: name, sortOrder: sortOrder, colorHex: colorHex) }
}

private struct ProfileRow: Codable {
    let id: UUID
    let displayName: String
    let role: StaffRole
    enum CodingKeys: String, CodingKey { case id, role; case displayName = "display_name" }
    var model: StaffMember { StaffMember(id: id, name: displayName, role: role) }
}

private struct ProductRow: Codable {
    let id: UUID, code: String, name: String, familyId: UUID
    let barPrice: Decimal, tablePrice: Decimal
    let preparationGroups: [String]
    let isActive: Bool
    enum CodingKeys: String, CodingKey {
        case id, code, name; case familyId = "family_id"; case barPrice = "bar_price"; case tablePrice = "table_price"
        case preparationGroups = "preparation_groups"; case isActive = "is_active"
    }
    var model: Product { Product(id: id, code: code, name: name, familyID: familyId, barPrice: barPrice, tablePrice: tablePrice, preparationGroups: preparationGroups, isActive: isActive) }
}

private struct PositionRow: Codable {
    let id: UUID, name: String, area: ServiceArea, priceTier: PriceTier
    let sortOrder: Int, isActive: Bool
    enum CodingKeys: String, CodingKey { case id, name, area; case priceTier = "price_tier"; case sortOrder = "sort_order"; case isActive = "is_active" }
    var model: ServicePosition { ServicePosition(id: id, name: name, area: area, priceTier: priceTier, sortOrder: sortOrder, isActive: isActive) }
}

private struct OrderRow: Codable {
    let id: UUID, positionId: UUID, businessDayId: UUID
    let openedAt: String, updatedAt: String
    let priceTier: PriceTier, status: OrderStatus
    let paymentMethod: PaymentMethod?, paidAt: String?
    let version: Int
    let orderLines: [OrderLineRow]
    enum CodingKeys: String, CodingKey {
        case id, status, version; case positionId = "position_id"; case businessDayId = "business_day_id"
        case openedAt = "opened_at"; case updatedAt = "updated_at"; case priceTier = "price_tier"
        case paymentMethod = "payment_method"; case paidAt = "paid_at"; case orderLines = "order_lines"
    }
    func model(using decoder: JSONDecoder) throws -> Order {
        Order(id: id, positionID: positionId, openedAt: try decoder.date(openedAt), updatedAt: try decoder.date(updatedAt),
              priceTier: priceTier, status: status, lines: try orderLines.map { try $0.model(using: decoder) },
              paymentMethod: paymentMethod, paidAt: try paidAt.map(decoder.date), businessDayID: businessDayId, version: version)
    }
}

private struct OrderLineRow: Codable {
    let id: UUID, productId: UUID?
    let productCode: String, name: String, quantity: Int, unitPrice: Decimal
    let preparationGroups: [String], addedAt: String
    enum CodingKeys: String, CodingKey {
        case id, name, quantity; case productId = "product_id"; case productCode = "product_code"; case unitPrice = "unit_price"
        case preparationGroups = "preparation_groups"; case addedAt = "added_at"
    }
    func model(using decoder: JSONDecoder) throws -> OrderLine {
        OrderLine(id: id, productID: productId, productCode: productCode, name: name, quantity: quantity,
                  unitPrice: unitPrice, preparationGroups: preparationGroups, addedAt: try decoder.date(addedAt))
    }
}

private struct BusinessDayRow: Codable {
    let id: UUID, businessDate: String, openedAt: String, closedAt: String?
    let operationCount: Int
    enum CodingKeys: String, CodingKey { case id; case businessDate = "business_date"; case openedAt = "opened_at"; case closedAt = "closed_at"; case operationCount = "operation_count" }
    init(_ value: BusinessDay, encoder: JSONEncoder) {
        id = value.id
        businessDate = Self.dateString(value.businessDate)
        openedAt = encoder.string(value.openedAt)
        closedAt = value.closedAt.map(encoder.string)
        operationCount = value.operationCount
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(businessDate, forKey: .businessDate)
        try container.encode(openedAt, forKey: .openedAt)
        if let closedAt {
            try container.encode(closedAt, forKey: .closedAt)
        } else {
            try container.encodeNil(forKey: .closedAt)
        }
        try container.encode(operationCount, forKey: .operationCount)
    }
    func model(using decoder: JSONDecoder) throws -> BusinessDay {
        let pieces = businessDate.split(separator: "-").compactMap { Int($0) }
        let date: Date
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        if pieces.count == 3,
           let parsed = calendar.date(from: DateComponents(year: pieces[0], month: pieces[1], day: pieces[2])) {
            date = parsed
        } else {
            date = try decoder.date(openedAt)
        }
        return BusinessDay(id: id, businessDate: date, openedAt: try decoder.date(openedAt), closedAt: try closedAt.map(decoder.date), operationCount: operationCount)
    }

    private static func dateString(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}

private struct BusinessDayUpdate: Encodable {
    let closedAt: String?
    let operationCount: Int

    enum CodingKeys: String, CodingKey {
        case closedAt = "closed_at"
        case operationCount = "operation_count"
    }

    init(_ value: BusinessDay, encoder: JSONEncoder) {
        closedAt = value.closedAt.map(encoder.string)
        operationCount = value.operationCount
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let closedAt {
            try container.encode(closedAt, forKey: .closedAt)
        } else {
            try container.encodeNil(forKey: .closedAt)
        }
        try container.encode(operationCount, forKey: .operationCount)
    }
}

private struct AuditRow: Codable {
    let id: UUID, orderId: UUID, action: AuditAction, actorId: UUID, actorName: String, reason: String, createdAt: String, details: String
    enum CodingKeys: String, CodingKey { case id, action, reason, details; case orderId = "order_id"; case actorId = "actor_id"; case actorName = "actor_name"; case createdAt = "created_at" }
    init(_ value: AuditEvent, encoder: JSONEncoder) {
        id = value.id; orderId = value.orderID; action = value.action; actorId = value.actorID; actorName = value.actorName
        reason = value.reason; createdAt = encoder.string(value.createdAt); details = value.details
    }
    func model(using decoder: JSONDecoder) throws -> AuditEvent {
        AuditEvent(id: id, orderID: orderId, action: action, actorID: actorId, actorName: actorName, reason: reason, createdAt: try decoder.date(createdAt), details: details)
    }
}

private extension AuditAction {
    var legacyFallback: AuditAction? {
        switch self {
        case .itemAdded, .paymentMethodChanged:
            .saleRestored
        case .salePositionChanged:
            .orderMoved
        default:
            nil
        }
    }
}

private extension JSONDecoder {
    func date(_ string: String) throws -> Date { try decode(Date.self, from: JSONEncoder().encode(string)) }
}

private extension JSONEncoder {
    func string(_ date: Date) -> String {
        let data = try! encode(date)
        return try! JSONDecoder().decode(String.self, from: data)
    }
}

private extension AnyJSON {
    init(_ value: Any) throws {
        switch value {
        case let value as String: self = .string(value)
        case let value as NSNumber:
            if CFGetTypeID(value) == CFBooleanGetTypeID() {
                self = .bool(value.boolValue)
            } else if value.doubleValue.rounded(.towardZero) == value.doubleValue {
                self = .integer(value.intValue)
            } else {
                self = .double(value.doubleValue)
            }
        case let value as Bool: self = .bool(value)
        case is NSNull: self = .null
        case let value as [Any]: self = .array(try value.map(AnyJSON.init))
        case let value as [String: Any]: self = .object(try value.mapValues(AnyJSON.init))
        default: throw POSFailure.sync("No se pudo codificar la comanda para Supabase.")
        }
    }
}
