import Darwin
import IOKit

/// Access to the System Management Controller's keys. Any process can read sensors;
/// writes (fan control) succeed only as root.
final class SMC {
    // Mirrors the kernel's SMCKeyData_t. Fields are flattened so Swift lays them out as C does.
    private struct KeyData {
        var key: UInt32 = 0
        var version: (UInt8, UInt8, UInt8, UInt8, UInt16) = (0, 0, 0, 0, 0)
        var limits: (UInt16, UInt16, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0)
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var padding: (UInt8, UInt8, UInt8) = (0, 0, 0)
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    }

    private enum Command: UInt8 {
        case readBytes = 5
        case writeBytes = 6
        case readIndex = 8
        case readKeyInfo = 9
    }

    private var connection: io_connect_t = IO_OBJECT_NULL
    private var keyInfo: [UInt32: (size: UInt32, type: UInt32)] = [:]
    private var failed = false

    deinit {
        if connection != IO_OBJECT_NULL { IOServiceClose(connection) }
    }

    func float(_ key: String) -> Float? {
        guard let bytes = read(key, type: "flt "), bytes.count == 4 else { return nil }
        let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        return value.isFinite ? value : nil
    }

    func int16(_ key: String) -> Int16? {
        guard let bytes = read(key, type: "si16"), bytes.count == 2 else { return nil }
        return Int16(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: Int16.self) })
    }

    func uint16(_ key: String) -> UInt16? {
        guard let bytes = read(key, type: "ui16"), bytes.count == 2 else { return nil }
        return UInt16(littleEndian: bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self) })
    }

    func uint8(_ key: String) -> UInt8? {
        guard let bytes = read(key, type: "ui8 "), bytes.count == 1 else { return nil }
        return bytes[0]
    }

    func has(_ key: String, type: String) -> Bool {
        info(Self.code(key))?.type == Self.code(type)
    }

    @discardableResult
    func write(_ key: String, uint8 value: UInt8) -> Bool {
        write(key, type: "ui8 ", bytes: [value])
    }

    @discardableResult
    func write(_ key: String, float value: Float) -> Bool {
        write(key, type: "flt ", bytes: withUnsafeBytes(of: value) { Array($0) })
    }

    /// Every key name the SMC publishes, in index order.
    func allKeys() -> [String] {
        guard let count = read("#KEY", type: "ui32"), count.count == 4 else { return [] }
        let total = UInt32(bigEndian: count.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        var keys: [String] = []
        for index in 0..<min(total, 20_000) {
            var request = KeyData()
            request.command = Command.readIndex.rawValue
            request.data32 = index
            guard let output = call(request) else { continue }
            let bytes = [24, 16, 8, 0].map { UInt8((output.key >> $0) & 0xff) }
            if let name = String(bytes: bytes, encoding: .ascii) { keys.append(name) }
        }
        return keys
    }

    private static func code(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func open() -> Bool {
        if connection != IO_OBJECT_NULL { return true }
        guard !failed else { return false }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { failed = true; return false }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else {
            connection = IO_OBJECT_NULL
            failed = true
            return false
        }
        return true
    }

    private func call(_ input: KeyData) -> KeyData? {
        guard open() else { return nil }
        var input = input
        var output = KeyData()
        var size = MemoryLayout<KeyData>.size
        let result = IOConnectCallStructMethod(connection, 2, &input, MemoryLayout<KeyData>.size, &output, &size)
        return result == KERN_SUCCESS && output.result == 0 ? output : nil
    }

    private func info(_ key: UInt32) -> (size: UInt32, type: UInt32)? {
        if let cached = keyInfo[key] { return cached }
        var request = KeyData()
        request.key = key
        request.command = Command.readKeyInfo.rawValue
        guard let output = call(request) else { return nil }
        keyInfo[key] = (output.dataSize, output.dataType)
        return keyInfo[key]
    }

    private func read(_ name: String, type: String) -> [UInt8]? {
        let key = Self.code(name)
        guard let info = info(key), info.type == Self.code(type), info.size <= 32 else { return nil }
        var request = KeyData()
        request.key = key
        request.dataSize = info.size
        request.command = Command.readBytes.rawValue
        guard let output = call(request) else { return nil }
        return withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.size))) }
    }

    private func write(_ name: String, type: String, bytes: [UInt8]) -> Bool {
        let key = Self.code(name)
        guard let info = info(key), info.type == Self.code(type), Int(info.size) == bytes.count else { return false }
        var request = KeyData()
        request.key = key
        request.dataSize = info.size
        request.dataType = info.type
        request.command = Command.writeBytes.rawValue
        withUnsafeMutableBytes(of: &request.bytes) { $0.copyBytes(from: bytes) }
        return call(request) != nil
    }
}
