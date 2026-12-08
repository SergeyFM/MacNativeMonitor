import Foundation
import IOKit

// Fan speeds via the AppleSMC user client. Direct port of SwiftTempBar's
// FanReader (refs/stb_FanReader.swift): IOConnectCallStructMethod with an
// 80-byte parameter struct, key-info (cmd 9) then read-bytes (cmd 5);
// fan keys FNum + F<i>Ac/F<i>Min/F<i>Max, values as fpe2 (BE u16 / 4) or flt.
struct FanSample {
    let index: Int
    let currentRPM: Double
    let minRPM: Double
    let maxRPM: Double
}

final class FanSampler {
    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadKeyInfo: UInt8 = 9
    private static let cmdReadBytes: UInt8 = 5
    private static let dataSize = 80

    private let store: SettingsStore
    init(store: SettingsStore = .shared) { self.store = store }

    func sample() -> [FanSample]? {
        let cfg = store.settings.sensors
        guard let conn = openSMC() else { return nil }
        defer { IOServiceClose(conn) }

        guard let count = readUI8(conn, cfg.fanCountKey) else { return nil }
        var fans: [FanSample] = []
        for i in 0..<min(Int(count), 32) {
            let speedKey = String(format: cfg.fanSpeedKeyFormat, i)
            let minKey = String(format: cfg.fanMinKeyFormat, i)
            let maxKey = String(format: cfg.fanMaxKeyFormat, i)
            let current = readRPM(conn, speedKey, types: cfg.fanValueTypes) ?? 0
            let minRPM = readRPM(conn, minKey, types: cfg.fanValueTypes) ?? 0
            let maxRPM = readRPM(conn, maxKey, types: cfg.fanValueTypes) ?? 0
            if current > 0 || minRPM > 0 || maxRPM > 0 {
                fans.append(FanSample(index: i, currentRPM: current, minRPM: minRPM, maxRPM: maxRPM))
            }
        }
        return fans
    }

    private func openSMC() -> io_connect_t? {
        let matching = IOServiceMatching("AppleSMC")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(0, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let device = IOIteratorNext(iterator)
        guard device != 0 else { return nil }
        defer { IOObjectRelease(device) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(device, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        return conn
    }

    private func packKey(_ key: String) -> UInt32 {
        let bytes = Array(key.utf8)
        var result: UInt32 = 0
        for i in 0..<min(bytes.count, 4) {
            result |= UInt32(bytes[i]) << ((3 - i) * 8)
        }
        return result
    }

    private func unpackType(_ dataType: UInt32) -> String {
        // SMC data types are 4-byte ASCII tags, space-padded ("ui8 ", "flt ");
        // skip 0x20 bytes entirely so comparisons use the bare tag.
        // Byte-wise decode (no String(bytes:) — trips a swiftc bug here).
        var s = ""
        for shift in [24, 16, 8, 0] {
            let b = UInt8((dataType >> UInt32(shift)) & 0xFF)
            if b > 0x20, b < 0x7F { s.unicodeScalars.append(UnicodeScalar(b)) }
        }
        return s
    }

    private func callSMC(_ conn: io_connect_t, _ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.dataSize)
        var outputSize = Self.dataSize
        var rc: kern_return_t = 0
        input.withUnsafeBufferPointer { inp in
            output.withUnsafeMutableBufferPointer { out in
                rc = IOConnectCallStructMethod(conn, Self.kernelIndexSMC,
                                               inp.baseAddress, Self.dataSize,
                                               out.baseAddress, &outputSize)
            }
        }
        guard rc == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    /// Returns (dataTypeString, bytes). Two calls: keyinfo first, then data.
    private func readKey(_ conn: io_connect_t, _ key: String) -> (String, [UInt8])? {
        let packed = packKey(key)
        var input = [UInt8](repeating: 0, count: Self.dataSize)
        input.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: packed, toByteOffset: 0, as: UInt32.self)
            buf.storeBytes(of: Self.cmdReadKeyInfo, toByteOffset: 42, as: UInt8.self)
        }
        guard let info = callSMC(conn, input) else { return nil }

        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        info.withUnsafeBytes { buf in
            dataSize = buf.loadUnaligned(fromByteOffset: 28, as: UInt32.self)
            dataType = buf.loadUnaligned(fromByteOffset: 32, as: UInt32.self)
        }
        let typeStr = unpackType(dataType)
        let readSize = Int(min(dataSize, 32))

        input = [UInt8](repeating: 0, count: Self.dataSize)
        input.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: packed, toByteOffset: 0, as: UInt32.self)
            buf.storeBytes(of: UInt32(readSize), toByteOffset: 28, as: UInt32.self)
            buf.storeBytes(of: Self.cmdReadBytes, toByteOffset: 42, as: UInt8.self)
        }
        guard let out = callSMC(conn, input) else { return nil }
        let byteData = Array(out[48..<(48 + readSize)])
        return (typeStr, byteData)
    }

    private func readRPM(_ conn: io_connect_t, _ key: String, types: [String]) -> Double? {
        guard let (type, bytes) = readKey(conn, key), types.contains(type) else { return nil }
        if type == "fpe2", bytes.count >= 2 {
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        }
        if type == "flt", bytes.count >= 4 {
            let raw = UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) |
                      (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
            return Double(Float(bitPattern: raw))
        }
        return nil
    }

    private func readUI8(_ conn: io_connect_t, _ key: String) -> UInt8? {
        guard let (type, bytes) = readKey(conn, key), !bytes.isEmpty, type == "ui8" else { return nil }
        return bytes[0]
    }
}
