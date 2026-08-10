import Foundation

// Line-buffer stdout even when redirected to a file (launchd log).
setvbuf(stdout, nil, _IOLBF, 0)

func log(_ message: String) {
    print(message)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: " + message + "\n").utf8))
    exit(1)
}

let usage = """
procon2 — Nintendo Switch 2 Pro Controller support for macOS

USAGE: procon2 <command> [options]

COMMANDS:
  enable            Send the init handshake to a USB-connected controller
                    so it starts reporting input (visible to Steam etc.)
  monitor           Live decoded view of controller input
                    --raw   hex view highlighting changed bytes
  learn             Interactive wizard: press each button once to record
                    the true USB report layout (writes procon2-mapping.json)
  daemon            Keep running; auto-enable whenever a controller is
                    plugged in over USB
  rumble [secs]     Play a haptic test pattern on the controller
  ble               Connect wirelessly (Bluetooth LE) and show live input
                    --raw   hex view of BLE notifications
  game              Stream Bluetooth input directly to gen1recomp
  bridge            Wireless play: BLE controller → virtual gamepad (needs
                    the VirtualProCon2 driver extension activated)
  steam             Launch Steam with the ProCon 2 button mapping
  status            Show whether a controller is connected / enabled
  help              Show this help

TYPICAL FLOW:
  1. Plug the controller in via USB-C
  2. procon2 enable
  3. procon2 monitor        (verify input works)
  4. procon2 steam          (play)
"""

let arguments = Array(CommandLine.arguments.dropFirst())
let command = arguments.first ?? "help"

switch command {
case "enable":
    let verbose = arguments.contains("--verbose") || arguments.contains("-v")
    do {
        let pid = try USBEnabler().enable(verbose: verbose)
        log("Verifying that input reports are flowing...")
        if HIDMonitor.receivesReports(timeout: 3.0) {
            log("✓ \(pid.name) is enabled and reporting input.")
            log("  Run `procon2 monitor` to see live input, or `procon2 steam` to play.")
        } else {
            log("Init sequence sent, but no input reports arrived within 3s.")
            log("Try unplugging/replugging the controller, then run `procon2 enable` again.")
            exit(2)
        }
    } catch {
        fail("\(error)")
    }

case "monitor":
    let raw = arguments.contains("--raw")
    if !HIDMonitor.devicePresent() {
        log("No enabled controller found — running `enable` first...")
        do { _ = try USBEnabler().enable() } catch { fail("\(error)") }
        Thread.sleep(forTimeInterval: 1.0)
    }
    HIDMonitor(rawMode: raw).run()

case "bridge":
    var ledBits: UInt8 = 0x01 // player 1
    if let flagIndex = arguments.firstIndex(of: "--led"), flagIndex + 1 < arguments.count,
       let value = UInt8(arguments[flagIndex + 1], radix: 16) {
        ledBits = value
    }
    Bridge.run(ledBits: ledBits)

case "game":
    GameBridge.run()

case "ble":
    let rawMode = arguments.contains("--raw")
    let ble = BLEController()
    var calibration: StickCalibration?
    var samples: [InputReport] = []
    var lastRaw: [UInt8] = []
    ble.start { data in
        if rawMode {
            if data != lastRaw {
                let shown = data.prefix(20).map { String(format: "%02X", $0) }.joined(separator: " ")
                print("[\(data.count)B] \(shown)")
                lastRaw = data
            }
            return
        }
        guard let report = BLEController.translate(bleData: data) else { return }
        if calibration == nil {
            samples.append(report)
            if samples.count == 1 { print("Calibrating stick centers — hands off the sticks...") }
            if samples.count >= 60 {
                calibration = StickCalibration(idleSamples: samples)
                print("Calibrated. Live wireless input:")
            }
            return
        }
        print("\r\u{1B}[K\(calibration!.summaryLine(for: report))", terminator: "")
        fflush(stdout)
    }
    CFRunLoopRun()

case "ledtest":
    // Guided experiment: try candidate LED-command framings over the BLE
    // command channel while listening on the response characteristic.
    // Candidates derive from the console's real USB traffic (HHL capture):
    // LED = cmd 0x09 sub 0x07, marker 0x91; finish-pairing = 0x03 sub 0x0C.
    // BLE SET_LED per BlueRetro sw2.h: [cmd=0x09, type=0x91(REQ), int=0x01(BLE),
    // sub=0x07, 00, len=0x08, 00, 00, value, 00×7] to the 649D4AC9 channel.
    func setLED(_ value: UInt8) -> [UInt8] {
        var cmd = [UInt8](repeating: 0, count: 16)
        cmd[0] = 0x09; cmd[1] = 0x91; cmd[2] = 0x01; cmd[3] = 0x07; cmd[5] = 0x08; cmd[8] = value
        return cmd
    }
    let candidates: [(String, [UInt8])] = [
        ("SET_LED value 0x01 — expect leftmost only", setLED(0x01)),
        ("SET_LED value 0x02 — expect 2nd only", setLED(0x02)),
        ("SET_LED value 0x04 — expect 3rd only", setLED(0x04)),
        ("SET_LED value 0x08 — expect 4th only", setLED(0x08)),
        ("SET_LED value 0x0F — expect ALL FOUR", setLED(0x0F)),
        ("SET_LED value 0x01 — back to leftmost", setLED(0x01)),
    ]
    let ble = BLEController()
    var reportCount = 0
    ble.onCommandResponse = { channel, data in
        let hex = data.prefix(16).map { String(format: "%02X", $0) }.joined(separator: " ")
        log("  ↩ [\(channel)] \(hex)")
    }
    ble.start(onReady: {
        log("Starting LED cycle — values loop every 2s until stopped.")
        var index = 0
        let timer = Timer(timeInterval: 2.0, repeats: true) { _ in
            let candidate = candidates[index % candidates.count]
            log("→ \(candidate.0)  (inputs so far: \(reportCount))")
            ble.send(candidate.1)
            index += 1
        }
        RunLoop.current.add(timer, forMode: .default)
    }, onReport: { _ in reportCount += 1 })
    CFRunLoopRun()

case "learn":
    if !HIDMonitor.devicePresent() {
        log("No enabled controller found — running `enable` first...")
        do { _ = try USBEnabler().enable() } catch { fail("\(error)") }
        Thread.sleep(forTimeInterval: 1.0)
    }
    LearnWizard(wide: arguments.contains("--wide")).run()

case "daemon":
    DeviceWatcher().run()

case "rumble":
    let seconds = arguments.compactMap { Double($0) }.first ?? 1.5
    Rumble.test(seconds: seconds)

case "steam":
    SteamLauncher.launch()

case "status":
    if let found = USBEnabler().findDevice() {
        log("USB: \(found.productID.name) connected (vendor interface visible).")
    } else {
        log("USB: no Switch 2 controller found.")
    }
    if !HIDMonitor.devicePresent() {
        log("HID: no controller HID device present.")
    } else if HIDMonitor.receivesReports(timeout: 1.5) {
        log("HID: controller is enabled and streaming input ✓")
    } else {
        log("HID: device present but silent — run `procon2 enable`.")
    }

case "help", "--help", "-h":
    print(usage)

default:
    print(usage)
    fail("unknown command: \(command)")
}
