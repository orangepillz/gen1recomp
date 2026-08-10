import Foundation

/// Button bit assignments in the USB HID report's button field
/// (payload bytes 2–4, little-endian). Measured directly from hardware with
/// `procon2 learn` — this differs from the Bluetooth LE bit layout!
struct SW2Buttons: OptionSet {
    let rawValue: UInt32

    // payload byte 2
    static let b        = SW2Buttons(rawValue: 1 << 0)
    static let a        = SW2Buttons(rawValue: 1 << 1)
    static let y        = SW2Buttons(rawValue: 1 << 2)
    static let x        = SW2Buttons(rawValue: 1 << 3)
    static let r        = SW2Buttons(rawValue: 1 << 4)
    static let zr       = SW2Buttons(rawValue: 1 << 5)
    static let plus     = SW2Buttons(rawValue: 1 << 6)
    static let rStick   = SW2Buttons(rawValue: 1 << 7)
    // payload byte 3
    static let dpadDown = SW2Buttons(rawValue: 1 << 8)
    static let dpadRight = SW2Buttons(rawValue: 1 << 9)
    static let dpadLeft = SW2Buttons(rawValue: 1 << 10)
    static let dpadUp   = SW2Buttons(rawValue: 1 << 11)
    static let l        = SW2Buttons(rawValue: 1 << 12)
    static let zl       = SW2Buttons(rawValue: 1 << 13)
    static let minus    = SW2Buttons(rawValue: 1 << 14)
    static let lStick   = SW2Buttons(rawValue: 1 << 15)
    // payload byte 4
    static let home     = SW2Buttons(rawValue: 1 << 16)
    static let capture  = SW2Buttons(rawValue: 1 << 17)
    static let gr       = SW2Buttons(rawValue: 1 << 18)
    static let gl       = SW2Buttons(rawValue: 1 << 19)
    static let c        = SW2Buttons(rawValue: 1 << 20)

    static let names: [(SW2Buttons, String)] = [
        (.a, "A"), (.b, "B"), (.x, "X"), (.y, "Y"),
        (.l, "L"), (.r, "R"), (.zl, "ZL"), (.zr, "ZR"),
        (.minus, "−"), (.plus, "+"), (.home, "Home"), (.capture, "Capture"), (.c, "C"),
        (.lStick, "LStick"), (.rStick, "RStick"),
        (.dpadUp, "↑"), (.dpadDown, "↓"), (.dpadLeft, "←"), (.dpadRight, "→"),
        (.gl, "GL"), (.gr, "GR"),
    ]

    var pressedNames: [String] {
        Self.names.filter { contains($0.0) }.map { $0.1 }
    }
}

/// A decoded controller input report.
struct InputReport {
    let buttons: SW2Buttons
    let leftStick: (x: Int, y: Int)   // 12-bit, center ≈ 2048
    let rightStick: (x: Int, y: Int)
    let raw: [UInt8]

    /// Parse a USB HID input report payload (report-ID byte already stripped).
    ///
    /// Layout (payload offsets, from NSW2-controller-enabler):
    ///   [0..1]  counter/timer
    ///   [2..5]  button field (little-endian u32; bits ≥24 = GL/GR paddles)
    ///   [5..7]  left stick, packed 12-bit x/y   ← note: byte 5 is shared;
    ///   [8..10] right stick, packed 12-bit x/y     verified against hardware
    static func parse(payload: [UInt8]) -> InputReport? {
        guard payload.count >= 11 else { return nil }

        // Button field: read 3 bytes (bits 0–23). The GL/GR paddle bits (24/25)
        // live in the 4th byte over BLE; over USB their location still needs
        // hardware verification — `procon2 monitor --raw` highlights changing
        // bytes so we can pin them down.
        let buttonBits = UInt32(payload[2])
            | UInt32(payload[3]) << 8
            | UInt32(payload[4]) << 16

        let ls = unpack12BitPair(payload[5], payload[6], payload[7])
        let rs = unpack12BitPair(payload[8], payload[9], payload[10])

        return InputReport(
            buttons: SW2Buttons(rawValue: buttonBits),
            leftStick: ls,
            rightStick: rs,
            raw: payload
        )
    }

    private static func unpack12BitPair(_ b0: UInt8, _ b1: UInt8, _ b2: UInt8) -> (x: Int, y: Int) {
        let x = Int(b0) | (Int(b1 & 0x0F) << 8)
        let y = Int(b1 >> 4) | (Int(b2) << 4)
        return (x, y)
    }

    var summaryLine: String {
        let names = buttons.pressedNames
        let buttonText = names.isEmpty ? "—" : names.joined(separator: " ")
        return String(
            format: "L(%4d,%4d) R(%4d,%4d)  %@",
            leftStick.x, leftStick.y, rightStick.x, rightStick.y, buttonText
        )
    }
}
