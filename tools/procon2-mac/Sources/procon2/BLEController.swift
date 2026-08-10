import Foundation
import CoreBluetooth

/// Bluetooth LE client for Switch 2 controllers. The controller advertises a
/// custom Nintendo GATT service; input arrives as notifications, commands go
/// to the writable characteristic. (Protocol: Nohzockt/Switch2-Controllers.)
final class BLEController: NSObject {
    static let nintendoService = CBUUID(string: "AB7DE9BE-89FE-49AD-828F-118F09DF7FD0")
    // Channel mapping from BlueRetro's ATT handles (sw2.h), aligned with the
    // controller's characteristic declaration order:
    // The Switch 2 Pro Controller's continuous 112-byte reports arrive on
    // the second Nintendo input channel (7492866C-…-C0F9). The similarly
    // named …-C0F8 channel carries shorter status reports, while …-7FD2 only
    // emits startup state on this hardware revision.
    //   0x0012 rumble OUT      → CC483F51-…-B05    (write-no-rsp)
    //   0x0014 command channel → 649D4AC9-…-F005   (write-no-rsp)
    //   0x0016 rumble+command  → 3DACBC7E-…-B379   (write-no-rsp)
    //   0x001A command ACKs    → C765A961-…-836A   (notify)
    static let inputCharUUID = CBUUID(string: "7492866C-EC3E-4619-8258-32755FFCC0F9")
    static let rumbleCharUUID = CBUUID(string: "CC483F51-9258-427D-A939-630C31F72B05")
    static let secondaryRumbleCharUUID = CBUUID(string: "CC483F51-9258-427D-A939-630C31F72B06")
    static let commandChar = CBUUID(string: "649D4AC9-8EB7-4E6C-AF44-1EA54FE5F005")
    static let rumbleCmdCharUUID = CBUUID(string: "3DACBC7E-6955-40B5-8EAF-6F9809E8B379")
    static let ackCharUUID = CBUUID(string: "C765A961-D9D8-4D36-A20A-5315B111836A")

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var inputChar: CBCharacteristic?
    private var outputChar: CBCharacteristic?
    private var rumbleChar: CBCharacteristic?
    private var onReport: (([UInt8]) -> Void)?
    private var onReady: (() -> Void)?
    /// Called with frames from any non-input notify characteristic (ACKs etc.),
    /// tagged with a short UUID prefix so channels can be told apart.
    var onCommandResponse: ((String, [UInt8]) -> Void)?

    /// BLE input layout: buttons at [4..7], sticks packed at [10..15].
    /// Map BLE bit positions onto the USB-oriented SW2Buttons flags used by
    /// the rest of the helper.
    static func translate(bleData data: [UInt8]) -> InputReport? {
        // The Pro Controller's secondary live channel sends 112-byte reports
        // whose leading payload matches USB (buttons [2..4], sticks [5..10]).
        if data.count >= 100 { return InputReport.parse(payload: data) }
        guard data.count >= 16 else { return nil }
        let bits = UInt32(data[4]) | UInt32(data[5]) << 8
            | UInt32(data[6]) << 16 | UInt32(data[7]) << 24
        let pairs: [(Int, SW2Buttons)] = [
            (0, .y), (1, .x), (2, .b), (3, .a), (6, .r), (7, .zr),
            (8, .minus), (9, .plus), (10, .rStick), (11, .lStick),
            (12, .home), (13, .capture), (14, .c),
            (16, .dpadDown), (17, .dpadUp), (18, .dpadRight), (19, .dpadLeft),
            (22, .l), (23, .zl), (24, .gr), (25, .gl),
        ]
        var buttons = SW2Buttons()
        for (bit, flag) in pairs where bits & (1 << UInt32(bit)) != 0 {
            buttons.insert(flag)
        }
        let lx = Int(data[10]) | (Int(data[11] & 0x0F) << 8)
        let ly = Int(data[11] >> 4) | (Int(data[12]) << 4)
        let rx = Int(data[13]) | (Int(data[14] & 0x0F) << 8)
        let ry = Int(data[14] >> 4) | (Int(data[15]) << 4)
        return InputReport(buttons: buttons, leftStick: (lx, ly),
                           rightStick: (rx, ry), raw: data)
    }

    func start(onReady: (() -> Void)? = nil, onReport: @escaping ([UInt8]) -> Void) {
        self.onReport = onReport
        self.onReady = onReady
        central = CBCentralManager(delegate: self, queue: nil)
    }

    /// Send a command to the controller's command channel.
    func send(_ bytes: [UInt8]) {
        guard let peripheral, let outputChar else { return }
        let type: CBCharacteristicWriteType =
            outputChar.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(Data(bytes), for: outputChar, type: type)
    }

    /// Send a rumble output frame (LRA ops) to the rumble channel.
    func sendRumble(_ bytes: [UInt8]) {
        guard let peripheral, let rumbleChar else { return }
        peripheral.writeValue(Data(bytes), for: rumbleChar, type: .withoutResponse)
    }

    /// Assign player one using the Switch 2 BLE command framing. Besides the
    /// visible LED, this finishes the controller-side player session after a
    /// raw CoreBluetooth connection.
    private func assignPlayerOne() {
        guard let peripheral, let rumbleChar else { return }
        let command: [UInt8] = [
            0x30, 0x01, 0x00, 0x30, 0x00, 0x08, 0x00, 0x00,
            0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ]
        peripheral.writeValue(Data(command), for: rumbleChar, type: .withoutResponse)
        log("Requested Bluetooth player 1 indicator.")
    }

}

extension BLEController: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            log("Bluetooth is on — scanning for the controller...")
            log("(Put it in pairing mode: hold the small sync button on top until the LEDs sweep.)")
            central.scanForPeripherals(withServices: nil, options: nil)
        case .unauthorized:
            fail("Bluetooth permission denied. Allow it in System Settings → Privacy & Security → Bluetooth.")
        case .poweredOff:
            log("Bluetooth is OFF — turn it on in Control Center; scan will start automatically.")
        default:
            break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? ""
        var isController = ["pro controller", "joy-con", "nintendo"].contains { name.lowercased().contains($0) }

        if !isController,
           let mfg = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
           mfg.count >= 6, mfg[4] == 0x03, mfg[5] == 0x7E {
            isController = true // Nintendo vendor signature in manufacturer data
        }
        guard isController else { return }

        log("Found: \(name.isEmpty ? "Nintendo controller" : name) (RSSI \(RSSI))")
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        log("Connected — discovering services...")
        peripheral.discoverServices([Self.nintendoService])
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        log("Controller disconnected" + (error.map { " (\($0.localizedDescription))" } ?? "") + " — rescanning...")
        inputChar = nil
        outputChar = nil
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        log("Connect failed (\(error?.localizedDescription ?? "unknown")) — rescanning...")
        central.scanForPeripherals(withServices: nil, options: nil)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.nintendoService }) else {
            log("Nintendo service not found; got: \(peripheral.services?.map(\.uuid.uuidString) ?? [])")
            return
        }
        peripheral.discoverCharacteristics(nil, for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        let chars = service.characteristics ?? []
        for char in chars {
            let props = [
                char.properties.contains(.notify) ? "notify" : nil,
                char.properties.contains(.write) ? "write" : nil,
                char.properties.contains(.writeWithoutResponse) ? "write-no-rsp" : nil,
                char.properties.contains(.read) ? "read" : nil,
            ].compactMap { $0 }.joined(separator: ",")
            log("  characteristic \(char.uuid.uuidString) [\(props)]")
        }

        inputChar = chars.first { $0.uuid == Self.inputCharUUID }
            ?? chars.first { $0.properties.contains(.notify) }
        outputChar = chars.first { $0.uuid == Self.commandChar }
        rumbleChar = chars.first { $0.uuid == Self.secondaryRumbleCharUUID }
            ?? chars.first { $0.uuid == Self.rumbleCharUUID }

        guard inputChar != nil else {
            log("No notify characteristic found in the Nintendo service.")
            return
        }
        // Subscribe to everything that can notify — ACKs included.
        for char in chars where char.properties.contains(.notify) {
            peripheral.setNotifyValue(true, for: char)
        }
        if let outputChar {
            log("Command channel: \(outputChar.uuid.uuidString)")
        }
        log("Subscribing to input notifications...")
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic == inputChar else { return }
        if let error {
            log("Input notification subscription failed: \(error.localizedDescription)")
            return
        }
        guard characteristic.isNotifying else { return }
        log("Subscribed to input — wireless reports are live.")
        assignPlayerOne()
        onReady?()
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let data = characteristic.value else { return }
        if characteristic == inputChar {
            onReport?([UInt8](data))
        } else {
            onCommandResponse?(characteristic.uuid.uuidString, [UInt8](data))
        }
    }
}
