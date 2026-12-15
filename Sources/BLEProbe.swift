import CoreBluetooth
import Foundation

/// Two Bluetooth LE experiments:
/// 1. rescan(): ask iOS for already-connected peripherals exposing any of a broad list of services
///    (generic GAP/GATT, battery, device info, HID, LE Audio, Apple-assigned UUIDs), connect to them,
///    list every service and read every readable characteristic.
/// 2. scanAdvertisements(): unfiltered scan, then a summary of everything heard, Apple manufacturer
///    data (0x004C) first. Proximity-pairing frames (4c 00 07 ...) are logged whenever they change.
final class BLEProbe: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var lines: [String] = []

    private var central: CBCentralManager!
    private var peripherals: [UUID: CBPeripheral] = [:]
    private let batteryLevel = CBUUID(string: "2A19")

    /// AirPods ID shown by AllMyBatteries on this phone, for comparison.
    private let allMyBatteriesId = "B8C56355"

    private let probeServices: [(String, String)] = [
        ("1800", "GAP"), ("1801", "GATT"), ("180F", "Battery"), ("180A", "Device Info"),
        ("1812", "HID"), ("1844", "VCS"), ("184E", "ASCS"), ("184F", "BASS"), ("1850", "PACS"),
        ("1853", "CAS"), ("1855", "TMAS"), ("1858", "GMAS"),
        ("FD44", "Apple FD44"), ("FE13", "Apple FE13"), ("FEC7", "Apple FEC7"), ("FEC8", "Apple FEC8"),
        ("FEC9", "Apple FEC9"), ("FECA", "Apple FECA"), ("FECB", "Apple FECB"), ("FECC", "Apple FECC"),
        ("FECD", "Apple FECD"), ("FECE", "Apple FECE"), ("FECF", "Apple FECF"),
        ("D0611E78-BBB4-4591-A5F8-487910AE4366", "Apple Continuity"),
        ("9FA480E0-4967-4542-9390-D343DC5D04AE", "Apple Nearby"),
    ]

    private struct Seen {
        var name: String?
        var rssi: Int
        var count: Int
        var mfr: String?
        var services: [String]
        var connectable: Bool
    }
    private var seen: [UUID: Seen] = [:]
    private var scanTimer: Timer?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func log(_ s: String) {
        let t = Date().formatted(date: .omitted, time: .standard)
        lines.append("\(t) \(s)")
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }

    private func name(_ p: CBPeripheral) -> String {
        let mark = p.identifier.uuidString.hasPrefix(allMyBatteriesId) ? " <<< AllMyBatteries ID" : ""
        return "\(p.name ?? "?") [\(p.identifier.uuidString.prefix(8))]\(mark)"
    }

    private static func hex(_ d: Data) -> String {
        d.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 1. Connected peripherals

    func rescan() {
        guard central.state == .poweredOn else {
            log("central not powered on (state \(central.state.rawValue))")
            return
        }
        var hits: [String] = []
        for (uuid, label) in probeServices {
            let found = central.retrieveConnectedPeripherals(withServices: [CBUUID(string: uuid)])
            guard !found.isEmpty else { continue }
            hits.append("\(label)=\(found.count)")
            for p in found {
                log("  [\(label)] \(name(p)) state=\(p.state.rawValue)")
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
        log("retrieveConnectedPeripherals over \(probeServices.count) services: \(hits.isEmpty ? "nothing" : hits.joined(separator: ", "))")
    }

    /// Connect to the AirPods peripheral that AllMyBatteries shows (ID taken from its "More Info" screen).
    func connectAllMyBatteriesDevice() {
        guard central.state == .poweredOn else {
            log("central not powered on (state \(central.state.rawValue))")
            return
        }
        guard let id = UUID(uuidString: "B8C56355-7BB3-267D-D5A0-F5E8F8AE7E4E") else { return }
        let found = central.retrievePeripherals(withIdentifiers: [id])
        log("retrievePeripherals(B8C56355…): \(found.count)")
        for p in found {
            log("  \(name(p)) state=\(p.state.rawValue)")
            peripherals[p.identifier] = p
            p.delegate = self
            if p.state == .connected {
                p.discoverServices(nil)
            } else {
                central.connect(p)
            }
        }
    }

    // MARK: 2. Advertisement scan

    func scanAdvertisements(seconds: TimeInterval = 20) {
        guard central.state == .poweredOn else {
            log("central not powered on (state \(central.state.rawValue))")
            return
        }
        seen.removeAll()
        log("scan started for \(Int(seconds)) s, no filter")
        central.scanForPeripherals(withServices: nil,
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        scanTimer?.invalidate()
        scanTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.finishScan()
        }
    }

    private func finishScan() {
        central.stopScan()
        let appleCount = seen.values.filter { $0.mfr?.hasPrefix("4c00") == true }.count
        log("scan done: \(seen.count) peripherals, \(appleCount) with Apple manufacturer data")
        let sorted = seen.sorted { a, b in
            let aKey = (a.value.mfr?.hasPrefix("4c00") == true) || a.value.name != nil
            let bKey = (b.value.mfr?.hasPrefix("4c00") == true) || b.value.name != nil
            if aKey != bKey { return aKey }
            return a.value.rssi > b.value.rssi
        }
        for (id, s) in sorted.prefix(60) {
            let mark = id.uuidString.hasPrefix(allMyBatteriesId) ? " <<< AllMyBatteries ID" : ""
            log("  \(s.name ?? "-") [\(id.uuidString.prefix(8))] rssi=\(s.rssi) n=\(s.count) conn=\(s.connectable) svc=[\(s.services.joined(separator: ","))] mfr=\(s.mfr ?? "-")\(mark)")
        }
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        log("central state=\(c.state.rawValue) authorization=\(CBManager.authorization.rawValue)")
        if c.state == .poweredOn { rescan() }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData ad: [String: Any], rssi: NSNumber) {
        let isNew = seen[p.identifier] == nil
        var s = seen[p.identifier] ?? Seen(name: nil, rssi: rssi.intValue, count: 0, mfr: nil, services: [], connectable: false)
        let previousMfr = s.mfr
        s.count += 1
        s.rssi = rssi.intValue
        if let n = p.name ?? (ad[CBAdvertisementDataLocalNameKey] as? String) { s.name = n }
        if let d = ad[CBAdvertisementDataManufacturerDataKey] as? Data { s.mfr = Self.hex(d) }
        if let u = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] { s.services = u.map { $0.uuidString } }
        if let cn = ad[CBAdvertisementDataIsConnectable] as? NSNumber { s.connectable = cn.boolValue }
        seen[p.identifier] = s

        if let n = s.name, n.localizedCaseInsensitiveContains("airpods"), peripherals[p.identifier] == nil {
            peripherals[p.identifier] = p
            p.delegate = self
            log("connecting to \(name(p)) found in scan")
            central.connect(p)
        }

        if let mfr = s.mfr, mfr.hasPrefix("4c0007"), isNew || mfr != previousMfr {
            log("Apple proximity-pairing [\(p.identifier.uuidString.prefix(8))] rssi=\(s.rssi): \(mfr)")
        }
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
        let ids = (s.characteristics ?? []).map { "\($0.uuid.uuidString)(p=\($0.properties.rawValue))" }
        log("\(name(p)) \(s.uuid.uuidString) chars: [\(ids.joined(separator: ", "))]\(error.map { " error: \($0.localizedDescription)" } ?? "")")
        for ch in s.characteristics ?? [] {
            if ch.properties.contains(.read) { p.readValue(for: ch) }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) { p.setNotifyValue(true, for: ch) }
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor ch: CBCharacteristic, error: Error?) {
        if let error {
            log("\(name(p)) notify \(ch.uuid.uuidString) error: \(error.localizedDescription)")
        } else {
            log("\(name(p)) notify \(ch.uuid.uuidString) on=\(ch.isNotifying)")
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor ch: CBCharacteristic, error: Error?) {
        let data = ch.value ?? Data()
        var text = Self.hex(data)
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
