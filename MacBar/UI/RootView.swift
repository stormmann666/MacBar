import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case service = "Servicio"
    case history = "Histórico"
    case reports = "Informes"
    case settings = "Ajustes"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .service: "rectangle.grid.2x2"
        case .history: "clock.arrow.circlepath"
        case .reports: "chart.bar.xaxis"
        case .settings: "gearshape"
        }
    }
}
struct RootView: View {
    @EnvironmentObject private var store: POSStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var section: AppSection? = .service
    @State private var compactSection: AppSection = .service

    var body: some View {
        Group {
            if store.authenticationRequired && !store.isAuthenticated {
                LoginView()
            } else {
                appContent
            }
        }
        .alert("Aviso", isPresented: Binding(get: { store.lastError != nil }, set: { if !$0 { store.lastError = nil } })) {
            Button("Aceptar") { store.lastError = nil }
        } message: { Text(store.lastError ?? "") }
    }

    private var appContent: some View {
        Group {
            if horizontalSizeClass == .compact {
                compactAppContent
            } else {
                regularAppContent
            }
        }
    }

    private var regularAppContent: some View {
        NavigationSplitView {
            List(AppSection.allCases, selection: $section) { item in
                Label(item.rawValue, systemImage: item.icon).tag(item)
            }
            .navigationTitle("MacBar")
            .safeAreaInset(edge: .bottom) { dayStatus }
        } detail: {
            Group {
                switch section ?? .service {
                case .service: ServiceMapView()
                case .history: HistoryView()
                case .reports: ReportsView()
                case .settings: SettingsView()
                }
            }
        }
    }

    private var compactAppContent: some View {
        TabView(selection: $compactSection) {
            compactTab(.service) { ServiceMapView() }
            compactTab(.history) { HistoryView() }
            compactTab(.reports) { ReportsView() }
            compactTab(.settings) { SettingsView() }
        }
    }

    private func compactTab<Content: View>(_ item: AppSection, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack { content() }
            .tabItem { Label(item.rawValue, systemImage: item.icon) }
            .tag(item)
    }

    private var dayStatus: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(store.openDay == nil ? "Jornada cerrada" : "Jornada abierta", systemImage: store.openDay == nil ? "lock" : "lock.open")
                .font(.caption.bold())
            if let day = store.openDay {
                Text(day.businessDate.formatted(date: .abbreviated, time: .omitted)).font(.caption2).foregroundStyle(.secondary)
            }
            if store.pendingSyncCount > 0 {
                Label(
                    "\(store.pendingSyncCount) \(store.pendingSyncCount == 1 ? "cambio pendiente" : "cambios pendientes")",
                    systemImage: "arrow.triangle.2.circlepath"
                )
                .font(.caption2.bold())
                .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}
private struct LoginView: View {
    @EnvironmentObject private var store: POSStore
    @State private var email = ""
    @State private var password = ""

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: "fork.knife.circle.fill").font(.system(size: 64)).foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("MacBar").font(.largeTitle.bold())
                Text("Acceso del personal").foregroundStyle(.secondary)
            }
            VStack(spacing: 12) {
                TextField("Email", text: $email).textContentType(.username)
                SecureField("Contraseña", text: $password).textContentType(.password)
                Button("Entrar") { Task { await store.signIn(email: email, password: password) } }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(email.isEmpty || password.isEmpty || store.isLoading)
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 360)
            if store.isLoading { ProgressView() }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
