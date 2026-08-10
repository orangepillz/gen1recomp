import Foundation
import IOKit.hid

/// Reads input reports from the (already enabled) controller via IOHIDManager
/// and prints a live decoded view — or a raw hex diff view for protocol work.
final class HIDMonitor {
    private let manager: IOHIDManager
    private var reportBuffer = [UInt8](repeating: 0, count: 512)
    private var lastRaw: [UInt8] = []
    private let rawMode: Bool

    init(rawMode: Bool) {
        self.rawMode = rawMode
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    /// Returns true if a matching HID device is currently present.
    /// (Present ≠ enabled: the HID interface enumerates even before the init
    /// handshake — it just stays silent.)
    static func devicePresent() -> Bool {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, Self.matchingDicts as CFArray)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        return !(devices?.isEmpty ?? true)
    }

    /// Returns true if the controller is actually streaming input reports —
    /// the real test of whether the init handshake worked.
    static func receivesReports(timeout: TimeInterval) -> Bool {
        final class Flag { var gotReport = false }
        let flag = Flag()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatchingMultiple(manager, Self.matchingDicts as CFArray)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return false
        }

        var buffer = [UInt8](repeating: 0, count: 512)
        let callback: IOHIDReportCallback = { context, _, _, _, _, _, _ in
            let flag = Unmanaged<Flag>.fromOpaque(context!).takeUnretainedValue()
            flag.gotReport = true
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        let flagPtr = Unmanaged.passUnretained(flag).toOpaque()
        for device in (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? [] {
            buffer.withUnsafeMutableBufferPointer { buf in
                IOHIDDeviceRegisterInputReportCallback(device, buf.baseAddress!, buf.count, callback, flagPtr)
            }
        }
        CFRunLoopRunInMode(.defaultMode, timeout, false)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        return flag.gotReport
    }

    static var matchingDicts: [[String: Int]] {
        ProCon2.ProductID.allCases.map {
            [kIOHIDVendorIDKey: ProCon2.vendorID, kIOHIDProductIDKey: $0.rawValue]
        }
    }

    func run() {
        IOHIDManagerSetDeviceMatchingMultiple(manager, Self.matchingDicts as CFArray)

        let deviceMatched: IOHIDDeviceCallback = { context, _, _, device in
            let monitor = Unmanaged<HIDMonitor>.fromOpaque(context!).takeUnretainedValue()
            monitor.attach(device: device)
        }

        let this = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceMatched, this)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)

        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        guard result == kIOReturnSuccess else {
            fail("IOHIDManagerOpen failed (0x\(String(UInt32(bitPattern: Int32(result)), radix: 16))).")
        }

        log("Waiting for controller input (Ctrl-C to stop)...")
        CFRunLoopRun()
    }

    private func attach(device: IOHIDDevice) {
        let product = IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String ?? "controller"
        log("Reading from: \(product)")

        let inputCallback: IOHIDReportCallback = { context, _, _, _, reportID, report, reportLength in
            let monitor = Unmanaged<HIDMonitor>.fromOpaque(context!).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
            monitor.handle(reportID: reportID, payload: bytes)
        }

        let this = Unmanaged.passUnretained(self).toOpaque()
        reportBuffer.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceRegisterInputReportCallback(device, buf.baseAddress!, buf.count, inputCallback, this)
        }
    }

    private func handle(reportID: UInt32, payload: [UInt8]) {
        if rawMode {
            printRawDiff(reportID: reportID, payload: payload)
        } else if let report = InputReport.parse(payload: Array(payload.dropFirst())) {
            if calibration == nil {
                centerSamples.append(report)
                if centerSamples.count == 1 {
                    print("Calibrating stick centers — hands off the sticks for a second...")
                }
                if centerSamples.count >= 60 {
                    calibration = StickCalibration(idleSamples: centerSamples)
                    print("Calibrated. Live input:")
                }
                return
            }
            print("\r\u{1B}[K\(calibration!.summaryLine(for: report))", terminator: "")
            fflush(stdout)
        }
    }

    private var centerSamples: [InputReport] = []
    private var calibration: StickCalibration?

    /// Hex view that highlights bytes which changed since the last report —
    /// the fastest way to find where a button lives in the report.
    private func printRawDiff(reportID: UInt32, payload: [UInt8]) {
        guard payload != lastRaw else { return }
        let shown = min(payload.count, 32)
        var line = "id=\(String(format: "%02X", reportID)) "
        for i in 0..<shown {
            let hex = String(format: "%02X", payload[i])
            let changed = i < lastRaw.count && lastRaw[i] != payload[i]
            line += changed ? "\u{1B}[31;1m\(hex)\u{1B}[0m " : "\(hex) "
        }
        lastRaw = payload
        print(line)
    }
}
