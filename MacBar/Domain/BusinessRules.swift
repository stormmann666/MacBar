import Foundation

enum BusinessRules {
    static func businessDate(for date: Date, calendar: Calendar = .current) -> Date {
        let hour = calendar.component(.hour, from: date)
        let adjusted = hour < 8 ? calendar.date(byAdding: .day, value: -1, to: date)! : date
        return calendar.startOfDay(for: adjusted)
    }

    static func requiresManager(for order: Order) -> Bool {
        order.status == .billRequested || order.status == .pendingPayment
    }
}
enum POSFailure: LocalizedError {
    case noOpenDay
    case emptyOrder
    case activePayment
    case managerRequired
    case reasonRequired
    case destinationUnavailable
    case openOrdersRemain
    case businessDayAlreadyExists
    case saleNotEditable
    case sync(String)

    var errorDescription: String? {
        switch self {
        case .noOpenDay: "Abre una jornada antes de tomar comandas."
        case .emptyOrder: "La comanda no contiene productos."
        case .activePayment: "Ya hay otro cobro en curso."
        case .managerRequired: "Esta operación requiere permisos de responsable."
        case .reasonRequired: "Indica el motivo de la operación."
        case .destinationUnavailable: "No se ha podido trasladar la comanda."
        case .openOrdersRemain: "No se puede cerrar: quedan comandas abiertas o pendientes."
        case .businessDayAlreadyExists: "Ya existe una jornada para esta fecha comercial. Si ya está cerrada, no puede volver a abrirse."
        case .saleNotEditable: "Solo se pueden corregir ventas cobradas de la jornada abierta."
        case .sync(let message): message
        }
    }
}
