import SwiftUI
import PolicyCore
import PolicyWire

struct ControlCenterPane: View {
    @Environment(SettingsStore.self) private var settingsStore
    var body: some View {
        @Bindable var store = settingsStore
        PaneScaffold(.controlCenter) {
            grid {
                SettingsRow(label: "Menu Bar Icon") {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker(selection: $store.settings.controlCenter.menuBarStyle) {
                            Text("Traffic rates with meters").tag(MenuBarStyle.rates)
                            Text("Shield symbol").tag(MenuBarStyle.symbol)
                        } label: {
                            Label(tr("Show"), systemImage: "menubar.rectangle")
                        }.pickerStyle(.radioGroup)
                        if store.settings.controlCenter.menuBarStyle == .symbol {
                            Toggle(isOn: $store.settings.controlCenter.numericRates) { Label(tr("Show numeric traffic rate"), systemImage: "speedometer") }
                        }
                        Toggle(isOn: $store.settings.controlCenter.flashOnBlocked) {
                            Label(tr("Flash when a connection is blocked"), systemImage: "bolt.horizontal.circle")
                        }
                        Toggle(isOn: $store.settings.controlCenter.inactivityWarning) {
                            Label(tr("Show a warning sign when the filter is off"), systemImage: "exclamationmark.triangle")
                        }
                        Toggle(isOn: $store.settings.controlCenter.silentModeSymbol) {
                            Label(tr("Show a symbol in silent modes"), systemImage: "checkmark.circle")
                        }
                    }.toggleStyle(.checkbox)
                }
                Divider()
                SettingsRow(label: "Traffic rate unit", detail: "Traffic rates are shown in the menu bar, in Control Center and in the Network Monitor.") {
                    Picker("Traffic rate unit", selection: $store.settings.controlCenter.rateUnit) {
                        Text("Bytes per second").tag(RateUnit.bytes)
                        Text("Bits per second").tag(RateUnit.bits)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                SettingsRow(label: "Show traffic rates above chart") {
                    Picker("Show traffic rates above chart", selection: $store.settings.controlCenter.ratesAboveChart) {
                        ForEach(RatesDisplay.allCases) { Text(verbatim: $0.title).tag($0) }
                    }.labelsHidden().fixedSize()
                }
                SettingsRow(label: "Traffic meter") {
                    Picker("Traffic meter", selection: $store.settings.controlCenter.meterStyle) {
                        Text("History of the last five minutes").tag(MeterStyle.history)
                        Text("Current rate").tag(MeterStyle.rate)
                    }.labelsHidden().fixedSize()
                }
                CheckRow(title: "Expand Recently Denied", isOn: $store.settings.controlCenter.recentlyDeniedExpanded)
                Divider()
                ControlCenterHotKeyRow()
            }
        }
    }
}
