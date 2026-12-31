import Foundation
import CryptoKit

/// One source fingerprint format for editing, review archives and automation.
enum SourceDigest {
    static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        return lhs.utf8.elementsEqual(rhs.utf8)
    }

    static func same(_ lhs: [String: String], _ rhs: [String: String]) -> Bool {
        lhs.count == rhs.count && lhs.allSatisfy { same($0.value, rhs[$0.key]) }
    }

    private static let digits = Array("0123456789abcdef".utf8)
    static func sha256(_ source: String) -> String {
        sha256(Data(source.utf8))
    }

    static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    static func cancellableSHA256(_ data: Data) throws -> SHA256.Digest {
        let chunkSize = 1024 * 1024
        var hash = SHA256()
        for start in stride(from: data.startIndex, to: data.endIndex, by: chunkSize) {
            try Task.checkCancellation()
            hash.update(data: data[start..<min(start + chunkSize, data.endIndex)])
        }
        try Task.checkCancellation()
        return hash.finalize()
    }

    static func cancellableSHA256(_ file: FileHandle, byteCount: Int) throws -> SHA256.Digest? {
        var hash = SHA256()
        var remaining = byteCount
        while remaining > 0 {
            try Task.checkCancellation()
            let count = try autoreleasepool {
                guard let bytes = try file.read(upToCount: min(remaining, 1024 * 1024)), !bytes.isEmpty else { return 0 }
                hash.update(data: bytes)
                return bytes.count
            }
            guard count > 0 else { return nil }
            remaining -= count
        }
        try Task.checkCancellation()
        return hash.finalize()
    }

    static func hex(_ hash: SHA256.Digest) -> String {
        var bytes: [UInt8] = []; bytes.reserveCapacity(64)
        for byte in hash { bytes.append(digits[Int(byte >> 4)]); bytes.append(digits[Int(byte & 15)]) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
