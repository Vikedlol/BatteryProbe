import CoreBluetooth
import Foundation

/// Asks iOS for already-connected peripherals exposing the standard Battery Service (0x180F)
/// or Device Information (0x180A), connects to them and logs every readable characteristic.
final class BLEProbe: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var lines: [String] = []

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private let batteryService = CBUUID(string: "180F")
    private let deviceInfoService = CBUUID(string: "180A")
    private let batteryLevel = CBUUID(string: "2A19")

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func log(_ s: String) {
        let t = Date().formatted(date: .omitted, time: .standard)
        lines.append("\(t) \(s)")
        if lines.count > 120 { lines.removeFirst(lines.count - 120) }
    }

    private func name(_ p: CBPeripheral) -> String {
        "\(p.name ?? "?") [\(p.identifier.uuidString.prefix(8))]"
    }

    func rescan() {
        guard central.state == .poweredOn else {
            log("central not powered on (state \(central.state.rawValue))")
            return
        }
        for (label, services) in [("180F", [batteryService]), ("180A", [deviceInfoService])] {
            let found = central.retrieveConnectedPeripherals(withServices: services)
            log("retrieveConnectedPeripherals(\(label)): \(found.count)")
            for p in found {
                log("  \(name(p)) state=\(p.state.rawValue)")
                guard peripherals[p.identifier] == nil else { continue }
                peripherals[p.identifier] = p
                p.delegate = self
                if p.state == .connected {
                    p.discoverServices(nil)
                } else {
                    central.connect(p)
                }
            }
        }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("central state=\(c.state.rawValue) authorization=\(CBManager.authorization.rawValue)")
        if c.state == .poweredOn { rescan() }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        log("connected \(name(p))")
        p.discoverServices(nil)
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        log("connect failed \(name(p)): \(error?.localizedDescription ?? "-")")
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        log("disconnected \(name(p)): \(error?.localizedDescription ?? "-")")
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        let ids = (p.services ?? []).map { $0.uuid.uuidString }
        log("\(name(p)) services: [\(ids.joined(separator: ", "))]\(error.map { " error: \($0.localizedDescription)" } ?? "")")
        for s in p.services ?? [] { p.discoverCharacteristics(nil, for: s) }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        let ids = (s.characteristics ?? []).map { $0.uuid.uuidString }
        log("\(name(p)) \(s.uuid.uuidString) chars: [\(ids.joined(separator: ", "))]")
        for ch in s.characteristics ?? [] {
            if ch.properties.contains(.read) { p.readValue(for: ch) }
            if ch.uuid == batteryLevel && ch.properties.contains(.notify) { p.setNotifyValue(true, for: ch) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        let data = ch.value ?? Data()
        var text = data.map { String(format: "%02x", $0) }.joined()
        if ch.uuid == batteryLevel, let b = data.first {
            text = "BATTERY \(b)%"
        } else if let s = String(data: data, encoding: .utf8), !s.isEmpty,
                  s.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }) {
            text += " \"\(s)\""
        }
        let svc = ch.service?.uuid.uuidString ?? "?"
        log("\(name(p)) \(svc)/\(ch.uuid.uuidString) = \(text)\(error.map { " error: \($0.localizedDescription)" } ?? "")")
    }
}
