import Foundation

enum DebugLog {
    static func message(_ category: String, _ message: @autoclosure () -> String) {
        #if DEBUG
        print("[MacBar][\(category)] \(message())")
        #endif
    }

    static func error(_ category: String, _ error: Error, context: String) {
        #if DEBUG
        print("[MacBar][\(category)][ERROR] \(context) | \(type(of: error)): \(error.localizedDescription) | details=\(String(reflecting: error))")
        #endif
    }

    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }
}
