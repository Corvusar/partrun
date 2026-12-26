import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var confirmingSignOut = false
    @State private var replacingKey = false
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var column = NavigationSplitViewColumn.sidebar
    @AppStorage(Money.showKey) private var showsPrices = true
    @AppStorage(Money.currencyKey) private var currency = Money.localCurrency

    var body: some View {
        // One page and Computers behind it. With room for both, Computers is beside it.
        NavigationSplitView(columnVisibility: $columns, preferredCompactColumn: $column) {
            Form {
                Section(titled: "settings.sync") {
                    SyncLine(status: model.syncStatus, syncedAt: model.syncedAt, pending: model.unsentCount)
                    Button("sync.now") { Task { await model.sync() } }
                        .disabled(model.pauseSync || model.syncing)
                    Toggle("settings.pause", isOn: $model.pauseSync)
                }
                .listRowBackground(Palette.surface)
                Section {
                    NavigationLink { ComputersView(model: model) } label: {
                        LabeledContent {
                            if !model.computers.isEmpty {
                                Text("settings.computers.count \(model.computers.count)")
                                    .foregroundStyle(Palette.secondary)
                            }
                        } label: {
                            Label("computers.title", systemImage: "desktopcomputer")
                        }
                    }
                    .accessibilityLabel(Text("computers.title"))
                    if model.takesStorage {
                        NavigationLink { StorageView(model: model) } label: {
                            LabeledContent {
                                let phoneBytes = model.savedModels.values.reduce(0, +)
                                if phoneBytes > 0 {
                                    Text(verbatim: Int64(phoneBytes).formatted(.byteCount(style: .file)))
                                        .foregroundStyle(Palette.secondary)
                                }
                            } label: {
                                Label("storage.title", systemImage: "externaldrive")
                            }
                        }
                        .accessibilityLabel(Text("storage.title"))
                    }
                }
                .listRowBackground(Palette.surface)
                if model.takesPrices {
                    Section {
                        Toggle("settings.showPrices", isOn: $showsPrices).accessibilityIdentifier("showPrices")
                        if showsPrices {
                            LabeledContent("settings.currency") {
                                CurrencyMenu(selection: $currency, used: model.currencies)
                            }
                        }
                    } header: {
                        SectionText("settings.prices")
                    } footer: {
                        SectionText("settings.prices.footer")
                    }
                    .listRowBackground(Palette.surface)
                }
                ReminderSection(model: model)
                Section {
                    if let session = model.session {
                        LabeledContent("settings.server") {
                            Text(session.endpoint.host() ?? session.endpoint.absoluteString)
                                .foregroundStyle(Palette.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    NavigationLink("about.title") { AboutView(model: model) }
                } footer: {
                    if model.session != nil, !model.keychainSaved { SectionText("settings.temporary") }
                }
                .listRowBackground(Palette.surface)
                if model.session != nil, model.takesKeyChange {
                    Section {
                        Button("recovery.replace") { replacingKey = true }.disabled(model.busy)
                    } header: {
                        SectionText("recovery.field")
                    } footer: {
                        SectionText("recovery.replace.footer")
                    }
                    .listRowBackground(Palette.surface)
                }
                Section {
                    Button("settings.signOut", role: .destructive) { confirmingSignOut = true }
                        .dangerRow()
                        .disabled(model.syncing || model.busy)
                        .confirmationDialog("settings.signOut.title", isPresented: $confirmingSignOut,
                                            titleVisibility: .visible) {
                            Button("settings.signOut", role: .destructive) { Task { await model.signOut() } }
                        } message: {
                            Text("settings.signOut.message")
                        }
                    if let error = model.error { ErrorLabel(message: error) }
                } footer: {
                    if model.unsentCount > 0 { SectionText("settings.pending \(model.unsentCount)") }
                }
                .listRowBackground(Palette.surface)
            }
            .screenBackground()
            .navigationTitle("settings.title")
            .toolbar(removing: .sidebarToggle)
            .sheet(isPresented: $replacingKey, onDismiss: { model.settleKeyChange() }) { ReplaceKeySheet(model: model) }
        } detail: {
            NavigationStack { ComputersView(model: model) }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

#if DEBUG
#Preview("Settings") { SettingsView(model: .offlinePreview) }
#endif
