import Foundation
import os

// Driven by status requests from the menu bar app. Process I/O never runs on the session timer queue.
final class ChipPower {
    private let queue = DispatchQueue(label: "com.lidshift.chip-power", qos: .utility)
    private let log = Logger(subsystem: label, category: "chip-power")
    private var sampling = false
    private var lastAttempt: ContinuousClock.Instant?
    private var sample: (watts: Double, time: ContinuousClock.Instant)?

    func latestAndRefresh() -> (watts: Double, age: Int)? {
        dispatchPrecondition(condition: .onQueue(.main))
        let now = ContinuousClock.now
        if !sampling, lastAttempt.map({ $0.duration(to: now) >= .seconds(2) }) ?? true {
            lastAttempt = now
            sampling = true
            queue.async {
                let result = Result { try Self.measure() }
                DispatchQueue.main.async {
                    self.sampling = false
                    switch result {
                    case .success(let watts):
                        self.sample = (watts, .now)
                    case .failure(let error):
                        self.log.debug("Chip power sample failed: \(error.localizedDescription, privacy: .private)")
                    }
                }
            }
        }
        guard let sample else { return nil }
        let age = sample.time.duration(to: now)
        guard age < .seconds(15) else { return nil }
        return (sample.watts, Int(age.components.seconds))
    }

    private static func measure() throws -> Double {
        let executable = URL(fileURLWithPath: "/usr/bin/powermetrics")
        let arguments = ["--samplers", "cpu_power,gpu_power,ane_power", "-i", "500", "-n", "1"]
        let output = try MacPower.runPowerCommand(executable: executable, arguments: arguments, timeout: .seconds(5))
        guard let watts = parse(output) else {
            throw LidStatsError("powermetrics did not report complete chip power.")
        }
        return watts
    }

    static func parse(_ output: String) -> Double? {
        var rails: [String: Double] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ":", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let name = fields[0].trimmingCharacters(in: .whitespaces)
            let reading = fields[1].split(whereSeparator: \.isWhitespace)
            guard reading.count >= 2, let value = Double(reading[0]), value.isFinite, value >= 0 else { continue }
            let watts: Double
            switch reading[1] {
            case "mW": watts = value / 1_000
            case "W": watts = value
            default: continue
            }
            if name == "Combined Power" || name.hasPrefix("Combined Power (CPU + GPU + ANE)") { return watts }
            if ["CPU Power", "GPU Power", "ANE Power"].contains(name) { rails[name] = watts }
        }
        guard let cpu = rails["CPU Power"], let gpu = rails["GPU Power"], let ane = rails["ANE Power"] else { return nil }
        let total = cpu + gpu + ane
        return total.isFinite ? total : nil
    }
}
