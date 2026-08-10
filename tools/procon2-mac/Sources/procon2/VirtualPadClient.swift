import Foundation
import IOKit.hid

struct ProcError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

/// Talks to the VirtualProCon2 driver's gamepad through plain HID reports —
/// no user client, no entitlements, no root:
///   - SetReport(feature 0x7F, [0x7F, <input report>]) injects gamepad input
///   - GetReport(feature 0x7F) drains the latest rumble report from games
final class VirtualPadClient {
    static let controlReportID: CFIndex = 0x7F

    private var device: IOHIDDevice?
    private var manager: IOHIDManager?
    private var lastRumbleSeq: UInt64 = 0
    var onRumble: (([UInt8]) -> Void)?

    func connect() throws {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        // The virtual pad is distinguished from the real wired controller by
        // its serial number.
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDVendorIDKey: ProCon2.vendorID,
            kIOHIDProductIDKey: ProCon2.ProductID.proController2.rawValue,
            kIOHIDSerialNumberKey: "procon2-virtual",
        ] as CFDictionary)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let device = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            throw ProcError("Virtual gamepad not found. Is the driver extension activated? " +
                            "(Run /Applications/ProCon2VirtualPad.app once and approve it.)")
        }
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            throw ProcError("Could not open the virtual gamepad device.")
        }
        self.manager = manager
        self.device = device
    }

    /// Inject one full input report (starting with its report-ID byte).
    @discardableResult
    func postInputReport(_ report: [UInt8]) -> Bool {
        guard let device else { return false }
        var buf = [UInt8](repeating: 0, count: 65)
        buf[0] = UInt8(Self.controlReportID)
        for (i, b) in report.prefix(64).enumerated() { buf[1 + i] = b }
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, Self.controlReportID,
                                    buf, buf.count) == kIOReturnSuccess
    }

    /// Poll for new rumble data; calls onRumble when a fresh report arrived.
    func pollRumble() {
        guard let device else { return }
        var buf = [UInt8](repeating: 0, count: 80)
        var length = buf.count
        let kr = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, Self.controlReportID,
                                      &buf, &length)
        guard kr == kIOReturnSuccess, length >= 10 else { return }
        let rumbleLength = Int(buf[1])
        var seq: UInt64 = 0
        for i in 0..<8 { seq |= UInt64(buf[2 + i]) << (8 * i) }
        guard seq != lastRumbleSeq, rumbleLength > 0, 10 + rumbleLength <= length else { return }
        lastRumbleSeq = seq
        onRumble?(Array(buf[10..<(10 + rumbleLength)]))
    }

    func disconnect() {
        if let device { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        if let manager { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        device = nil
        manager = nil
    }
}
