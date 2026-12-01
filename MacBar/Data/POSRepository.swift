import Foundation

struct POSSnapshot: Codable, Sendable {
    var families: [ProductFamily]
    var products: [Product]
    var positions: [ServicePosition]
    var orders: [Order]
    var businessDays: [BusinessDay]
    var audits: [AuditEvent]
}
enum RepositoryEvent: Sendable {
    case changed
    case connection(Bool)
}
protocol POSRepository: Sendable {
    var authenticationRequired: Bool { get }
    func restoredStaff() async -> StaffMember?
    func signIn(email: String, password: String) async throws -> StaffMember
    func signOut() async throws
    func load() async throws -> POSSnapshot
    func openDay(for businessDate: Date, preferredID: UUID) async throws -> BusinessDay
    func close(day: BusinessDay) async throws -> BusinessDay
    func save(order: Order) async throws
    func save(day: BusinessDay) async throws
    func save(audit: AuditEvent) async throws
    func pendingMutationCount() async -> Int
    func events() async -> AsyncStream<RepositoryEvent>
}

extension POSRepository {
    func openDay(for businessDate: Date) async throws -> BusinessDay {
        try await openDay(for: businessDate, preferredID: UUID())
    }

    func pendingMutationCount() async -> Int { 0 }
}
enum RepositoryFactory {
    static func make() -> any POSRepository {
        if let configuration = SupabaseConfiguration.current {
            DebugLog.message("Repository", "Usando Supabase (host=\(configuration.url.host ?? "desconocido"))")
            let remote = SupabasePOSRepository(configuration: configuration)
            return OfflinePOSRepository(remote: remote)
        }
        DebugLog.message("Repository", "Configuración de Supabase ausente o inválida; usando modo demo")
        return DemoPOSRepository()
    }
}
