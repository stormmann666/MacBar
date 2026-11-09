import SwiftUI

struct ServiceMapView: View {
    @EnvironmentObject private var store: POSStore
    @State private var area: ServiceArea = .tables
    @State private var editingPosition: ServicePosition?

    private var filtered: [ServicePosition] { store.positions.filter { $0.area == area } }

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.openDay == nil { closedDayBanner }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 16) {
                    ForEach(filtered) { position in
                        PositionCard(position: position, order: store.order(at: position.id))
                            .onTapGesture {
                                DebugLog.message("UI", "Mesa/puesto seleccionado (name=\(position.name), area=\(position.area.rawValue), jornadaAbierta=\(store.openDay != nil))")
                                editingPosition = position
                            }
                    }
                }
                .padding(20)
            }
        }
        .navigationTitle("Servicio")
        .sheet(item: $editingPosition) { position in OrderEditorView(positionID: position.id) }
        .overlay { if store.isLoading { ProgressView().controlSize(.large) } }
    }

    private var closedDayBanner: some View {
        HStack(spacing: 12) {
            Label("La jornada está cerrada. Ábrela para poder añadir productos a las comandas.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Spacer()
            Button("Abrir jornada") {
                DebugLog.message("UI", "Abrir jornada solicitado desde Servicio")
                Task { await store.openNewDay() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isOpeningDay)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.orange.opacity(0.12))
    }

    private var header: some View {
        HStack {
            Picker("Zona", selection: $area) {
                ForEach(ServiceArea.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 480)
            Spacer()
            if let day = store.openDay {
                Text("\(day.operationCount) operaciones").foregroundStyle(.secondary)
            }
            Circle().fill(store.isConnected ? .green : .orange).frame(width: 9, height: 9)
                .help(store.isConnected ? "Supabase conectado" : "Modo local / conectando")
        }
        .padding()
        .background(.bar)
    }
}
private struct PositionCard: View {
    let position: ServicePosition
    let order: Order?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(position.name).font(.headline)
                Spacer()
                Circle().fill(order == nil ? Color.green : statusColor).frame(width: 10, height: 10)
            }
            if let order {
                Text(order.status.title).font(.caption).foregroundStyle(statusColor)
                Spacer()
                HStack {
                    Text("\(order.itemCount) uds.").foregroundStyle(.secondary)
                    Spacer()
                    Text(order.total.currencyText).font(.title3.bold())
                }
            } else {
                Spacer()
                Text("Libre").foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(height: 130)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(order == nil ? Color.secondary.opacity(0.2) : statusColor.opacity(0.45), lineWidth: 2))
        .contentShape(Rectangle())
    }

    private var statusColor: Color {
        switch order?.status {
        case .billRequested: .orange
        case .pendingPayment: .red
        default: .blue
        }
    }
}
