import AppKit
import Darwin
import IOKit

final class MenuStats {
    private struct Traffic {
        var inbound: UInt64 = 0
        var outbound: UInt64 = 0
    }

    private var previousCPU: [UInt32]?
    private var previousTraffic: (time: TimeInterval, interfaces: [UInt16: Traffic])?
    private(set) var cpu: Int?
    private var upload: Double?
    private var download: Double?
    private var power: PowerReading?
    /// The CHG/SYS color state shown in the menu bar. It only switches once a new state has held
    /// for `holdSeconds(for:)`, so readings that hover near a threshold don't flash the color.
    private var displayedBalance: Flow?
    private var pendingBalance: (flow: Flow?, since: TimeInterval)?
    private var hasBalance = false
    /// With the charger connected, input and draw within this many watts count as balanced.
    private static let balancedWatts = 10.0
    private static func holdSeconds(for flow: Flow?) -> TimeInterval { flow == .balanced ? 10 : 5 }
    private var memoryPressure: MemoryPressure?
    private let smc = SMC()

    /// The kernel's memory pressure level, as Activity Monitor's pressure graph reports it.
    enum MemoryPressure: Int32 {
        case normal = 1, warning = 2, critical = 4
    }

    /// Power flow reported by the battery gauge. Watts; battery is positive while charging.
    struct PowerReading {
        var external = false
        var input: Double?
        var load: Double?
        var battery: Double?
        var adapterWatts: Int?
        var charging = false
    }

    /// Which way power is flowing: input above system draw, system draw above input, or the two close together.
    enum Flow: CaseIterable { case charging, balanced, draining }
    /// What the hover panel shows: a title and one row per metric, refreshed on every render.
    private(set) var details: (title: String, rows: [(label: String, value: String)]) = ("LidStats", [])
    private let ringView = ActiveRingView()
    /// What the menu bar image currently shows, so an unchanged reading doesn't redraw it.
    private var drawn: DrawnState?

    private struct DrawnState: Equatable {
        var cpu: Int?
        var upload, download, input, load: String
        var balance: Flow?
        var memoryPressure: MemoryPressure?
        var thermalState: ProcessInfo.ThermalState
        var active, uncertain, dark, highContrast: Bool
        var menuBarHeight: CGFloat
    }

    enum Metric: String, CaseIterable {
        case cpu = "CPU"
        case power = "Power"
        case upload = "Upload"
        case download = "Download"
        case thermal = "Thermal"
        case memory = "Memory"

        var title: String {
            switch self {
            case .power: return "System Power"
            case .memory: return "Memory Pressure"
            default: return rawValue
            }
        }
        var isNetwork: Bool { self == .upload || self == .download }
        var colorKey: String { "menu\(rawValue)Color" }
    }

    private(set) var order: [Metric] = {
        let saved = (UserDefaults.standard.stringArray(forKey: "menuStatOrder") ?? [])
            .compactMap(Metric.init(rawValue:))
        var seen = Set<Metric>()
        return (saved + Metric.allCases).filter { seen.insert($0).inserted }
    }()
    static let defaultHidden: Set<Metric> = []
    private(set) var hidden = UserDefaults.standard.stringArray(forKey: "hiddenMenuStats")
        .map { Set($0.compactMap(Metric.init(rawValue:))) } ?? MenuStats.defaultHidden
    private(set) var stackNetwork = UserDefaults.standard.object(forKey: "stackMenuNetwork") as? Bool ?? true

    enum TextSize: String, CaseIterable {
        case standard, large, extraLarge

        var title: String {
            switch self {
            case .standard: return "Standard"
            case .large: return "Large"
            case .extraLarge: return "Extra Large"
            }
        }
        var hoverFontSize: CGFloat {
            switch self {
            case .standard: return 13
            case .large: return 15
            case .extraLarge: return 17
            }
        }
        var scale: CGFloat {
            switch self {
            case .standard: return 1
            case .large: return 1.4
            case .extraLarge: return 1.8
            }
        }
    }
    static let defaultTextSize = TextSize.large

    /// SF Pro's narrower widths, so larger text takes less menu bar space.
    enum TextWidth: String, CaseIterable {
        case standard, condensed, compressed

        var title: String {
            switch self {
            case .standard: return "Standard"
            case .condensed: return "Condensed"
            case .compressed: return "Compressed"
            }
        }
        var width: NSFont.Width {
            switch self {
            case .standard: return .standard
            case .condensed: return .condensed
            case .compressed: return .compressed
            }
        }
    }
    static let defaultTextWidth = TextWidth.condensed
    private(set) var textWidth = UserDefaults.standard.string(forKey: "menuTextWidth").flatMap(TextWidth.init(rawValue:))
        ?? MenuStats.defaultTextWidth

    /// The system font at a width, with fixed-width digits so values don't jitter as they change.
    private static func font(size: CGFloat, weight: NSFont.Weight, width: NSFont.Width) -> NSFont {
        let key = FontKey(size: size, weight: weight.rawValue, width: width.rawValue)
        if let cached = fonts[key] { return cached }
        let base = NSFont.systemFont(ofSize: size, weight: weight, width: width)
        let digits: [NSFontDescriptor.FeatureKey: Int] = [.typeIdentifier: kNumberSpacingType,
                                                          .selectorIdentifier: kMonospacedNumbersSelector]
        let font = NSFont(descriptor: base.fontDescriptor.addingAttributes([.featureSettings: [digits]]), size: size) ?? base
        fonts[key] = font
        return font
    }
    private struct FontKey: Hashable { let size, weight, width: CGFloat }
    private static var fonts: [FontKey: NSFont] = [:]
    private(set) var textSize = UserDefaults.standard.string(forKey: "menuTextSize").flatMap(TextSize.init(rawValue:))
        ?? MenuStats.defaultTextSize
    /// Plain white (or black) text, with color kept to the CPU bar and thin accent strips.
    private(set) var highContrastText = UserDefaults.standard.bool(forKey: "menuHighContrastText")
    var usesHighContrast: Bool {
        highContrastText || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    }
    private var customColors: [Metric: NSColor] = {
        var colors: [Metric: NSColor] = [:]
        for metric in Metric.allCases {
            guard let data = UserDefaults.standard.data(forKey: metric.colorKey) else { continue }
            colors[metric] = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
        }
        return colors
    }()
    private var customFlowColors: [Flow: NSColor] = {
        var colors: [Flow: NSColor] = [:]
        for flow in Flow.allCases {
            guard let data = UserDefaults.standard.data(forKey: MenuStats.colorKey(for: flow)) else { continue }
            colors[flow] = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
        }
        return colors
    }()

    private static func colorKey(for flow: Flow) -> String {
        switch flow {
        case .charging: return "menuPowerChargingColor"
        case .balanced: return "menuPowerBalancedColor"
        case .draining: return "menuPowerDrainingColor"
        }
    }

    func save(order: [Metric], hidden: Set<Metric>, colors: [Metric: NSColor], flowColors: [Flow: NSColor],
              stackNetwork: Bool, textSize: TextSize, textWidth: TextWidth, highContrastText: Bool) {
        drawn = nil
        self.textSize = textSize
        self.textWidth = textWidth
        UserDefaults.standard.set(textWidth.rawValue, forKey: "menuTextWidth")
        self.highContrastText = highContrastText
        UserDefaults.standard.set(textSize.rawValue, forKey: "menuTextSize")
        UserDefaults.standard.set(highContrastText, forKey: "menuHighContrastText")
        self.order = order
        self.hidden = hidden
        self.stackNetwork = stackNetwork
        UserDefaults.standard.set(stackNetwork, forKey: "stackMenuNetwork")
        self.customColors = colors.mapValues { $0.withAlphaComponent(1) }
        UserDefaults.standard.set(order.map(\.rawValue), forKey: "menuStatOrder")
        UserDefaults.standard.set(hidden.map(\.rawValue), forKey: "hiddenMenuStats")
        for metric in Metric.allCases {
            let data = customColors[metric].flatMap {
                try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true)
            }
            UserDefaults.standard.set(data, forKey: metric.colorKey)
        }
        customFlowColors = flowColors.mapValues { $0.withAlphaComponent(1) }
        for flow in Flow.allCases {
            let data = customFlowColors[flow].flatMap {
                try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true)
            }
            UserDefaults.standard.set(data, forKey: Self.colorKey(for: flow))
        }
    }

    func color(for flow: Flow, dark: Bool) -> NSColor {
        if let color = customFlowColors[flow] { return color }
        switch flow {
        case .charging: return NSColor(srgbRed: dark ? 0.35 : 0, green: dark ? 0.95 : 0.45, blue: dark ? 0.45 : 0.1, alpha: 1)
        // In dark mode this sits midway between the upload amber beside it and the draining red.
        case .balanced: return NSColor(srgbRed: dark ? 1 : 0.7, green: dark ? 0.5 : 0.35, blue: 0, alpha: 1)
        case .draining: return NSColor(srgbRed: dark ? 1 : 0.72, green: dark ? 0.45 : 0, blue: dark ? 0.4 : 0, alpha: 1)
        }
    }

    func customColor(for flow: Flow) -> NSColor? { customFlowColors[flow] }

    func color(for metric: Metric, dark: Bool) -> NSColor {
        if let color = customColors[metric] { return color }
        switch metric {
        case .cpu, .power, .thermal, .memory: return dark ? .white : .black
        case .upload: return NSColor(srgbRed: dark ? 1 : 0.6, green: dark ? 0.75 : 0.22, blue: dark ? 0.25 : 0, alpha: 1)
        case .download: return NSColor(srgbRed: dark ? 0.5 : 0, green: dark ? 0.82 : 0.3, blue: dark ? 1 : 0.62, alpha: 1)
        }
    }

    func customColor(for metric: Metric) -> NSColor? { customColors[metric] }

    private func updateBalance(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        // Green when input exceeds system draw, red when draw exceeds input, orange when they are close.
        // On battery, input is 0 W, so a light load would look close. Only a connected charger can balance.
        var balance: Flow?
        if let power, let input = power.input, let load = power.load {
            if power.external, abs(input - load) <= Self.balancedWatts {
                balance = .balanced
            } else if abs(input - load) >= 0.5 {
                balance = input > load ? .charging : .draining
            }
        }
        guard power != nil else {
            displayedBalance = nil
            pendingBalance = nil
            hasBalance = false
            return
        }
        if !hasBalance {
            // Show the first reading's color right away.
            displayedBalance = balance
            pendingBalance = nil
            hasBalance = true
        } else if balance == displayedBalance {
            pendingBalance = nil
        } else if let pending = pendingBalance, pending.flow == balance {
            if now - pending.since >= Self.holdSeconds(for: balance) {
                displayedBalance = balance
                pendingBalance = nil
            }
        } else {
            pendingBalance = (balance, now)
        }
    }

    /// Hottest CPU (Tp*) and GPU (Tg*) die sensors and each fan's speed, for the hover panel.
    private(set) var cpuTemperature: Double?
    private(set) var gpuTemperature: Double?
    private(set) var fanRPMs: [Int] = []
    private lazy var dieSensors: (cpu: [String], gpu: [String]) = {
        let keys = smc.allKeys().filter { $0.hasPrefix("Tp") || $0.hasPrefix("Tg") }
            .filter { smc.float($0).map { (1...130).contains($0) } ?? false }
        return (keys.filter { $0.hasPrefix("Tp") }, keys.filter { $0.hasPrefix("Tg") })
    }()
    private lazy var fanCount = Int(smc.uint8("FNum") ?? 0)

    /// Reads every die sensor, which costs far more than the other stats, so only call it while someone can see the result.
    func sampleThermals() {
        func hottest(_ keys: [String]) -> Double? {
            keys.compactMap { smc.float($0) }.filter { (1...130).contains($0) }.max().map(Double.init)
        }
        cpuTemperature = hottest(dieSensors.cpu)
        gpuTemperature = hottest(dieSensors.gpu)
        fanRPMs = (0..<min(fanCount, 4)).compactMap { smc.float("F\($0)Ac").map { Int($0.rounded()) } }
    }

    /// Forgets the previous counters, so the next rates don't average over a pause in sampling.
    func resetRates() {
        previousCPU = nil
        previousTraffic = nil
    }

    func sample(includingThermals: Bool) {
        if includingThermals {
            sampleThermals()
        } else {
            cpuTemperature = nil
            gpuTemperature = nil
            fanRPMs = []
        }
        power = hidden.contains(.power) ? nil : powerReading()
        updateBalance()
        memoryPressure = hidden.contains(.memory) ? nil : Self.memoryPressureLevel()

        cpu = nil
        if !hidden.contains(.cpu), let ticks = cpuTicks() {
            if let previousCPU {
                let changes = zip(ticks, previousCPU).map { Double($0 &- $1) }
                let total = changes.reduce(0, +)
                if total > 0 {
                    cpu = Int((100 * (1 - changes[Int(CPU_STATE_IDLE)] / total)).rounded())
                }
            }
            previousCPU = ticks
        } else {
            previousCPU = nil
        }

        upload = nil
        download = nil
        let now = ProcessInfo.processInfo.systemUptime
        if !(hidden.contains(.upload) && hidden.contains(.download)), let interfaces = networkCounters() {
            if let previousTraffic {
                let elapsed = now - previousTraffic.time
                if elapsed > 0 {
                    var delta = Traffic()
                    for (index, current) in interfaces {
                        guard let previous = previousTraffic.interfaces[index],
                              current.inbound >= previous.inbound,
                              current.outbound >= previous.outbound else { continue }
                        delta.inbound += current.inbound - previous.inbound
                        delta.outbound += current.outbound - previous.outbound
                    }
                    upload = Double(delta.outbound) / elapsed
                    download = Double(delta.inbound) / elapsed
                }
            }
            previousTraffic = (now, interfaces)
        } else {
            previousTraffic = nil
        }
    }

    private func cpuTicks() -> [UInt32]? {
        var ticks = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &ticks) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return [ticks.cpu_ticks.0, ticks.cpu_ticks.1, ticks.cpu_ticks.2, ticks.cpu_ticks.3]
    }

    private func networkCounters() -> [UInt16: Traffic]? {
        var path = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&path, u_int(path.count), nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = Data(count: size)
        let result = bytes.withUnsafeMutableBytes {
            sysctl(&path, u_int(path.count), $0.baseAddress, &size, nil, 0)
        }
        guard result == 0 else { return nil }

        return bytes.withUnsafeBytes { buffer in
            var interfaces: [UInt16: Traffic] = [:]
            var offset = 0
            while offset + 4 <= size {
                let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { return nil }
                if buffer[offset + 3] == RTM_IFINFO2, length >= MemoryLayout<if_msghdr2>.size {
                    let message = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    // Darwin uses the en prefix for Ethernet and Wi-Fi. Exclude tunnels and virtual bridges.
                    // The name follows the header in a sockaddr_dl: its length is at byte 5 and its text starts at byte 8.
                    let address = offset + MemoryLayout<if_msghdr2>.size
                    if message.ifm_flags & IFF_UP != 0, message.ifm_addrs & RTA_IFP != 0,
                       address + 10 <= offset + length, buffer[address + 1] == UInt8(AF_LINK), buffer[address + 5] >= 2,
                       buffer[address + 8] == UInt8(ascii: "e"), buffer[address + 9] == UInt8(ascii: "n") {
                        interfaces[message.ifm_index] = Traffic(inbound: message.ifm_data.ifi_ibytes,
                                                               outbound: message.ifm_data.ifi_obytes)
                    }
                }
                offset += length
            }
            return interfaces
        }
    }

    private static func memoryPressureLevel() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(rawValue: level)
    }

    private func powerReading() -> PowerReading? {
        guard var reading = cachedGaugeReading() else { return nil }
        // The gauge republishes its telemetry only every 20 seconds or more. The SMC sensors update
        // about once a second, so prefer them and keep the gauge values as a fallback.
        if reading.external, let input = smc.float("PDTR") { reading.input = Double(input) }
        if let load = smc.float("PSTR") { reading.load = Double(load) }
        if let milliamps = smc.int16("B0AC"), let millivolts = smc.uint16("B0AV"), millivolts > 0 {
            reading.battery = Double(millivolts) * Double(milliamps) / 1_000_000
        }
        return reading
    }

    private var gauge: (reading: PowerReading, time: TimeInterval)?

    /// Copying all of the gauge's properties is slow and they rarely change, so do it every 10 seconds
    /// or when the charger is connected or disconnected, which is checked every time.
    private func cachedGaugeReading(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PowerReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { gauge = nil; return nil }
        defer { IOObjectRelease(service) }
        let external = IORegistryEntryCreateCFProperty(service, "ExternalConnected" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Bool ?? false
        if let gauge, gauge.reading.external == external, now - gauge.time < 10 { return gauge.reading }
        gauge = Self.gaugeReading(service).map { ($0, now) }
        return gauge?.reading
    }

    private static func gaugeReading(_ service: io_service_t) -> PowerReading? {
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }
        // The gauge stores signed values; NSNumber's int64Value recovers the sign.
        func number(_ value: Any?) -> Int64? { (value as? NSNumber)?.int64Value }

        var reading = PowerReading()
        reading.external = properties["ExternalConnected"] as? Bool ?? false
        reading.charging = properties["IsCharging"] as? Bool ?? false
        reading.adapterWatts = (properties["AdapterDetails"] as? [String: Any])
            .flatMap { number($0["Watts"]) }.map(Int.init).flatMap { $0 > 0 ? $0 : nil }
        let telemetry = properties["PowerTelemetryData"] as? [String: Any] ?? [:]
        if let batteryPower = number(telemetry["BatteryPower"]) {
            reading.battery = Double(batteryPower) / 1000
        } else if let millivolts = number(properties["Voltage"]), let milliamps = number(properties["Amperage"]) {
            reading.battery = Double(millivolts) * Double(milliamps) / 1_000_000
        }
        if reading.external {
            reading.input = number(telemetry["SystemPowerIn"]).map { Double($0) / 1000 }
        } else {
            reading.input = 0
        }
        if let load = number(telemetry["SystemLoad"]) {
            reading.load = Double(load) / 1000
        } else if let input = reading.input, let battery = reading.battery {
            reading.load = max(0, input - battery)
        }
        return reading
    }

    private func rate(_ bytes: Double?) -> String {
        guard let bytes else { return "—" }
        if bytes < 1_000 { return "\(min(999, Int(bytes.rounded()))) B/s" }
        let value: Double
        let unit: String
        switch bytes {
        case ..<1_000_000: (value, unit) = (bytes / 1_000, "KB/s")
        case ..<1_000_000_000: (value, unit) = (bytes / 1_000_000, "MB/s")
        default: (value, unit) = (bytes / 1_000_000_000, "GB/s")
        }
        if value < 99.95 { return String(format: "%.1f %@", value, unit) }
        return String(format: "%.0f %@", unit == "GB/s" ? value : min(999, value.rounded()), unit)
    }

    /// Splits a reading such as "12.3 MB/s" or "85 W" into its number and a one-letter unit, drawn
    /// without a space to save menu bar width. The hover panel and VoiceOver keep the full text.
    private static func compact(_ reading: String) -> (number: Substring, text: String) {
        let parts = reading.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return (reading[...], reading) }
        return (parts[0], "\(parts[0])\(parts[1].prefix(1))")
    }

    /// The menu bar's real height, which is taller than `NSStatusBar.thickness` on notched displays.
    private static func menuBarHeight(for button: NSStatusBarButton) -> CGFloat {
        if let screen = button.window?.screen {
            let height = screen.frame.maxY - screen.visibleFrame.maxY
            if height > 0 { return height }
        }
        return NSStatusBar.system.thickness
    }

    func render(active: Bool, uncertain: Bool = false,
                thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
                on button: NSStatusBarButton) {
        let thermal: (display: String, full: String)
        switch thermalState {
        case .nominal: thermal = ("OK", "Nominal")
        case .fair: thermal = ("Fair", "Fair")
        case .serious: thermal = ("High", "Serious")
        case .critical: thermal = ("Crit", "Critical")
        @unknown default: thermal = ("—", "Unknown")
        }
        let memory: (display: String, full: String)
        switch memoryPressure {
        case .normal: memory = ("OK", "Normal")
        case .warning: memory = ("High", "High")
        case .critical: memory = ("Crit", "Critical")
        case nil: memory = ("—", "Unknown")
        }
        let cpuValue = cpu.map { "\($0)%" } ?? "—"
        let up = rate(upload)
        let down = rate(download)
        func watts(_ value: Double?) -> String {
            guard let value else { return "—" }
            return String(format: "%.0f W", min(999, abs(value).rounded()))
        }
        let batteryFlow: Flow? = power?.battery.flatMap { abs($0) < 0.5 ? nil : ($0 > 0 ? .charging : .draining) }
        // CHG and SYS share one color, debounced in updateBalance().
        let balance = displayedBalance

        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var rows: [(label: String, value: String)] = []
        for metric in order where !hidden.contains(metric) {
            switch metric {
            case .cpu: rows.append(("CPU", cpuValue))
            case .power:
                guard let power else { rows.append(("System power", "Unavailable")); break }
                if power.external {
                    var input = watts(power.input)
                    if let rated = power.adapterWatts { input += " of \(rated) W" }
                    rows.append(("Charger input", input))
                } else {
                    rows.append(("Power source", "Battery"))
                }
                rows.append(("System draw", watts(power.load)))
                switch batteryFlow {
                case .charging: rows.append(("Battery", "Charging \(watts(power.battery))"))
                case .draining: rows.append(("Battery", "Draining \(watts(power.battery))"))
                case .balanced, nil: rows.append(("Battery", power.battery == nil ? "Flow unavailable" : "Steady"))
                }
            case .upload: rows.append(("Upload", up))
            case .download: rows.append(("Download", down))
            case .thermal: rows.append(("Thermal pressure", thermal.full))
            case .memory: rows.append(("Memory pressure", memory.full))
            }
        }
        if let cpuTemperature { rows.append(("CPU temperature", "\(Int(cpuTemperature.rounded())) °C")) }
        if let gpuTemperature { rows.append(("GPU temperature", "\(Int(gpuTemperature.rounded())) °C")) }
        if fanRPMs.count == 1 {
            rows.append(("Fan", "\(fanRPMs[0]) RPM"))
        } else {
            for (index, rpm) in fanRPMs.enumerated() { rows.append(("Fan \(index + 1)", "\(rpm) RPM")) }
        }
        details = (active ? "Keep-awake session active" : "LidStats", rows)
        let label = ([details.title] + rows.map { "\($0.label) \($0.value)" }).joined(separator: ", ")
        if button.accessibilityLabel() != label { button.setAccessibilityLabel(label) }

        let menuBarHeight = Self.menuBarHeight(for: button)
        // High contrast draws text in plain ink and moves color to thin strips beside the text.
        let highContrast = usesHighContrast
        ringView.refresh()
        let state = DrawnState(cpu: cpu, upload: up, download: down, input: watts(power?.input), load: watts(power?.load),
                               balance: balance, memoryPressure: memoryPressure, thermalState: thermalState,
                               active: active, uncertain: uncertain, dark: dark, highContrast: highContrast,
                               menuBarHeight: menuBarHeight)
        guard state != drawn else { return }
        drawn = state

        let ink: NSColor = dark ? .white : .black
        let symbol = NSImage(systemSymbolName: "bolt.circle", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(paletteColors: [ink]))
        let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil)
        let fraction = CGFloat(cpu ?? 0) / 100
        var groups: [[Metric]] = []
        // Thermal and memory pressure only take menu bar space while macOS reports pressure.
        let memoryUnderPressure = memoryPressure == .warning || memoryPressure == .critical
        for metric in order where !hidden.contains(metric) && !(metric == .thermal && thermalState == .nominal)
            && !(metric == .memory && !memoryUnderPressure) {
            if stackNetwork, metric.isNetwork, groups.last?.first?.isNetwork == true {
                groups[groups.count - 1].append(metric)
            } else {
                groups.append([metric])
            }
        }
        func styled(_ text: String, size: CGFloat, color: NSColor,
                    boldValue: Substring? = nil) -> NSAttributedString {
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: Self.font(size: size, weight: .semibold, width: textWidth.width),
                .foregroundColor: color
            ])
            if let boldValue {
                let range = (text as NSString).range(of: String(boldValue))
                if range.location != NSNotFound {
                    attributed.addAttribute(.font, value: Self.font(size: size, weight: .bold, width: textWidth.width),
                                            range: range)
                }
            }
            return attributed
        }
        // Layout is in a 22 pt design space, scaled up to the chosen text size but never past the menu bar's height.
        let scale = groups.isEmpty ? 1 : min(textSize.scale, max(1, (menuBarHeight - 4) / 22))
        // Spacing stays the same on screen at every text size.
        let padding: CGFloat = 3 / scale
        let gap: CGFloat = 4 / scale
        // The CPU bar and the accent strips share one shape, so they read as a set.
        let stripWidth: CGFloat = 2.5
        let accentInset: CGFloat = 4.5
        func strip(x: CGFloat, y: CGFloat, height: CGFloat) -> NSBezierPath {
            NSBezierPath(roundedRect: NSRect(x: x, y: y, width: stripWidth, height: height),
                         xRadius: stripWidth / 2, yRadius: stripWidth / 2)
        }
        let columns = groups.map { group in
            var reservedWidth: CGFloat = 0
            var lines: [(text: NSAttributedString, x: CGFloat, y: CGFloat)] = []
            var barColor: NSColor?
            var accents: [(color: NSColor, y: CGFloat, height: CGFloat)] = []
            for (row, metric) in group.enumerated() {
                let metricColor = color(for: metric, dark: dark)
                let color = highContrast ? ink : metricColor
                switch metric {
                case .cpu:
                    barColor = metricColor
                    reservedWidth = max(reservedWidth, accentInset + styled("100%", size: 9, color: color).size().width)
                    lines.append((styled("CPU", size: 8, color: color), accentInset, 11))
                    lines.append((styled(cpuValue, size: 9, color: color), accentInset, 1))
                case .power:
                    let flowColor = balance.map { self.color(for: $0, dark: dark) }
                    if highContrast, let flowColor { accents.append((flowColor, 2, 18)) }
                    let color = highContrast ? ink : (flowColor ?? color)
                    let labelWidth = ["CHG ", "SYS "].map { styled($0, size: 8, color: color).size().width }.max() ?? 0
                    let valueWidth = styled("999W", size: 8, color: color, boldValue: "999").size().width
                    reservedWidth = max(reservedWidth, labelWidth + valueWidth)
                    for (label, value, y) in [("CHG", power?.input, CGFloat(11)), ("SYS", power?.load, CGFloat(1))] {
                        let reading = Self.compact(watts(value))
                        let value = styled(reading.text, size: 8, color: color, boldValue: reading.number)
                        lines.append((styled(label, size: 8, color: color), 0, y))
                        lines.append((value, labelWidth + valueWidth - value.size().width, y))
                    }
                case .memory:
                    lines.append((styled("MEM", size: 8, color: color), 0, 11))
                    lines.append((styled(memory.display, size: 9, color: color), 0, 1))
                    for stage in ["High", "Crit"] {
                        reservedWidth = max(reservedWidth, styled(stage, size: 9, color: color).size().width)
                    }
                case .thermal:
                    lines.append((styled("HEAT", size: 8, color: color), 0, 11))
                    lines.append((styled(thermal.display, size: 9, color: color), 0, 1))
                    for stage in ["OK", "Fair", "High", "Crit"] {
                        reservedWidth = max(reservedWidth, styled(stage, size: 9, color: color).size().width)
                    }
                case .upload, .download:
                    let rate = Self.compact(metric == .upload ? up : down)
                    let arrow = metric == .upload ? "↑" : "↓"
                    let y: CGFloat = group.count == 1 ? 6 : (row == 0 ? 11 : 1)
                    if highContrast && metricColor != ink {
                        accents.append(group.count == 1 ? (metricColor, 2, 18) : (metricColor, row == 0 ? 11.5 : 1.5, 9))
                    }
                    // Reserve the widest reading, so the stats beside it stay put as rates change.
                    for (number, unit) in [("999", "B"), ("99.9", "K"), ("99.9", "M"), ("99.9", "G")] {
                        let sample = styled("\(arrow) \(number)\(unit)", size: 8, color: color,
                                            boldValue: number[...])
                        reservedWidth = max(reservedWidth, sample.size().width)
                    }
                    let text = styled("\(arrow) \(rate.text)", size: 8, color: color, boldValue: rate.number)
                    lines.append((text, 0, y))
                }
            }
            if !accents.isEmpty {
                lines = lines.map { ($0.text, $0.x + accentInset, $0.y) }
                reservedWidth += accentInset
            }
            let width = ceil(max(reservedWidth, lines.map { $0.x + $0.text.size().width }.max() ?? 0))
            return (lines: lines, barColor: barColor, accents: accents, width: width)
        }
        let imageWidth = columns.isEmpty ? 16 : 2 * padding + columns.reduce(0) { $0 + $1.width }
            + CGFloat(columns.count - 1) * gap
        let image = NSImage(size: NSSize(width: ceil(imageWidth * scale), height: ceil(22 * scale)), flipped: false) { _ in
            let transform = NSAffineTransform()
            transform.scale(by: scale)
            transform.concat()
            if columns.isEmpty {
                let iconRect = NSRect(x: 0, y: 3, width: 16, height: 16)
                if active, let bolt {
                    ink.setFill()
                    NSBezierPath(ovalIn: iconRect).fill()
                    bolt.draw(in: iconRect.insetBy(dx: 4.5, dy: 3), from: .zero,
                              operation: .destinationOut, fraction: 1)
                } else {
                    symbol?.draw(in: iconRect)
                }
            } else if uncertain {
                ink.setStroke()
                let bounds = NSRect(x: 0, y: 0, width: imageWidth, height: 22)
                let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
                outline.lineWidth = 1
                outline.setLineDash([2, 2], count: 2, phase: 0)
                outline.stroke()
            }
            var x = padding
            for column in columns {
                if let color = column.barColor {
                    let track = strip(x: x, y: 2, height: 18)
                    color.withAlphaComponent(0.3).setFill()
                    track.fill()
                    // Clip the level to the track so its bottom stays rounded at any height.
                    NSGraphicsContext.saveGraphicsState()
                    track.addClip()
                    color.setFill()
                    NSRect(x: x, y: 2, width: stripWidth, height: 18 * fraction).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                for accent in column.accents {
                    accent.color.setFill()
                    strip(x: x, y: accent.y, height: accent.height).fill()
                }
                for line in column.lines {
                    line.text.draw(at: NSPoint(x: x + line.x, y: line.y))
                }
                x += column.width + gap
            }
            return true
        }
        button.image = image
        if active && !uncertain && !columns.isEmpty {
            ringView.show(on: button, size: image.size, dark: dark)
        } else {
            ringView.hide()
        }
        button.toolTip = nil
    }
}
