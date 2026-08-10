import Foundation

/// Center-offset + deadzone processing, the same idea the Switch firmware and
/// Steam/SDL apply before a game ever sees stick values. Raw 12-bit readings
/// rest slightly off 2048 and jitter by a few counts — that is sensor noise,
/// not drift.
struct StickCalibration {
    let center: (lx: Double, ly: Double, rx: Double, ry: Double)

    /// Fraction of full deflection ignored around center.
    static let deadzone = 0.10
    /// Approximate raw counts from center to full deflection.
    static let range = 1650.0

    init(idleSamples: [InputReport]) {
        let n = Double(idleSamples.count)
        center = (
            lx: idleSamples.map { Double($0.leftStick.x) }.reduce(0, +) / n,
            ly: idleSamples.map { Double($0.leftStick.y) }.reduce(0, +) / n,
            rx: idleSamples.map { Double($0.rightStick.x) }.reduce(0, +) / n,
            ry: idleSamples.map { Double($0.rightStick.y) }.reduce(0, +) / n
        )
    }

    private func normalize(_ raw: Int, center: Double) -> Double {
        let v = (Double(raw) - center) / Self.range
        let clamped = max(-1.0, min(1.0, v))
        if abs(clamped) < Self.deadzone { return 0 }
        // Rescale so the edge of the deadzone is 0 and full tilt is ±1.
        let sign = clamped < 0 ? -1.0 : 1.0
        return sign * (abs(clamped) - Self.deadzone) / (1 - Self.deadzone)
    }

    func summaryLine(for report: InputReport) -> String {
        let lx = normalize(report.leftStick.x, center: center.lx)
        let ly = normalize(report.leftStick.y, center: center.ly)
        let rx = normalize(report.rightStick.x, center: center.rx)
        let ry = normalize(report.rightStick.y, center: center.ry)
        let names = report.buttons.pressedNames
        let buttonText = names.isEmpty ? "—" : names.joined(separator: " ")
        return String(format: "L(%+.2f,%+.2f) R(%+.2f,%+.2f)  %@", lx, ly, rx, ry, buttonText)
    }
}
