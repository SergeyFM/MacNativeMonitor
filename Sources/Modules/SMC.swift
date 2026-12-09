import Foundation
import IOKit

// AppleSMC user-client bridge: IOConnectCallStructMethod against the
// AppleSMC service with the 80-byte parameter struct — key-info (cmd 9),
// then read-bytes (cmd 5). Extracted from the fan reader in v0.5 so the
// power sampler can read SMC keys (PDTR wall power) through the same
// verified code path (recipe: SwiftTempBar's FanReader; see RESEARCH.md).
//
// Decoding notes that cost a full debug cycle once:
//   * dataType tags are space-padded 4-byte ASCII ("ui8 ", "flt ") — keep
//     only bytes 0x21..<0x7F before comparing; exact tag compares fail.
//   * key-info layout: dataSize @ offset 28, dataType @ 32, result @ 40;
//     the read data itself starts at offset 48.
final class SMCReader {
    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadKeyInfo: UInt8 = 9
    private static let cmdReadBytes: UInt8 = 5
    private static let dataSize = 80

    private let conn: io_connect_t

    /// Open the AppleSMC user client. nil when the service is unavailable.
    init?() {
        let matching = IOServiceMatching("AppleSMC")
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(0, matching, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        let device = IOIteratorNext(iterator)
        guard device != 0 else { return nil }
        defer { IOObjectRelease(device) }
        var conn: io_connect_t = 0
        guard IOServiceOpen(device, mach_task_self_, 0, &conn) == KERN_SUCCESS else { return nil }
        self.conn = conn
    }

    deinit { IOServiceClose(conn) }

    // MARK: typed reads

    /// Fan RPM: fpe2 = big-endian u16 / 4, flt = IEEE-754 LE. `types` is the
    /// configured accepted-type list — only those tags are honored.
    func readRPM(_ key: String, types: [String]) -> Double? {
        guard let (type, bytes) = readKey(key), types.contains(type) else { return nil }
        if type == "fpe2", bytes.count >= 2 {
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / 4.0
        }
        if type == "flt", bytes.count >= 4 {
            return Double(Float(bitPattern: le32(bytes)))
        }
        return nil
    }

    func readUI8(_ key: String) -> UInt8? {
        guard let (type, bytes) = readKey(key), !bytes.isEmpty, type == "ui8" else { return nil }
        return bytes[0]
    }

    /// IEEE-754 LE float — used by the PDTR wall-power key (v0.5).
    func readFlt(_ key: String) -> Double? {
        guard let (type, bytes) = readKey(key), type == "flt", bytes.count >= 4 else { return nil }
        return Double(Float(bitPattern: le32(bytes)))
    }

    private func le32(_ bytes: [UInt8]) -> UInt32 {
        UInt32(bytes[0]) | (UInt32(bytes[1]) << 8) |
            (UInt32(bytes[2]) << 16) | (UInt32(bytes[3]) << 24)
    }

    // MARK: protocol plumbing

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

    private func callSMC(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.dataSize)
        var outputSize = Self.dataSize
        var rc: kern_return_t = 0
        input.withUnsafeBufferPointer { inp in
            output.withUnsafeMutableBufferPointer { out in
                rc = IOConnectCallStructMethod(self.conn, Self.kernelIndexSMC,
                                               inp.baseAddress, Self.dataSize,
                                               out.baseAddress, &outputSize)
            }
        }
        guard rc == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    /// Returns (dataTypeString, bytes). Two calls: keyinfo first, then data.
    private func readKey(_ key: String) -> (String, [UInt8])? {
        let packed = packKey(key)
        var input = [UInt8](repeating: 0, count: Self.dataSize)
        input.withUnsafeMutableBytes { buf in
            buf.storeBytes(of: packed, toByteOffset: 0, as: UInt32.self)
            buf.storeBytes(of: Self.cmdReadKeyInfo, toByteOffset: 42, as: UInt8.self)
        }
        guard let info = callSMC(input) else { return nil }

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
        guard let out = callSMC(input) else { return nil }
        let byteData = Array(out[48..<(48 + readSize)])
        return (typeStr, byteData)
    }
}