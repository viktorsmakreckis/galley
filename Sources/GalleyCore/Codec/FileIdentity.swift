import CryptoKit
import Foundation

public struct FileIdentity: Sendable, Equatable, Hashable, Codable {
    public let inode: UInt64
    public let sha256: Data

    public init(inode: UInt64, sha256: Data) {
        self.inode = inode
        self.sha256 = sha256
    }

    public var sha256Hex: String {
        Self.hexString(for: sha256)
    }

    public static func sha256(of data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    public static func hexString(for digest: Data) -> String {
        let lookup: [UInt8] = [
            0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
            0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66
        ]
        var ascii: [UInt8] = []
        ascii.reserveCapacity(digest.count * 2)
        for byte in digest {
            ascii.append(lookup[Int(byte >> 4)])
            ascii.append(lookup[Int(byte & 0x0F)])
        }
        return String(decoding: ascii, as: UTF8.self)
    }
}
