import Foundation
import os

/// Drives the fans from the hottest CPU/GPU die sensor. Runs in the root helper, once a second.
///
/// Safety: the fans go back to macOS automatic control whenever the mode is `auto`, a sensor or
/// write fails, Quiet lets the dies reach `quietCutoff`, the helper stops, and at helper startup
/// (so a crash never leaves them pinned at a fixed speed: launchd restarts the helper).
final class FanController {
    private struct Fan {
        let index: Int
        let minimum: Float
        let maximum: Float
        var target: Float?
    }

    /// Quiet hands the fans back to macOS at this die temperature...
    static let quietCutoff: Float = 105
    /// ...and takes them again only after this long and below `quietResume`.
    static let quietHold: Duration = .seconds(60)
    static let quietResume: Float = 95
    /// Cool leaves the fans to macOS while its thermal state is nominal, and hands them back only after
    /// it has stayed nominal this long, so the fans don't flip between curves at the boundary.
    static let coolRelease: Duration = .seconds(30)
    /// Speeds change at most this often, from the average temperature over the interval, so the fans
    /// don't audibly hunt. Safety checks still run every second.
    static let adjustInterval: Duration = .seconds(10)
    /// Smaller changes than this are skipped.
    static let deadband: Float = 150
    /// Each adjustment slows a fan by at most this many RPM, so short load spikes don't pulse them.
    static let rampDown: Float = 500

    private let smc = SMC()
    private let file: URL
    private let log = Logger(subsystem: label, category: "fans")
    private var fans: [Fan] = []
    private var sensors: [String] = []
    private(set) var mode: FanMode = .auto
    private var manual = false
    private var hottest: Float?
    private var recent: [Float] = []
    private var nextAdjust: ContinuousClock.Instant?
    private var quietPausedUntil: ContinuousClock.Instant?
    private var coolActiveUntil: ContinuousClock.Instant?
    private var note: String?

    var supported: Bool { !fans.isEmpty && !sensors.isEmpty }

    init(directory: URL) {
        file = directory.appendingPathComponent("fan-mode")
        // Apple silicon publishes a per-fan ui8 mode key (FnMd) and a float target (FnTg).
        let count = Int(smc.uint8("FNum") ?? 0)
        for index in 0..<min(count, 4) {
            guard smc.has("F\(index)md", type: "ui8 "), smc.has("F\(index)Tg", type: "flt "),
                  let minimum = smc.float("F\(index)Mn"), let maximum = smc.float("F\(index)Mx"),
                  minimum > 0, maximum > minimum else { continue }
            fans.append(Fan(index: index, minimum: minimum, maximum: maximum))
        }
        guard !fans.isEmpty else { return }
        // CPU (Tp) and GPU (Tg) die sensors.
        sensors = smc.allKeys().filter { ($0.hasPrefix("Tp") || $0.hasPrefix("Tg")) && smc.has($0, type: "flt ") }
        guard supported else { return }
        release(force: true)
        if let saved = try? String(contentsOf: file, encoding: .utf8),
           let mode = FanMode(rawValue: saved.trimmingCharacters(in: .whitespacesAndNewlines)) {
            self.mode = mode
        }
        tick()
    }

    func setMode(_ mode: FanMode) throws {
        guard supported else { throw LidStatsError("This Mac’s fans can’t be controlled.") }
        try Data(mode.rawValue.utf8).write(to: file, options: .atomic)
        self.mode = mode
        quietPausedUntil = nil
        coolActiveUntil = nil
        nextAdjust = nil
        log.notice("Fan mode set to \(mode.rawValue, privacy: .public)")
        tick()
    }

    func tick() {
        guard supported else { return }
        hottest = readHottest()
        if let hottest {
            recent.append(hottest)
            if recent.count > 10 { recent.removeFirst(recent.count - 10) }
        }
        guard mode != .auto else {
            note = nil
            release()
            return
        }
        guard let hottest else {
            note = "Temperature unavailable · macOS is controlling the fans"
            release()
            return
        }
        if mode == .cool {
            if ProcessInfo.processInfo.thermalState != .nominal {
                coolActiveUntil = .now.advanced(by: Self.coolRelease)
            }
            guard let until = coolActiveUntil, ContinuousClock.now < until else {
                coolActiveUntil = nil
                note = "Normal heat · macOS is controlling the fans"
                release()
                return
            }
        }
        if mode == .quiet {
            if hottest >= Self.quietCutoff {
                quietPausedUntil = .now.advanced(by: Self.quietHold)
            }
            if let until = quietPausedUntil {
                if ContinuousClock.now < until || hottest >= Self.quietResume {
                    note = "Running hot · macOS is controlling the fans"
                    release()
                    return
                }
                quietPausedUntil = nil
            }
        }
        note = nil
        let now = ContinuousClock.now
        // Re-assert manual mode if macOS took a fan back on its own (after wake, for example).
        if manual && fans.contains(where: { smc.uint8("F\($0.index)md") != 1 }) { manual = false }
        let adjusting = !manual || nextAdjust.map { now >= $0 } ?? true
        guard adjusting else { return }
        nextAdjust = now.advanced(by: Self.adjustInterval)
        let average = recent.isEmpty ? hottest : recent.reduce(0, +) / Float(recent.count)
        let share = Self.share(mode: mode, temperature: average)
        for position in fans.indices {
            let fan = fans[position]
            var target = fan.minimum + (fan.maximum - fan.minimum) * share
            if let previous = fan.target {
                if target < previous { target = max(target, previous - Self.rampDown) }
                // Keep the current speed for small changes, but always reach the ends of the range.
                if abs(target - previous) < Self.deadband && target > fan.minimum && target < fan.maximum {
                    target = previous
                }
            }
            target = min(fan.maximum, max(fan.minimum, target)).rounded()
            if !manual || fan.target != target {
                guard (manual || smc.write("F\(fan.index)md", uint8: 1)),
                      smc.write("F\(fan.index)Tg", float: target) else {
                    log.error("Fan \(fan.index) write failed; returning control to macOS.")
                    note = "Couldn’t set the fan speed · macOS is controlling the fans"
                    release(force: true)
                    return
                }
            }
            fans[position].target = target
        }
        manual = true
    }

    /// Hands every fan back to macOS automatic control. Unless forced, writes only to fans the SMC reports
    /// as still in manual mode, so the hardware state, not our bookkeeping, decides.
    func release(force: Bool = false) {
        for position in fans.indices {
            let key = "F\(fans[position].index)md"
            if force || smc.uint8(key) != 0 { smc.write(key, uint8: 0) }
            fans[position].target = nil
        }
        manual = false
        nextAdjust = nil
    }

    var status: (mode: FanMode, fans: [FanStatus], hottest: Double?, note: String?)? {
        guard supported else { return nil }
        let readings = fans.map { fan in
            FanStatus(rpm: Int((smc.float("F\(fan.index)Ac") ?? 0).rounded()),
                      minimum: Int(fan.minimum), maximum: Int(fan.maximum))
        }
        return (mode, readings, hottest.map(Double.init), note)
    }

    /// Fraction of each fan's range, from minimum (0) to maximum (1), for a die temperature.
    static func share(mode: FanMode, temperature: Float) -> Float {
        func ramp(from low: Float, to high: Float, top: Float = 1) -> Float {
            min(top, max(0, (temperature - low) / (high - low) * top))
        }
        switch mode {
        case .auto: return 0
        // macOS lets the dies sit near 100 °C under load; Quiet holds the minimum until they pass 95 °C.
        case .quiet: return ramp(from: 95, to: 104, top: 0.6)
        case .cool: return ramp(from: 50, to: 95)
        case .max: return 1
        }
    }

    private func readHottest() -> Float? {
        // Ignore unpopulated or nonsensical sensors.
        sensors.compactMap { smc.float($0) }.filter { (1...130).contains($0) }.max()
    }
}
