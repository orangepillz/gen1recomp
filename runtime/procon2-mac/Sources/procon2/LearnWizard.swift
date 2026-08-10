import Foundation
import IOKit.hid

/// Interactive mapping wizard: prompts for each physical button, watches the
/// input reports for the bit that flips, and writes the discovered layout to
/// procon2-mapping.json. This is how we ground-truth the USB report format.
final class LearnWizard {

    static let buttonNames = [
        "A", "B", "X", "Y",
        "DPad-Up", "DPad-Down", "DPad-Left", "DPad-Right",
        "L", "R", "ZL", "ZR",
        "Minus (−)", "Plus (+)",
        "LStick-Click", "RStick-Click",
        "Home", "Capture", "C",
        "GL (back paddle left)", "GR (back paddle right)",
    ]

    private enum Phase {
        case baseline
        case waitPress(buttonIndex: Int)
        case waitRelease(buttonIndex: Int)
        case done
    }

    private struct Finding {
        let button: String
        let changes: [(byte: Int, mask: UInt8)] // payload byte index + XOR mask
    }

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var reportBuffer = [UInt8](repeating: 0, count: 512)

    /// Buttons live in the head of the report; the tail is IMU (gyro/accel)
    /// data that drifts slowly and would poison detection. `--wide` lifts the
    /// restriction for protocol discovery.
    private let scanLimit: Int

    init(wide: Bool = false) {
        scanLimit = wide ? Int.max : 15
    }

    private var phase = Phase.baseline
    private var baselineReports: [[UInt8]] = []
    private var baseline: [UInt8] = []
    private var stableBytes: Set<Int> = []
    private var pendingDiff: [(byte: Int, mask: UInt8)] = []
    private var pendingDiffStreak = 0
    private var releaseStreak = 0
    private var findings: [Finding] = []
    private var promptDeadline = Date.distantFuture

    func run() {
        IOHIDManagerSetDeviceMatchingMultiple(manager, HIDMonitor.matchingDicts as CFArray)

        let deviceMatched: IOHIDDeviceCallback = { context, _, _, device in
            let wizard = Unmanaged<LearnWizard>.fromOpaque(context!).takeUnretainedValue()
            wizard.attach(device: device)
        }
        let this = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, deviceMatched, this)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
        guard IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            fail("IOHIDManagerOpen failed — is the controller enabled? (procon2 enable)")
        }

        print("""

        ── Button mapping wizard ─────────────────────────────
        Keep your hands OFF the buttons and sticks for a
        moment while I record the idle baseline...
        """)
        CFRunLoopRun()
    }

    private func attach(device: IOHIDDevice) {
        let callback: IOHIDReportCallback = { context, _, _, _, _, report, reportLength in
            let wizard = Unmanaged<LearnWizard>.fromOpaque(context!).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength)).dropFirst()
            wizard.handle(payload: Array(bytes))
        }
        let this = Unmanaged.passUnretained(self).toOpaque()
        reportBuffer.withUnsafeMutableBufferPointer { buf in
            IOHIDDeviceRegisterInputReportCallback(device, buf.baseAddress!, buf.count, callback, this)
        }
    }

    private func handle(payload: [UInt8]) {
        switch phase {
        case .baseline:
            baselineReports.append(payload)
            if baselineReports.count >= 180 { // ~3s
                computeBaseline()
                phase = .waitPress(buttonIndex: 0)
                prompt(0)
            }

        case .waitPress(let idx):
            if Date() > promptDeadline {
                print("   … no signal, skipping (this button may not report over USB)")
                findings.append(Finding(button: Self.buttonNames[idx], changes: []))
                advance(from: idx)
                return
            }
            let diff = diffAgainstBaseline(payload)
            if !diff.isEmpty, sameDiff(diff, pendingDiff) {
                pendingDiffStreak += 1
                if pendingDiffStreak >= 12 { // held steady ≈ 200ms
                    let desc = diff.map { "byte \($0.byte) mask 0x" + String(format: "%02X", $0.mask) }
                        .joined(separator: ", ")
                    print("   ✓ \(desc) — release it")
                    findings.append(Finding(button: Self.buttonNames[idx], changes: diff))
                    saveResults()
                    phase = .waitRelease(buttonIndex: idx)
                    releaseStreak = 0
                }
            } else {
                pendingDiff = diff
                pendingDiffStreak = diff.isEmpty ? 0 : 1
            }

        case .waitRelease(let idx):
            // Only the bits recorded for THIS button must clear — residual
            // jitter elsewhere must not block progress.
            let recorded = findings.last?.changes ?? []
            let released = recorded.allSatisfy { change in
                change.byte < payload.count && payload[change.byte] & change.mask == baseline[change.byte] & change.mask
            }
            if released {
                releaseStreak += 1
                if releaseStreak >= 5 { advance(from: idx) }
            } else {
                releaseStreak = 0
            }

        case .done:
            break
        }
    }

    private func advance(from idx: Int) {
        let next = idx + 1
        if next < Self.buttonNames.count {
            phase = .waitPress(buttonIndex: next)
            pendingDiff = []
            pendingDiffStreak = 0
            prompt(next)
        } else {
            phase = .done
            finish()
        }
    }

    private func prompt(_ idx: Int) {
        promptDeadline = Date().addingTimeInterval(15)
        print("\n[\(idx + 1)/\(Self.buttonNames.count)] Press and hold: \(Self.buttonNames[idx])")
    }

    /// Bytes whose value never changed during baseline are 'stable' — anything
    /// else (counter, timer, sticks, IMU) is excluded from button detection.
    private func computeBaseline() {
        let length = min(baselineReports.map(\.count).min() ?? 0, scanLimit)
        baseline = Array(baselineReports[0].prefix(length))
        stableBytes = []
        for i in 0..<length {
            if baselineReports.allSatisfy({ $0[i] == baseline[i] }) {
                stableBytes.insert(i)
            }
        }
        // Stick position bytes: clicking a stick also tilts it, which would
        // contaminate the diff and make release detection impossible.
        stableBytes.subtract(5...10)
        print("Baseline recorded (watching \(stableBytes.count) stable bytes). Here we go!")
    }

    private func diffAgainstBaseline(_ payload: [UInt8]) -> [(byte: Int, mask: UInt8)] {
        var result: [(byte: Int, mask: UInt8)] = []
        for i in stableBytes.sorted() where i < payload.count {
            let xor = payload[i] ^ baseline[i]
            if xor != 0 { result.append((i, xor)) }
        }
        return result
    }

    private func sameDiff(_ a: [(byte: Int, mask: UInt8)], _ b: [(byte: Int, mask: UInt8)]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.byte == $1.byte && $0.mask == $1.mask }
    }

    private func finish() {
        print("\n── Results ──────────────────────────────────────────")
        for f in findings {
            let desc = f.changes.isEmpty
                ? "(no signal)"
                : f.changes.map { "byte \($0.byte) bit \($0.mask.trailingZeroBitCount)" }.joined(separator: " + ")
            print("  \(f.button.padding(toLength: 24, withPad: " ", startingAt: 0)) \(desc)")
        }
        print("\nSaved to \(Self.outPath)")
        exit(0)
    }

    static let outPath = FileManager.default.currentDirectoryPath + "/procon2-mapping.json"

    /// Written after every finding so an interrupted run loses nothing.
    private func saveResults() {
        var json: [String: [[String: Int]]] = [:]
        for f in findings {
            json[f.button] = f.changes.map { ["byte": $0.byte, "mask": Int($0.mask)] }
        }
        if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: Self.outPath))
        }
    }
}
