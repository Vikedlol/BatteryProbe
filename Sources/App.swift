import SwiftUI
import UIKit

@main
struct BatteryProbeApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

final class ProbeModel: ObservableObject {
    @Published var loadStatus = ""
    @Published var observerStatus = ""
    @Published var devices: [ProbeDevice] = []
    @Published var lastUpdate = Date()
    let classInfo: String
    private var timer: Timer?

    init() {
        loadStatus = BatteryProbe.loadFramework()
        classInfo = BatteryProbe.classInfo()
        observerStatus = BatteryProbe.startObserving { [weak self] in self?.refresh() }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func refresh() {
        devices = BatteryProbe.devices()
        lastUpdate = Date()
    }

    var report: String {
        var s = "BatteryProbe report \(Date())\n"
        s += "iOS \(UIDevice.current.systemVersion)\n\(loadStatus)\n\(observerStatus)\n"
        s += "devices: \(devices.count)\n\n"
        for d in devices {
            s += "### \(d.title)  percent=\(d.percent) charging=\(d.charging)\n"
            s += d.lines.joined(separator: "\n") + "\n\n"
        }
        s += "--- class info ---\n" + classInfo
        return s
    }
}

struct ContentView: View {
    @StateObject private var model = ProbeModel()
    @StateObject private var ble = BLEProbe()
    @State private var copied = false

    var body: some View {
        NavigationView {
            List {
                Section("Status") {
                    Text(model.loadStatus).font(.footnote.monospaced())
                    Text(model.observerStatus).font(.footnote.monospaced())
                    Text("Updated \(model.lastUpdate.formatted(date: .omitted, time: .standard)) · \(model.devices.count) devices")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }

                Section("Devices") {
                    if model.devices.isEmpty {
                        Text("No devices. Open the AirPods case next to the phone and wait a few seconds.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(Array(model.devices.enumerated()), id: \.offset) { _, d in
                        DisclosureGroup {
                            ForEach(d.lines, id: \.self) { line in
                                Text(line).font(.caption.monospaced()).textSelection(.enabled)
                            }
                        } label: {
                            HStack {
                                Text(d.title)
                                Spacer()
                                Text(d.percent >= 0 ? "\(d.percent)%" : "—").bold()
                                if d.charging { Image(systemName: "bolt.fill").foregroundColor(.green) }
                            }
                        }
                    }
                }

                Section("Bluetooth LE (0x180F battery, 0x180A device info)") {
                    Button("Rescan connected peripherals") { ble.rescan() }
                    Button("Scan advertisements (20 s)") { ble.scanAdvertisements() }
                    Button("Connect AirPods (AllMyBatteries ID)") { ble.connectAllMyBatteriesDevice() }
                    ForEach(Array(ble.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }

                Section("Class info") {
                    DisclosureGroup("Methods") {
                        Text(model.classInfo).font(.caption2.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("BatteryProbe")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Refresh") { model.refresh() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(copied ? "Copied" : "Copy report") {
                        UIPasteboard.general.string = model.report
                            + "\n--- bluetooth ---\n" + ble.lines.joined(separator: "\n")
                        copied = true
                    }
                }
            }
        }
    }
}
