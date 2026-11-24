import SwiftUI

struct OrderEditorView: View {
    @EnvironmentObject private var store: POSStore
    @EnvironmentObject private var printerManager: ESCPosPrinterManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let positionID: UUID
    @State private var selectedFamilyID: UUID?
    @State private var search = ""
    @State private var showPayment = false
    @State private var showTransfer = false
    @State private var showCustom = false
    @State private var customPrice = ""
    @State private var correctionReason = ""
    @State private var printMessage: String?
    @State private var didSelectDefaultFamily = false

    private var position: ServicePosition? { store.positions.first { $0.id == positionID } }
    private var order: Order? { store.order(at: positionID) }
    private var visibleProducts: [Product] {
        store.products.filter { product in
            (selectedFamilyID == nil || product.familyID == selectedFamilyID) &&
            (search.isEmpty || product.name.localizedCaseInsensitiveContains(search) || product.code.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        NavigationStack {
            editorContent
            .navigationTitle(position?.name ?? "Comanda")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Cerrar") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 620)
        #endif
        .sheet(isPresented: $showPayment) { paymentSheet }
        .sheet(isPresented: $showTransfer) { transferSheet }
        .alert("Añadir Varios", isPresented: $showCustom) {
            TextField("Precio", text: $customPrice)
            Button("Cancelar", role: .cancel) {}
            Button("Añadir") {
                guard let position, let price = Decimal(string: customPrice.replacingOccurrences(of: ",", with: ".")) else { return }
                Task { await store.addCustom(price: price, to: position) }
            }
        } message: { Text("Introduce el precio manual del concepto.") }
        .alert("Impresión", isPresented: Binding(
            get: { printMessage != nil },
            set: { if !$0 { printMessage = nil } }
        )) {
            Button("Aceptar") { printMessage = nil }
        } message: {
            Text(printMessage ?? "")
        }
        .onAppear { selectDefaultFamilyIfNeeded() }
        .onChange(of: store.families) { _, _ in selectDefaultFamilyIfNeeded() }
        .onChange(of: store.products) { _, _ in selectDefaultFamilyIfNeeded() }
    }

    @ViewBuilder
    private var editorContent: some View {
        if horizontalSizeClass == .compact {
            TabView {
                catalog
                    .tabItem { Label("Catálogo", systemImage: "square.grid.2x2") }
                ticket
                    .tabItem { Label("Comanda", systemImage: "list.bullet.clipboard") }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) { catalog.frame(minWidth: 440); Divider(); ticket.frame(width: 370) }
                VStack(spacing: 0) { catalog; Divider(); ticket.frame(maxHeight: 340) }
            }
        }
    }

    private var catalog: some View {
        VStack(spacing: 12) {
            if store.openDay == nil {
                HStack(spacing: 10) {
                    Label("Jornada cerrada", systemImage: "lock.fill")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Abrir jornada") {
                        DebugLog.message("UI", "Abrir jornada solicitado desde la comanda")
                        Task { await store.openNewDay() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isOpeningDay)
                }
                .padding(.horizontal)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(store.families) { family in familyButton(family.name, id: family.id) }
                    familyButton("Todo", id: nil)
                }.padding(.horizontal)
            }
            TextField("Buscar producto o código", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(visibleProducts) { product in
                        Button {
                            guard let position else { return }
                            Task { await store.add(product, to: position) }
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(product.name).font(.headline).lineLimit(1)
                                    Text(product.code).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(product.price(for: position?.priceTier ?? .bar).currencyText)
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                    }
                    Button { showCustom = true } label: {
                        HStack {
                            Label("Varios", systemImage: "plus.circle")
                            Spacer()
                            Text("Precio manual").font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                    }.buttonStyle(.bordered)
                }.padding()
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 30)
                    .onEnded(changeFamilyWithSwipe)
            )
        }.padding(.top)
    }

    private func familyButton(_ title: String, id: UUID?) -> some View {
        Button(title) {
            selectedFamilyID = id
            didSelectDefaultFamily = true
        }
            .buttonStyle(.borderedProminent)
            .tint(selectedFamilyID == id ? .accentColor : .secondary.opacity(0.5))
    }

    private func changeFamilyWithSwipe(_ value: DragGesture.Value) {
        let horizontalDistance = value.translation.width
        let verticalDistance = value.translation.height
        guard abs(horizontalDistance) >= 60, abs(horizontalDistance) > abs(verticalDistance) else { return }

        let familyIDs = store.families.map(\.id)
        guard !familyIDs.isEmpty else { return }

        let currentIndex = selectedFamilyID.flatMap { familyIDs.firstIndex(of: $0) }
            ?? (horizontalDistance < 0 ? -1 : familyIDs.count)
        let targetIndex = horizontalDistance < 0 ? currentIndex + 1 : currentIndex - 1
        guard familyIDs.indices.contains(targetIndex) else { return }

        withAnimation(.easeInOut(duration: 0.2)) {
            selectedFamilyID = familyIDs[targetIndex]
            didSelectDefaultFamily = true
        }
    }

    private func selectDefaultFamilyIfNeeded() {
        guard !didSelectDefaultFamily, !store.families.isEmpty, !store.products.isEmpty else { return }
        let beverageFamilyIDs = Set(store.products.filter {
            $0.preparationGroups.contains { $0.localizedCaseInsensitiveCompare("Bebidas") == .orderedSame }
        }.map(\.familyID))

        selectedFamilyID = store.families.first {
            $0.name.localizedCaseInsensitiveCompare("Bebidas") == .orderedSame
        }?.id
            ?? store.families.first {
                $0.name.localizedCaseInsensitiveCompare("Refrescos") == .orderedSame
            }?.id
            ?? store.families.first { beverageFamilyIDs.contains($0.id) }?.id
            ?? store.families.first?.id
        didSelectDefaultFamily = true
    }

    private var ticket: some View {
        VStack(spacing: 0) {
            HStack { Text("Comanda").font(.title2.bold()); Spacer(); Text(order?.status.title ?? "Libre").foregroundStyle(.secondary) }.padding()
            Divider()
            if let order, !order.lines.isEmpty {
                List {
                    ForEach(order.lines) { line in
                        HStack {
                            Text("\(line.quantity)×").font(.headline).frame(width: 36, alignment: .leading)
                            VStack(alignment: .leading) {
                                Text(line.name)
                                Text(line.unitPrice.currencyText).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(line.amount.currencyText).fontWeight(.semibold)
                            Menu {
                                Button("Quitar una") { Task { await store.removeOne(lineID: line.id, from: order.id, reason: correctionReason) } }
                                Button("Eliminar línea", role: .destructive) { Task { await store.removeLine(lineID: line.id, from: order.id, reason: correctionReason) } }
                            } label: { Image(systemName: "ellipsis.circle") }
                        }
                    }
                }
                if BusinessRules.requiresManager(for: order) {
                    TextField("Motivo obligatorio para corregir", text: $correctionReason).textFieldStyle(.roundedBorder).padding(.horizontal)
                }
                Divider()
                HStack { Text("TOTAL").font(.headline); Spacer(); Text(order.total.currencyText).font(.title.bold()) }.padding()
                actionBar(order)
            } else {
                ContentUnavailableView("Comanda vacía", systemImage: "fork.knife", description: Text("Selecciona productos para comenzar."))
            }
        }
    }

    private func actionBar(_ order: Order) -> some View {
        VStack(spacing: 10) {
            HStack {
                Button { showTransfer = true } label: { Label("Trasladar", systemImage: "arrow.left.arrow.right") }
                Spacer()
                Button {
                    Task { await printOrder(order) }
                } label: {
                    Label("Imprimir", systemImage: "printer")
                }
                .disabled(printerManager.selectedPrinter == nil || printerManager.isPrinting)
                Spacer()
                Button("Pedir cuenta") { Task { await store.setStatus(.billRequested, orderID: order.id) } }
            }
            Button { showPayment = true } label: { Label("Cobrar \(order.total.currencyText)", systemImage: "eurosign.circle.fill").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }.padding()
    }

    private func printOrder(_ order: Order) async {
        do {
            try await printerManager.printOrder(order, positionName: position?.name ?? "Comanda")
            printMessage = "Comanda enviada a \(printerManager.selectedPrinter?.name ?? "la impresora")."
        } catch {
            printMessage = error.localizedDescription
        }
    }

    private var paymentSheet: some View {
        VStack(spacing: 24) {
            Text("Cobrar comanda").font(.title.bold())
            Text(order?.total.currencyText ?? "—").font(.system(size: 44, weight: .bold))
            HStack(spacing: 16) {
                ForEach(PaymentMethod.allCases) { method in
                    Button {
                        guard let id = order?.id else { return }
                        Task { await store.pay(orderID: id, method: method); showPayment = false; dismiss() }
                    } label: {
                        VStack { Image(systemName: method.symbol).font(.largeTitle); Text(method.title) }.frame(width: 130, height: 100)
                    }.buttonStyle(.borderedProminent)
                }
            }
            Button("Cancelar") { showPayment = false }
        }
        .padding(horizontalSizeClass == .compact ? 20 : 40)
        #if os(macOS)
        .frame(minWidth: 420)
        #endif
    }

    private var transferSheet: some View {
        NavigationStack {
            List(store.positions.filter { $0.id != positionID }) { target in
                Button {
                    guard let id = order?.id else { return }
                    Task { await store.move(orderID: id, to: target.id); showTransfer = false; dismiss() }
                } label: {
                    HStack { Text(target.name); Spacer(); Text(store.order(at: target.id) == nil ? "Libre" : "Fusionar").foregroundStyle(.secondary) }
                }
            }.navigationTitle("Trasladar comanda")
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 500)
        #endif
    }
}
