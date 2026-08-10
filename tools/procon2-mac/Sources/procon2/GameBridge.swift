import Foundation
import Network

/// Streams decoded BLE controller state to gen1recomp over localhost UDP.
/// This avoids a system-wide virtual HID driver: only the game opted into
/// port 29869 sees the controller.
enum GameBridge {
    static let port: NWEndpoint.Port = 29869

    static func run() {
        let sender = NWConnection(host: "127.0.0.1", port: port, using: .udp)
        sender.start(queue: .main)

        var sequence: UInt8 = 0
        let ble = BLEController()
        ble.start(onReady: {
            log("Bluetooth game bridge is live on localhost:\(port).")
            log("Keep this process running while playing; Ctrl-C stops it.")
        }, onReport: { data in
            guard let report = BLEController.translate(bleData: data) else { return }
            let bits = report.buttons.rawValue
            var packet: [UInt8] = [0x50, 0x32, 0x47, 0x50, sequence,
                                   UInt8(bits & 0xFF),
                                   UInt8((bits >> 8) & 0xFF),
                                   UInt8((bits >> 16) & 0xFF)]
            sequence &+= 1
            for value in [report.leftStick.x, report.leftStick.y,
                          report.rightStick.x, report.rightStick.y] {
                let word = UInt16(clamping: value)
                packet.append(UInt8(word & 0xFF))
                packet.append(UInt8(word >> 8))
            }
            sender.send(content: Data(packet), completion: .contentProcessed { _ in })
        })
        CFRunLoopRun()
    }
}
