import Foundation
import IOKit.hid

/// HD rumble over USB, following HandHeldLegend's procon2tool:
/// output report ID 0x02, data[0] = 0x50|counter, data[1..5] = one 5-byte
/// encoded haptic frame for the left actuator, mirrored at data[16..21] for
/// the right — streamed every 4ms. All-zero frames stop the motors.
final class Rumble {
    private var counter: UInt8 = 0
    private var device: IOHIDDevice?
    private var manager: IOHIDManager?

    func open() -> Bool {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, HIDMonitor.matchingDicts as CFArray)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let device = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>)?.first,
              IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            return false
        }
        self.manager = manager
        self.device = device
        return true
    }

    func close() {
        if let device { IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        if let manager { IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone)) }
        device = nil
        manager = nil
    }

    /// Send one haptic frame to both actuators.
    /// Note: on macOS the SetReport buffer must INCLUDE the report-ID byte
    /// for numbered reports (same convention as hidapi/Chrome) — omitting it
    /// makes the firmware silently drop the report.
    @discardableResult
    func sendFrame(_ frame: [UInt8]) -> Bool {
        guard let device else { return false }
        var data = [UInt8](repeating: 0, count: 64)
        data[0] = 0x02 // report ID
        data[1] = 0x50 | (counter & 0x0F)
        data[17] = data[1]
        for (i, byte) in frame.prefix(5).enumerated() {
            data[2 + i] = byte
            data[18 + i] = byte
        }
        counter = (counter + 1) & 0x0F
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 2, data, data.count) == kIOReturnSuccess
    }

    /// The init sequence's haptics-enable command — re-sent before playing in
    /// case another app reset the controller state since enable.
    static let enableHaptics: [UInt8] = [0x03, 0x91, 0x00, 0x0A, 0x00, 0x04, 0x00, 0x00, 0x09, 0x00, 0x00, 0x00]

    /// Play the procon2tool test pattern, looping until `seconds` elapse.
    static func test(seconds: Double) {
        if (try? USBEnabler().sendRawCommand(enableHaptics)) == true {
            log("Haptics re-armed via vendor pipe.")
        }

        let rumble = Rumble()
        guard rumble.open() else {
            fail("Could not open the controller HID device. Is it enabled? (procon2 enable)")
        }
        defer { rumble.close() }

        log("Playing haptic test pattern for \(seconds)s...")
        let deadline = Date().addingTimeInterval(seconds)
        var index = 0
        var sent = 0
        var failed = 0
        while Date() < deadline {
            if rumble.sendFrame(HapticPattern.test[index % HapticPattern.test.count]) {
                sent += 1
            } else {
                failed += 1
            }
            index += 1
            Thread.sleep(forTimeInterval: 0.004)
        }
        rumble.sendFrame([0, 0, 0, 0, 0]) // stop
        log("Done — \(sent) frames sent" + (failed > 0 ? ", \(failed) FAILED" : "") + ".")
    }
}
