import Foundation
import IOKit
import IOKit.usb

/// Watches for a Switch 2 controller being plugged in over USB and runs the
/// init sequence automatically — `procon2 daemon` gives plug-and-play.
final class DeviceWatcher {
    private let notifyPort = IONotificationPortCreate(kIOMainPortDefault)
    private var iterators: [io_iterator_t] = []

    func run() {
        guard let notifyPort else { fail("Could not create IOKit notification port.") }
        IONotificationPortSetDispatchQueue(notifyPort, DispatchQueue.main)

        for pid in ProCon2.ProductID.allCases {
            let matching = IOServiceMatching("IOUSBHostDevice")! as NSMutableDictionary
            matching["IOPropertyMatch"] = [
                "idVendor": ProCon2.vendorID,
                "idProduct": pid.rawValue,
            ]

            var iterator: io_iterator_t = 0
            let this = Unmanaged.passUnretained(self).toOpaque()
            let callback: IOServiceMatchingCallback = { context, iterator in
                let watcher = Unmanaged<DeviceWatcher>.fromOpaque(context!).takeUnretainedValue()
                watcher.devicesArrived(iterator: iterator)
            }
            let kr = IOServiceAddMatchingNotification(
                notifyPort, kIOFirstMatchNotification, matching, callback, this, &iterator)
            if kr == KERN_SUCCESS {
                iterators.append(iterator)
                // Drain the iterator to arm the notification; this also
                // handles a controller that is already plugged in.
                devicesArrived(iterator: iterator)
            }
        }

        log("Watching for Switch 2 controllers on USB (Ctrl-C to stop)...")
        dispatchMain()
    }

    private func devicesArrived(iterator: io_iterator_t) {
        var found = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            found = true
            IOObjectRelease(service)
        }
        guard found else { return }

        // Give the OS a moment to finish enumerating interfaces.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            do {
                let pid = try USBEnabler().enable()
                log("\(pid.name) enabled — it is now visible to Steam and other apps.")
            } catch {
                log("Auto-enable failed: \(error)")
            }
        }
    }
}
