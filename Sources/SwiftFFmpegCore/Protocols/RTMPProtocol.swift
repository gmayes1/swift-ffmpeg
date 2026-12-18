import CryptoKit
import Darwin
import Foundation
import Network
import Synchronization

/// Complete pure-Swift + Darwin/Network/CryptoKit implementation of the FFmpeg RTMP protocol family:
/// `rtmp`, `rtmps`, `rtmpt`, `rtmpts`, `rtmpe`, `rtmpte`, `ffrtmphttp`, and `ffrtmpcrypt`.
///
/// Includes:
/// - Full AMF0 binary encoder/decoder
/// - RTMP 1.0 chunk stream muxer/demuxer (fmt 0..3, CSID 2..65599, extended timestamps, Set Chunk Size, Ack, Ping)
/// - Plain (`0x03`) and encrypted (`0x06`) Adobe RTMP handshakes with RFC 2409 1024-bit Diffie-Hellman,
///   HMAC-SHA256 digest/key derivation, and RC4-128 stream cipher with 1536-byte keystream drop
/// - Bidirectional transports for TCP (`rtmp`), Apple Network.framework TLS (`rtmps`),
///   HTTP/HTTPS POST tunneling (`rtmpt`, `ffrtmphttp`, `rtmpts`), and RC4-encrypted tunnels (`rtmpe`, `rtmpte`, `ffrtmpcrypt`)
/// - End-to-end RTMP Publish (FLV tags -> RTMP) and Play (RTMP -> valid FLV container bytes)
public enum RTMPProtocol {

    // MARK: - 1. AMF0 Binary Encoder / Decoder

    public indirect enum AMF0Value: Sendable, Equatable {
        case number(Double)
        case boolean(Bool)
        case string(String)
        case object([(String, AMF0Value)])
        case null
        case undefined
        case ecmaArray([(String, AMF0Value)])
        case strictArray([AMF0Value])
        case date(Double, Int16)
        case longString(String)

        public static func == (lhs: AMF0Value, rhs: AMF0Value) -> Bool {
            switch (lhs, rhs) {
            case (.number(let a), .number(let b)): a == b
            case (.boolean(let a), .boolean(let b)): a == b
            case (.string(let a), .string(let b)): a == b
            case (.longString(let a), .longString(let b)): a == b
            case (.null, .null), (.undefined, .undefined): true
            case (.date(let a1, let a2), .date(let b1, let b2)): a1 == b1 && a2 == b2
            case (.strictArray(let a), .strictArray(let b)): a == b
            case (.object(let a), .object(let b)), (.ecmaArray(let a), .ecmaArray(let b)):
                a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            default: false
            }
        }

        public var stringValue: String? {
            switch self {
            case .string(let s), .longString(let s): s
            default: nil
            }
        }

        public var numberValue: Double? {
            if case .number(let n) = self { return n }
            return nil
        }

        public subscript(key: String) -> AMF0Value? {
            switch self {
            case .object(let pairs), .ecmaArray(let pairs):
                pairs.first(where: { $0.0 == key })?.1
            default:
                nil
            }
        }
    }

    public static func encodeAMF0(_ values: [AMF0Value]) -> Data {
        var out = Data()
        for v in values {
            encodeAMF0Value(v, into: &out)
        }
        return out
    }

    private static func appendAMF0Key(_ key: String, into out: inout Data) {
        let utf8 = Data(key.utf8)
        let len = UInt16(min(utf8.count, Int(UInt16.max)))
        out.append(UInt8((len >> 8) & 0xFF))
        out.append(UInt8(len & 0xFF))
        out.append(utf8.prefix(Int(len)))
    }

    private static func encodeAMF0Value(_ value: AMF0Value, into out: inout Data) {
        switch value {
        case .number(let n):
            out.append(0x00)
            var bits = n.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
        case .boolean(let b):
            out.append(0x01)
            out.append(b ? 0x01 : 0x00)
        case .string(let s):
            let utf8 = Data(s.utf8)
            if utf8.count > Int(UInt16.max) {
                encodeAMF0Value(.longString(s), into: &out)
            } else {
                out.append(0x02)
                var len = UInt16(utf8.count).bigEndian
                withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
                out.append(utf8)
            }
        case .object(let pairs):
            out.append(0x03)
            for (k, v) in pairs {
                appendAMF0Key(k, into: &out)
                encodeAMF0Value(v, into: &out)
            }
            out.append(contentsOf: [0x00, 0x00, 0x09])
        case .null:
            out.append(0x05)
        case .undefined:
            out.append(0x06)
        case .ecmaArray(let pairs):
            out.append(0x08)
            var count = UInt32(pairs.count).bigEndian
            withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
            for (k, v) in pairs {
                appendAMF0Key(k, into: &out)
                encodeAMF0Value(v, into: &out)
            }
            out.append(contentsOf: [0x00, 0x00, 0x09])
        case .strictArray(let items):
            out.append(0x0A)
            var count = UInt32(items.count).bigEndian
            withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
            for item in items {
                encodeAMF0Value(item, into: &out)
            }
        case .date(let ms, let tz):
            out.append(0x0B)
            var bits = ms.bitPattern.bigEndian
            withUnsafeBytes(of: &bits) { out.append(contentsOf: $0) }
            var tzBE = tz.bigEndian
            withUnsafeBytes(of: &tzBE) { out.append(contentsOf: $0) }
        case .longString(let s):
            let utf8 = Data(s.utf8)
            out.append(0x0C)
            var len = UInt32(utf8.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(utf8)
        }
    }

    public static func decodeAMF0(_ data: Data) throws -> [AMF0Value] {
        let bytes = Array(data)
        var pos = 0
        var out: [AMF0Value] = []
        while pos < bytes.count {
            out.append(try decodeAMF0Value(bytes, pos: &pos, depth: 0))
        }
        return out
    }

    private static func decodeAMF0Key(_ bytes: [UInt8], pos: inout Int) throws -> String {
        guard pos + 2 <= bytes.count else {
            throw FFmpegError.mediaFailure("Truncated AMF0 object key length")
        }
        let len = (Int(bytes[pos]) << 8) | Int(bytes[pos + 1])
        pos += 2
        guard pos + len <= bytes.count else {
            throw FFmpegError.mediaFailure("Truncated AMF0 object key bytes")
        }
        let str = String(decoding: bytes[pos..<(pos + len)], as: UTF8.self)
        pos += len
        return str
    }

    private static func decodeAMF0Value(_ bytes: [UInt8], pos: inout Int, depth: Int) throws -> AMF0Value {
        guard depth < 32 else {
            throw FFmpegError.mediaFailure("AMF0 nesting depth exceeded")
        }
        guard pos < bytes.count else {
            throw FFmpegError.mediaFailure("Unexpected end of AMF0 stream")
        }
        let marker = bytes[pos]
        pos += 1
        switch marker {
        case 0x00:  // Number
            guard pos + 8 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 number") }
            var bits: UInt64 = 0
            for i in 0..<8 { bits = (bits << 8) | UInt64(bytes[pos + i]) }
            pos += 8
            return .number(Double(bitPattern: bits))
        case 0x01:  // Boolean
            guard pos < bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 boolean") }
            let v = bytes[pos] != 0
            pos += 1
            return .boolean(v)
        case 0x02:  // String
            return .string(try decodeAMF0Key(bytes, pos: &pos))
        case 0x03:  // Object
            var pairs: [(String, AMF0Value)] = []
            while true {
                if pos + 3 <= bytes.count && bytes[pos] == 0 && bytes[pos + 1] == 0 && bytes[pos + 2] == 0x09 {
                    pos += 3
                    break
                }
                let k = try decodeAMF0Key(bytes, pos: &pos)
                let v = try decodeAMF0Value(bytes, pos: &pos, depth: depth + 1)
                pairs.append((k, v))
            }
            return .object(pairs)
        case 0x05:  // Null
            return .null
        case 0x06:  // Undefined
            return .undefined
        case 0x08:  // ECMA Array
            guard pos + 4 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 ECMA array count") }
            pos += 4
            var pairs: [(String, AMF0Value)] = []
            while pos < bytes.count {
                if pos + 3 <= bytes.count && bytes[pos] == 0 && bytes[pos + 1] == 0 && bytes[pos + 2] == 0x09 {
                    pos += 3
                    break
                }
                let k = try decodeAMF0Key(bytes, pos: &pos)
                let v = try decodeAMF0Value(bytes, pos: &pos, depth: depth + 1)
                pairs.append((k, v))
            }
            return .ecmaArray(pairs)
        case 0x0A:  // Strict Array
            guard pos + 4 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 strict array count") }
            let count =
                (Int(bytes[pos]) << 24) | (Int(bytes[pos + 1]) << 16)
                | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            pos += 4
            var items: [AMF0Value] = []
            items.reserveCapacity(min(count, 4096))
            for _ in 0..<count {
                items.append(try decodeAMF0Value(bytes, pos: &pos, depth: depth + 1))
            }
            return .strictArray(items)
        case 0x0B:  // Date
            guard pos + 10 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 date") }
            var bits: UInt64 = 0
            for i in 0..<8 { bits = (bits << 8) | UInt64(bytes[pos + i]) }
            let tz = Int16(bitPattern: (UInt16(bytes[pos + 8]) << 8) | UInt16(bytes[pos + 9]))
            pos += 10
            return .date(Double(bitPattern: bits), tz)
        case 0x0C:  // Long String
            guard pos + 4 <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 long string length") }
            let len =
                (Int(bytes[pos]) << 24) | (Int(bytes[pos + 1]) << 16)
                | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
            pos += 4
            guard pos + len <= bytes.count else { throw FFmpegError.mediaFailure("Truncated AMF0 long string") }
            let str = String(decoding: bytes[pos..<(pos + len)], as: UTF8.self)
            pos += len
            return .longString(str)
        default:
            throw FFmpegError.mediaFailure("Unsupported AMF0 type marker 0x\(String(marker, radix: 16))")
        }
    }

    // MARK: - 2. Pure-Swift 1024-bit Diffie-Hellman (RFC 2409 Oakley Group 2) & RC4-128

    /// Arbitrary-precision unsigned integer (little-endian 32-bit limbs) for RFC 2409 1024-bit DH.
    public struct BigUInt: Sendable, Equatable, Comparable {
        var limbs: [UInt32]  // little-endian, normalized (no trailing zero limbs)

        public init(_ value: UInt64 = 0) {
            if value == 0 {
                self.limbs = []
            } else if value <= UInt64(UInt32.max) {
                self.limbs = [UInt32(value)]
            } else {
                self.limbs = [UInt32(truncatingIfNeeded: value), UInt32(value >> 32)]
            }
        }

        public init(bigEndianBytes data: Data) {
            let bytes = Array(data)
            var result: [UInt32] = []
            var idx = bytes.count
            while idx > 0 {
                let start = max(0, idx - 4)
                var limb: UInt32 = 0
                for b in start..<idx {
                    limb = (limb << 8) | UInt32(bytes[b])
                }
                result.append(limb)
                idx = start
            }
            self.limbs = result
            self.normalize()
        }

        public func toBigEndianBytes(paddedTo length: Int) -> Data {
            var out = [UInt8](repeating: 0, count: length)
            var pos = length - 1
            for limb in limbs {
                var v = limb
                for _ in 0..<4 {
                    if pos >= 0 {
                        out[pos] = UInt8(v & 0xFF)
                        pos -= 1
                    }
                    v >>= 8
                }
            }
            return Data(out)
        }

        private mutating func normalize() {
            while limbs.last == 0 { limbs.removeLast() }
        }

        public var isZero: Bool { limbs.isEmpty }

        public var bitWidth: Int {
            guard let top = limbs.last else { return 0 }
            return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
        }

        public func bit(at index: Int) -> Bool {
            let limbIdx = index / 32
            guard limbIdx < limbs.count else { return false }
            return ((limbs[limbIdx] >> (index % 32)) & 1) != 0
        }

        public static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
            if lhs.limbs.count != rhs.limbs.count {
                return lhs.limbs.count < rhs.limbs.count
            }
            for i in stride(from: lhs.limbs.count - 1, through: 0, by: -1) {
                if lhs.limbs[i] != rhs.limbs[i] {
                    return lhs.limbs[i] < rhs.limbs[i]
                }
            }
            return false
        }

        public static func + (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
            let n = max(lhs.limbs.count, rhs.limbs.count)
            var res = [UInt32](repeating: 0, count: n + 1)
            var carry: UInt64 = 0
            for i in 0..<n {
                let a = i < lhs.limbs.count ? UInt64(lhs.limbs[i]) : 0
                let b = i < rhs.limbs.count ? UInt64(rhs.limbs[i]) : 0
                let sum = a + b + carry
                res[i] = UInt32(truncatingIfNeeded: sum)
                carry = sum >> 32
            }
            if carry != 0 { res[n] = UInt32(carry) }
            var out = BigUInt()
            out.limbs = res
            out.normalize()
            return out
        }

        public static func - (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
            precondition(lhs >= rhs)
            var res = [UInt32](repeating: 0, count: lhs.limbs.count)
            var borrow: Int64 = 0
            for i in 0..<lhs.limbs.count {
                let a = Int64(lhs.limbs[i])
                let b = i < rhs.limbs.count ? Int64(rhs.limbs[i]) : 0
                var diff = a - b - borrow
                if diff < 0 {
                    diff += (Int64(1) << 32)
                    borrow = 1
                } else {
                    borrow = 0
                }
                res[i] = UInt32(diff)
            }
            var out = BigUInt()
            out.limbs = res
            out.normalize()
            return out
        }

        public static func * (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
            if lhs.isZero || rhs.isZero { return BigUInt(0) }
            var res = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
            for i in 0..<lhs.limbs.count {
                let a = UInt64(lhs.limbs[i])
                var carry: UInt64 = 0
                for j in 0..<rhs.limbs.count {
                    let prod = a * UInt64(rhs.limbs[j]) + UInt64(res[i + j]) + carry
                    res[i + j] = UInt32(truncatingIfNeeded: prod)
                    carry = prod >> 32
                }
                res[i + rhs.limbs.count] = UInt32(truncatingIfNeeded: UInt64(res[i + rhs.limbs.count]) + carry)
            }
            var out = BigUInt()
            out.limbs = res
            out.normalize()
            return out
        }

        public func shiftedLeft(by bits: Int) -> BigUInt {
            if isZero || bits == 0 { return self }
            let wordShift = bits / 32
            let bitShift = bits % 32
            var res = [UInt32](repeating: 0, count: limbs.count + wordShift + 1)
            if bitShift == 0 {
                for i in 0..<limbs.count { res[i + wordShift] = limbs[i] }
            } else {
                var carry: UInt32 = 0
                for i in 0..<limbs.count {
                    let cur = limbs[i]
                    res[i + wordShift] = (cur << bitShift) | carry
                    carry = cur >> (32 - bitShift)
                }
                res[limbs.count + wordShift] = carry
            }
            var out = BigUInt()
            out.limbs = res
            out.normalize()
            return out
        }

        public static func % (lhs: BigUInt, rhs: BigUInt) -> BigUInt {
            precondition(!rhs.isZero)
            if lhs < rhs { return lhs }
            var rem = lhs
            let shift = rem.bitWidth - rhs.bitWidth
            var shiftedDiv = rhs.shiftedLeft(by: shift)
            for _ in 0...shift {
                if rem >= shiftedDiv {
                    rem = rem - shiftedDiv
                }
                // shift right by 1
                var carry: UInt32 = 0
                for i in stride(from: shiftedDiv.limbs.count - 1, through: 0, by: -1) {
                    let cur = shiftedDiv.limbs[i]
                    shiftedDiv.limbs[i] = (cur >> 1) | (carry << 31)
                    carry = cur & 1
                }
                shiftedDiv.normalize()
            }
            return rem
        }

        public static func powMod(_ base: BigUInt, _ exp: BigUInt, _ mod: BigUInt) -> BigUInt {
            var result = BigUInt(1)
            var b = base % mod
            let width = exp.bitWidth
            for i in 0..<width {
                if exp.bit(at: i) {
                    result = (result * b) % mod
                }
                b = (b * b) % mod
            }
            return result
        }
    }

    /// Standard RC4-128 stream cipher used by RTMPE / FFmpeg `rtmpcrypt.c`.
    public struct RC4Cipher: Sendable {
        private var s: [UInt8]
        private var i: Int = 0
        private var j: Int = 0

        public init(key: Data) {
            var state = Array(0...255).map(UInt8.init)
            let k = Array(key)
            var jIdx = 0
            for idx in 0..<256 {
                jIdx = (jIdx + Int(state[idx]) + Int(k[idx % k.count])) & 0xFF
                state.swapAt(idx, jIdx)
            }
            self.s = state
        }

        public mutating func discard(_ count: Int) {
            for _ in 0..<count {
                i = (i + 1) & 0xFF
                j = (j + Int(s[i])) & 0xFF
                s.swapAt(i, j)
            }
        }

        public mutating func process(_ data: Data) -> Data {
            var out = [UInt8](repeating: 0, count: data.count)
            for (idx, b) in data.enumerated() {
                i = (i + 1) & 0xFF
                j = (j + Int(s[i])) & 0xFF
                s.swapAt(i, j)
                let k = s[(Int(s[i]) + Int(s[j])) & 0xFF]
                out[idx] = b ^ k
            }
            return Data(out)
        }
    }

    /// RFC 2409 Group 2 (1024-bit Oakley) prime used by Adobe RTMPe / FFmpeg `libavformat/rtmpdh.c`.
    public static let rtmpDHPrimeHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD1"
        + "29024E088A67CC74020BBEA63B139B22514A08798E3404DD"
        + "EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245"
        + "E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED"
        + "EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE65381"
        + "FFFFFFFFFFFFFFFF"

    public static let adobeFPKey: Data = Data(
        "Genuine Adobe Flash Player 001".utf8
            + [
                0xF0, 0xEE, 0xC2, 0x4A, 0x80, 0x68, 0xBE, 0xE8, 0x2E, 0x00, 0xD0, 0xD1, 0x02, 0x9E, 0x7E, 0x57,
                0x6E, 0xEC, 0x5D, 0x2D, 0x29, 0x80, 0x6F, 0xAB, 0x93, 0xB8, 0xE6, 0x36, 0xCF, 0xEB, 0x31, 0xAE,
            ]
    )

    public static let adobeFMSKey: Data = Data(
        "Genuine Adobe Flash Media Server 001".utf8
            + [
                0xF0, 0xEE, 0xC2, 0x4A, 0x80, 0x68, 0xBE, 0xE8, 0x2E, 0x00, 0xD0, 0xD1, 0x02, 0x9E, 0x7E, 0x57,
                0x6E, 0xEC, 0x5D, 0x2D, 0x29, 0x80, 0x6F, 0xAB, 0x93, 0xB8, 0xE6, 0x36, 0xCF, 0xEB, 0x31, 0xAE,
            ]
    )

    public static func hexToData(_ hex: String) -> Data {
        var out = Data(capacity: hex.count / 2)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            out.append(UInt8(hex[idx..<next], radix: 16) ?? 0)
            idx = next
        }
        return out
    }

    public struct RTMPDHKeyPair: Sendable {
        public let privateKey: BigUInt
        public let publicKeyBytes: Data  // 128 bytes big-endian
    }

    public static func generateRTMPDHKeyPair(privateKeyBytes: Data? = nil) -> RTMPDHKeyPair {
        let prime = BigUInt(bigEndianBytes: hexToData(rtmpDHPrimeHex))
        let privBytes: Data
        if let provided = privateKeyBytes {
            privBytes = provided
        } else {
            // 16-byte (128-bit) private exponent: strong & fast in pure Swift
            var rng = SystemRandomNumberGenerator()
            var buf = [UInt8](repeating: 0, count: 16)
            for i in 0..<buf.count { buf[i] = UInt8.random(in: 0...255, using: &rng) }
            buf[0] |= 0x80
            privBytes = Data(buf)
        }
        let priv = BigUInt(bigEndianBytes: privBytes)
        let pub = BigUInt.powMod(BigUInt(2), priv, prime)
        return RTMPDHKeyPair(privateKey: priv, publicKeyBytes: pub.toBigEndianBytes(paddedTo: 128))
    }

    public static func computeRTMPDHSharedSecret(peerPublicKeyBytes: Data, privateKey: BigUInt) -> Data {
        let prime = BigUInt(bigEndianBytes: hexToData(rtmpDHPrimeHex))
        let peerPub = BigUInt(bigEndianBytes: peerPublicKeyBytes)
        let secret = BigUInt.powMod(peerPub, privateKey, prime)
        return secret.toBigEndianBytes(paddedTo: 128)
    }

    /// Derives RTMPE RC4-128 send/receive ciphers from the 128-byte DH shared secret & public keys,
    /// including the mandatory 1536-byte keystream drop (FFmpeg `libavformat/rtmpcrypt.c`).
    public static func deriveRTMPERC4Ciphers(
        sharedSecret: Data,
        clientPublicKey: Data,
        serverPublicKey: Data
    ) -> (clientToServer: RC4Cipher, serverToClient: RC4Cipher) {
        let symKey = SymmetricKey(data: sharedSecret)
        let outMac = HMAC<SHA256>.authenticationCode(for: serverPublicKey, using: symKey)
        let inMac = HMAC<SHA256>.authenticationCode(for: clientPublicKey, using: symKey)
        var c2s = RC4Cipher(key: Data(Array(outMac).prefix(16)))
        var s2c = RC4Cipher(key: Data(Array(inMac).prefix(16)))
        c2s.discard(1536)
        s2c.discard(1536)
        return (c2s, s2c)
    }

    static func computeRTMPDigestOffset(_ block1536: [UInt8], scheme: Int) -> Int {
        if scheme == 0 {
            let sum = Int(block1536[8]) + Int(block1536[9]) + Int(block1536[10]) + Int(block1536[11])
            return (sum % 728) + 12
        } else {
            let sum = Int(block1536[772]) + Int(block1536[773]) + Int(block1536[774]) + Int(block1536[775])
            return (sum % 728) + 776
        }
    }

    static func computeRTMPDHKeyOffset(_ block1536: [UInt8], scheme: Int) -> Int {
        if scheme == 0 {
            let sum = Int(block1536[1532]) + Int(block1536[1533]) + Int(block1536[1534]) + Int(block1536[1535])
            return (sum % 632) + 772
        } else {
            let sum = Int(block1536[768]) + Int(block1536[769]) + Int(block1536[770]) + Int(block1536[771])
            return (sum % 632) + 8
        }
    }

    static func computeRTMPHMAC(key: Data, block1536: [UInt8], skipOffset: Int) -> Data {
        var msg = Data(capacity: 1536 - 32)
        msg.append(contentsOf: block1536[0..<skipOffset])
        msg.append(contentsOf: block1536[(skipOffset + 32)..<1536])
        let mac = HMAC<SHA256>.authenticationCode(for: msg, using: SymmetricKey(data: key))
        return Data(mac)
    }

    /// Builds an Adobe FP10 RTMPe C1 (1536 bytes) embedding the DH public key and HMAC-SHA256 digest.
    public static func buildRTMPEC1(dhKeyPair: RTMPDHKeyPair, scheme: Int = 1) -> Data {
        var block = [UInt8](repeating: 0, count: 1536)
        var rng = SystemRandomNumberGenerator()
        for i in 8..<1536 { block[i] = UInt8.random(in: 0...255, using: &rng) }
        // Client version 9.0.124.2
        block[4] = 0x09
        block[5] = 0x00
        block[6] = 0x7C
        block[7] = 0x02

        let dhOff = computeRTMPDHKeyOffset(block, scheme: scheme)
        for (i, b) in dhKeyPair.publicKeyBytes.enumerated() {
            block[dhOff + i] = b
        }

        let digestOff = computeRTMPDigestOffset(block, scheme: scheme)
        let digest = computeRTMPHMAC(key: adobeFPKey.prefix(30), block1536: block, skipOffset: digestOff)
        for (i, b) in digest.enumerated() {
            block[digestOff + i] = b
        }
        return Data(block)
    }

    /// Builds a matching Adobe FMS S1 (1536 bytes) embedding the server DH public key and HMAC-SHA256 digest.
    public static func buildRTMPES1(dhKeyPair: RTMPDHKeyPair, scheme: Int = 1) -> Data {
        var block = [UInt8](repeating: 0, count: 1536)
        var rng = SystemRandomNumberGenerator()
        for i in 8..<1536 { block[i] = UInt8.random(in: 0...255, using: &rng) }
        block[4] = 0x03
        block[5] = 0x05
        block[6] = 0x01
        block[7] = 0x01

        let dhOff = computeRTMPDHKeyOffset(block, scheme: scheme)
        for (i, b) in dhKeyPair.publicKeyBytes.enumerated() {
            block[dhOff + i] = b
        }

        let digestOff = computeRTMPDigestOffset(block, scheme: scheme)
        let digest = computeRTMPHMAC(key: adobeFMSKey.prefix(36), block1536: block, skipOffset: digestOff)
        for (i, b) in digest.enumerated() {
            block[digestOff + i] = b
        }
        return Data(block)
    }

    /// Validates S1 (or C1) HMAC-SHA256 digest and extracts the 128-byte DH public key and 32-byte digest.
    public static func validateRTMPHandshakeBlock(
        _ block: Data,
        isServerBlock: Bool
    ) throws -> (scheme: Int, dhPublicKey: Data, digest: Data) {
        guard block.count == 1536 else {
            throw FFmpegError.mediaFailure("RTMP handshake block must be 1536 bytes")
        }
        let arr = Array(block)
        let key = isServerBlock ? adobeFMSKey.prefix(36) : adobeFPKey.prefix(30)
        for scheme in [1, 0] {
            let dOff = computeRTMPDigestOffset(arr, scheme: scheme)
            let expected = computeRTMPHMAC(key: key, block1536: arr, skipOffset: dOff)
            let actual = Data(arr[dOff..<(dOff + 32)])
            if expected == actual {
                let dhOff = computeRTMPDHKeyOffset(arr, scheme: scheme)
                let pub = Data(arr[dhOff..<(dhOff + 128)])
                return (scheme, pub, actual)
            }
        }
        throw FFmpegError.mediaFailure("RTMP handshake HMAC-SHA256 digest verification failed")
    }

    /// Builds signed C2/S2 response block from peer's verified digest.
    public static func buildSignedHandshakeEcho(peerDigest: Data, isServer: Bool) -> Data {
        var block = [UInt8](repeating: 0, count: 1536)
        var rng = SystemRandomNumberGenerator()
        for i in 0..<(1536 - 32) { block[i] = UInt8.random(in: 0...255, using: &rng) }
        let fullKey = isServer ? adobeFMSKey : adobeFPKey
        let tempKey = Data(HMAC<SHA256>.authenticationCode(for: peerDigest, using: SymmetricKey(data: fullKey)))
        let sig = Data(
            HMAC<SHA256>.authenticationCode(for: Data(block[0..<(1536 - 32)]), using: SymmetricKey(data: tempKey)))
        for (i, b) in sig.enumerated() {
            block[1536 - 32 + i] = b
        }
        return Data(block)
    }

    // MARK: - 3. Bidirectional RTMP Transports (TCP, TLS, RTMPT/RTMPTS HTTP Tunnel, RTMPE RC4)

    public protocol RTMPByteTransport: AnyObject, Sendable {
        func readExact(_ count: Int) async throws -> Data
        func write(_ data: Data) async throws
        func close() async
    }

    /// POSIX TCP or AF_UNIX socketpair transport.
    public final class POSIXSocketRTMPTransport: RTMPByteTransport, @unchecked Sendable {
        private let fd: Int32
        private let closeOnDeinit: Bool
        private var closed = false

        public init(fd: Int32, closeOnDeinit: Bool = true) {
            self.fd = fd
            self.closeOnDeinit = closeOnDeinit
        }

        deinit {
            if closeOnDeinit && !closed {
                Darwin.close(fd)
            }
        }

        public func readExact(_ count: Int) async throws -> Data {
            if count == 0 { return Data() }
            var out = [UInt8](repeating: 0, count: count)
            var offset = 0
            while offset < count {
                let n = out.withUnsafeMutableBytes { raw -> Int in
                    Darwin.recv(fd, raw.baseAddress!.advanced(by: offset), count - offset, 0)
                }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw FFmpegError.mediaFailure("RTMP socket read failed (errno \(errno))")
                }
                if n == 0 {
                    throw FFmpegError.mediaFailure("RTMP peer closed connection (EOF)")
                }
                offset += n
            }
            return Data(out)
        }

        public func write(_ data: Data) async throws {
            try V15HTTPAndGopherProtocols.writeAllFD(fd, data: data)
        }

        public func close() async {
            if !closed {
                closed = true
                if closeOnDeinit { Darwin.close(fd) }
            }
        }
    }

    /// Apple Network.framework TLS stream transport for `rtmps://`.
    public final class TLSRTMPTransport: RTMPByteTransport, @unchecked Sendable {
        private let conn: NWConnection
        private let queue: DispatchQueue
        private let buffer = Mutex(Data())

        public init(host: String, port: UInt16, allowInsecure: Bool) async throws {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                throw FFmpegError.invalidArguments("Invalid RTMPS port \(port)")
            }
            let params = FFmpegProtocols.makeTLSParameters(allowInsecure: allowInsecure)
            self.conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.queue = DispatchQueue(label: "swift-ffmpeg.rtmps.\(UUID().uuidString)")
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                let resumed = Mutex(false)
                conn.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        let go = resumed.withLock { f -> Bool in
                            if f { return false }
                            f = true
                            return true
                        }
                        if go { cont.resume() }
                    case .failed(let err):
                        let go = resumed.withLock { f -> Bool in
                            if f { return false }
                            f = true
                            return true
                        }
                        if go { cont.resume(throwing: err) }
                    case .cancelled:
                        let go = resumed.withLock { f -> Bool in
                            if f { return false }
                            f = true
                            return true
                        }
                        if go { cont.resume(throwing: FFmpegError.mediaFailure("RTMPS connection cancelled")) }
                    default: break
                    }
                }
                conn.start(queue: queue)
            }
        }

        public func readExact(_ count: Int) async throws -> Data {
            while true {
                if let ready = buffer.withLock({ buf -> Data? in
                    guard buf.count >= count else { return nil }
                    let head = Data(buf.prefix(count))
                    buf.removeFirst(count)
                    return head
                }) {
                    return ready
                }
                let (chunk, isComplete) = try await withCheckedThrowingContinuation {
                    (cont: CheckedContinuation<(Data?, Bool), Error>) in
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, err in
                        if let err { cont.resume(throwing: err) } else { cont.resume(returning: (data, complete)) }
                    }
                }
                if let chunk, !chunk.isEmpty {
                    buffer.withLock { $0.append(chunk) }
                } else if isComplete {
                    throw FFmpegError.mediaFailure("RTMPS peer closed connection (EOF)")
                }
            }
        }

        public func write(_ data: Data) async throws {
            guard !data.isEmpty else { return }
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                conn.send(
                    content: data,
                    completion: .contentProcessed { err in
                        if let err { cont.resume(throwing: err) } else { cont.resume() }
                    })
            }
        }

        public func close() async {
            conn.cancel()
        }
    }

    /// HTTP/HTTPS POST tunneling transport for `rtmpt://`, `ffrtmphttp://`, and `rtmpts://`.
    public final class RTMPTTransport: RTMPByteTransport, @unchecked Sendable {
        public typealias HTTPExchangeHandler = @Sendable (Data) async throws -> Data

        private let host: String
        private let exchange: HTTPExchangeHandler
        private var sessionID: String = ""
        private var seq: Int = 1
        private var readBuf = Data()

        public init(host: String, port: UInt16, useTLS: Bool, allowInsecure: Bool) {
            self.host = (port == 80 || port == 443) ? host : "\(host):\(port)"
            self.exchange = { req in
                if useTLS {
                    return try await V14Protocols.runTLSExchange(
                        host: host, port: port, sendData: req, readResponse: true, allowInsecure: allowInsecure)
                } else {
                    let fd = try V15HTTPAndGopherProtocols.connectTCP(host: host, port: port)
                    defer { Darwin.close(fd) }
                    try V15HTTPAndGopherProtocols.writeAllFD(fd, data: req)
                    return try V15HTTPAndGopherProtocols.readAllFD(fd)
                }
            }
        }

        /// Injectable exchange initializer for deterministic loopback testing without external servers.
        public init(host: String, exchange: @escaping HTTPExchangeHandler) {
            self.host = host
            self.exchange = exchange
        }

        private func postRTMPT(command: String, sid: String?, seqNum: Int, payload: Data) async throws -> Data {
            let req = FFmpegProtocols.buildRTMPTRequest(
                command: command, sessionID: sid, seq: seqNum, host: host, payload: payload)
            let rawResp = try await exchange(req)
            let sep = Data("\r\n\r\n".utf8)
            guard let range = rawResp.range(of: sep) else {
                throw FFmpegError.mediaFailure("Malformed RTMPT HTTP response")
            }
            let hdrText = String(decoding: rawResp[..<range.lowerBound], as: UTF8.self)
            let firstLine = hdrText.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            guard firstLine.contains(" 200") else {
                throw FFmpegError.mediaFailure("RTMPT \(command) rejected: \(firstLine)")
            }
            return Data(rawResp[range.upperBound...])
        }

        public func openSession() async throws {
            let body = try await postRTMPT(command: "open", sid: nil, seqNum: 1, payload: Data([0x00]))
            let sid = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sid.isEmpty else {
                throw FFmpegError.mediaFailure("RTMPT /open/1 returned empty session ID")
            }
            self.sessionID = sid
            self.seq = 1
        }

        public func write(_ data: Data) async throws {
            if sessionID.isEmpty { try await openSession() }
            let body = try await postRTMPT(command: "send", sid: sessionID, seqNum: seq, payload: data)
            seq += 1
            // First byte of RTMPT send/idle response is the polling interval; remaining bytes are RTMP data
            if body.count > 1 {
                readBuf.append(body.dropFirst())
            }
        }

        public func readExact(_ count: Int) async throws -> Data {
            if sessionID.isEmpty { try await openSession() }
            var emptyPolls = 0
            while readBuf.count < count {
                let body = try await postRTMPT(command: "idle", sid: sessionID, seqNum: seq, payload: Data([0x00]))
                seq += 1
                if body.count > 1 {
                    readBuf.append(body.dropFirst())
                    emptyPolls = 0
                } else {
                    emptyPolls += 1
                    if emptyPolls > 16 {
                        throw FFmpegError.mediaFailure("RTMPT tunnel idle timeout (EOF)")
                    }
                }
            }
            let head = Data(readBuf.prefix(count))
            readBuf.removeFirst(count)
            return head
        }

        public func close() async {
            guard !sessionID.isEmpty else { return }
            _ = try? await postRTMPT(command: "close", sid: sessionID, seqNum: seq, payload: Data([0x00]))
            sessionID = ""
        }
    }

    /// RC4-128 encrypted RTMP transport wrapper for `rtmpe://`, `rtmpte://`, and `ffrtmpcrypt://`.
    public final class RTMPEEncryptedTransport: RTMPByteTransport, @unchecked Sendable {
        private let inner: any RTMPByteTransport
        private var sendCipher: RC4Cipher
        private var recvCipher: RC4Cipher

        public init(inner: any RTMPByteTransport, sendCipher: RC4Cipher, recvCipher: RC4Cipher) {
            self.inner = inner
            self.sendCipher = sendCipher
            self.recvCipher = recvCipher
        }

        public func readExact(_ count: Int) async throws -> Data {
            let cipher = try await inner.readExact(count)
            return recvCipher.process(cipher)
        }

        public func write(_ data: Data) async throws {
            let cipher = sendCipher.process(data)
            try await inner.write(cipher)
        }

        public func close() async {
            await inner.close()
        }
    }

    // MARK: - 4. RTMP 1.0 Chunk Stream Muxer / Demuxer

    public struct RTMPMessage: Sendable, Equatable {
        public let chunkStreamID: Int
        public let timestamp: UInt32
        public let messageTypeID: UInt8
        public let messageStreamID: UInt32
        public let payload: Data

        public init(
            chunkStreamID: Int,
            timestamp: UInt32 = 0,
            messageTypeID: UInt8,
            messageStreamID: UInt32 = 0,
            payload: Data
        ) {
            self.chunkStreamID = chunkStreamID
            self.timestamp = timestamp
            self.messageTypeID = messageTypeID
            self.messageStreamID = messageStreamID
            self.payload = payload
        }
    }

    private struct ChunkHeaderState {
        var timestamp: UInt32 = 0
        var timestampDelta: UInt32 = 0
        var messageLength: Int = 0
        var messageTypeID: UInt8 = 0
        var messageStreamID: UInt32 = 0
        var hasExtendedTS: Bool = false
        var buffer: Data = Data()
    }

    public final class RTMPChunkSession: @unchecked Sendable {
        public private(set) var transport: any RTMPByteTransport
        public var inChunkSize: Int = 128
        public var outChunkSize: Int = 128
        public var windowAckSize: UInt32 = 2_500_000
        private var bytesReceived: UInt32 = 0
        private var lastAckSent: UInt32 = 0
        private var recvStates: [Int: ChunkHeaderState] = [:]

        public init(transport: any RTMPByteTransport) {
            self.transport = transport
        }

        public func upgradeToEncrypted(sendCipher: RC4Cipher, recvCipher: RC4Cipher) {
            self.transport = RTMPEEncryptedTransport(
                inner: self.transport, sendCipher: sendCipher, recvCipher: recvCipher)
        }

        /// Encodes and transmits an RTMP message split into chunks of `outChunkSize`.
        public func sendMessage(_ msg: RTMPMessage) async throws {
            let encoded = Self.encodeChunks(for: msg, chunkSize: outChunkSize)
            try await transport.write(encoded)
        }

        /// Pure-function chunk encoder (fmt 0 first chunk + fmt 3 continuations + extended TS).
        public static func encodeChunks(for msg: RTMPMessage, chunkSize: Int) -> Data {
            let maxChunk = max(1, chunkSize)
            var out = Data()
            var offset = 0
            let total = msg.payload.count
            let useExtTS = msg.timestamp >= 0x00FF_FFFF

            repeat {
                let isFirst = (offset == 0)
                let fmt: UInt8 = isFirst ? 0 : 3
                out.append(AdditionalProtocols.encodeRTMPChunkBasicHeader(fmt: fmt, chunkStreamID: msg.chunkStreamID))
                if isFirst {
                    let tsField: UInt32 = useExtTS ? 0x00FF_FFFF : msg.timestamp
                    out.append(UInt8((tsField >> 16) & 0xFF))
                    out.append(UInt8((tsField >> 8) & 0xFF))
                    out.append(UInt8(tsField & 0xFF))
                    out.append(UInt8((total >> 16) & 0xFF))
                    out.append(UInt8((total >> 8) & 0xFF))
                    out.append(UInt8(total & 0xFF))
                    out.append(msg.messageTypeID)
                    // Message Stream ID is little-endian in RTMP fmt 0
                    out.append(UInt8(msg.messageStreamID & 0xFF))
                    out.append(UInt8((msg.messageStreamID >> 8) & 0xFF))
                    out.append(UInt8((msg.messageStreamID >> 16) & 0xFF))
                    out.append(UInt8((msg.messageStreamID >> 24) & 0xFF))
                }
                if useExtTS {
                    var extBE = msg.timestamp.bigEndian
                    withUnsafeBytes(of: &extBE) { out.append(contentsOf: $0) }
                }
                let take = min(maxChunk, total - offset)
                if take > 0 {
                    out.append(msg.payload.subdata(in: offset..<(offset + take)))
                }
                offset += take
            } while offset < total

            return out
        }

        private func readTracked(_ count: Int) async throws -> Data {
            let data = try await transport.readExact(count)
            bytesReceived &+= UInt32(data.count)
            if windowAckSize > 0 && (bytesReceived &- lastAckSent) >= windowAckSize {
                lastAckSent = bytesReceived
                var ackBE = bytesReceived.bigEndian
                let ackPayload = withUnsafeBytes(of: &ackBE) { Data($0) }
                let ackMsg = RTMPMessage(chunkStreamID: 2, messageTypeID: 3, messageStreamID: 0, payload: ackPayload)
                try await sendMessage(ackMsg)
            }
            return data
        }

        /// Reads the next complete RTMP message, automatically handling protocol control messages (1, 2, 3, 4, 5, 6).
        public func receiveMessage(handleControl: Bool = true) async throws -> RTMPMessage {
            while true {
                let firstByte = (try await readTracked(1))[0]
                let fmt = (firstByte >> 6) & 0x03
                var csid = Int(firstByte & 0x3F)
                if csid == 0 {
                    csid = 64 + Int((try await readTracked(1))[0])
                } else if csid == 1 {
                    let ext = try await readTracked(2)
                    csid = 64 + Int(ext[0]) + Int(ext[1]) * 256
                }

                var state = recvStates[csid] ?? ChunkHeaderState()
                switch fmt {
                case 0:
                    let h = try await readTracked(11)
                    let ts = (UInt32(h[0]) << 16) | (UInt32(h[1]) << 8) | UInt32(h[2])
                    state.messageLength = (Int(h[3]) << 16) | (Int(h[4]) << 8) | Int(h[5])
                    state.messageTypeID = h[6]
                    state.messageStreamID =
                        UInt32(h[7]) | (UInt32(h[8]) << 8) | (UInt32(h[9]) << 16) | (UInt32(h[10]) << 24)
                    state.hasExtendedTS = (ts == 0x00FF_FFFF)
                    state.timestamp = ts
                    state.timestampDelta = 0
                case 1:
                    let h = try await readTracked(7)
                    let delta = (UInt32(h[0]) << 16) | (UInt32(h[1]) << 8) | UInt32(h[2])
                    state.messageLength = (Int(h[3]) << 16) | (Int(h[4]) << 8) | Int(h[5])
                    state.messageTypeID = h[6]
                    state.hasExtendedTS = (delta == 0x00FF_FFFF)
                    if !state.hasExtendedTS {
                        state.timestampDelta = delta
                        state.timestamp &+= delta
                    }
                case 2:
                    let h = try await readTracked(3)
                    let delta = (UInt32(h[0]) << 16) | (UInt32(h[1]) << 8) | UInt32(h[2])
                    state.hasExtendedTS = (delta == 0x00FF_FFFF)
                    if !state.hasExtendedTS {
                        state.timestampDelta = delta
                        state.timestamp &+= delta
                    }
                default:  // fmt == 3
                    if state.buffer.isEmpty && !state.hasExtendedTS {
                        state.timestamp &+= state.timestampDelta
                    }
                }

                if state.hasExtendedTS {
                    let ext = try await readTracked(4)
                    let extVal =
                        (UInt32(ext[0]) << 24) | (UInt32(ext[1]) << 16)
                        | (UInt32(ext[2]) << 8) | UInt32(ext[3])
                    if fmt == 0 {
                        state.timestamp = extVal
                    } else if state.buffer.isEmpty {
                        state.timestampDelta = extVal
                        state.timestamp &+= extVal
                    }
                }

                let remaining = max(0, state.messageLength - state.buffer.count)
                let toRead = min(inChunkSize, remaining)
                if toRead > 0 {
                    state.buffer.append(try await readTracked(toRead))
                }

                if state.buffer.count >= state.messageLength {
                    let completed = RTMPMessage(
                        chunkStreamID: csid,
                        timestamp: state.timestamp,
                        messageTypeID: state.messageTypeID,
                        messageStreamID: state.messageStreamID,
                        payload: state.buffer
                    )
                    state.buffer = Data()
                    recvStates[csid] = state

                    if handleControl && completed.chunkStreamID == 2 {
                        if try await processControlMessage(completed) {
                            continue
                        }
                    }
                    return completed
                } else {
                    recvStates[csid] = state
                }
            }
        }

        private func processControlMessage(_ msg: RTMPMessage) async throws -> Bool {
            switch msg.messageTypeID {
            case 1 where msg.payload.count >= 4:  // Set Chunk Size
                let sz =
                    ((Int(msg.payload[0]) & 0x7F) << 24) | (Int(msg.payload[1]) << 16)
                    | (Int(msg.payload[2]) << 8) | Int(msg.payload[3])
                if sz > 0 { inChunkSize = min(sz, 16 * 1024 * 1024) }
                return true
            case 2 where msg.payload.count >= 4:  // Abort
                let abortCSID =
                    (Int(msg.payload[0]) << 24) | (Int(msg.payload[1]) << 16)
                    | (Int(msg.payload[2]) << 8) | Int(msg.payload[3])
                recvStates[abortCSID]?.buffer = Data()
                return true
            case 3:  // Acknowledgement
                return true
            case 4 where msg.payload.count >= 6:  // User Control
                let eventType = (UInt16(msg.payload[0]) << 8) | UInt16(msg.payload[1])
                if eventType == 6 {  // PingRequest -> send PingResponse (7)
                    var pong = Data([0x00, 0x07])
                    pong.append(msg.payload.subdata(in: 2..<6))
                    try await sendMessage(RTMPMessage(chunkStreamID: 2, messageTypeID: 4, payload: pong))
                }
                return true
            case 5 where msg.payload.count >= 4:  // Window Ack Size
                windowAckSize =
                    (UInt32(msg.payload[0]) << 24) | (UInt32(msg.payload[1]) << 16)
                    | (UInt32(msg.payload[2]) << 8) | UInt32(msg.payload[3])
                return true
            case 6:  // Set Peer Bandwidth
                return true
            default:
                return false
            }
        }

        public func sendSetChunkSize(_ size: Int) async throws {
            var be = UInt32(size & 0x7FFF_FFFF).bigEndian
            let payload = withUnsafeBytes(of: &be) { Data($0) }
            try await sendMessage(RTMPMessage(chunkStreamID: 2, messageTypeID: 1, payload: payload))
            self.outChunkSize = size
        }

        public func sendCommand(_ values: [AMF0Value], streamID: UInt32 = 0, csid: Int = 3) async throws {
            let msg = RTMPMessage(
                chunkStreamID: csid,
                timestamp: 0,
                messageTypeID: 20,  // AMF0 Command
                messageStreamID: streamID,
                payload: encodeAMF0(values)
            )
            try await sendMessage(msg)
        }
    }

    // MARK: - 5. Client & Server RTMP Handshake (Plain 0x03 & Encrypted 0x06)

    /// Executes the client side of the RTMP handshake (plain `0x03` or encrypted DH+RC4 `0x06`).
    public static func performClientHandshake(session: RTMPChunkSession, encrypted: Bool) async throws {
        if !encrypted {
            let c0c1 = AdditionalProtocols.buildRTMPC0C1(timestamp: 0)
            try await session.transport.write(c0c1)
            let s0 = try await session.transport.readExact(1)
            guard s0[0] == 0x03 else {
                throw FFmpegError.mediaFailure("Unsupported RTMP server version 0x\(String(s0[0], radix: 16))")
            }
            let s1 = try await session.transport.readExact(1536)
            _ = try await session.transport.readExact(1536)  // S2
            try await session.transport.write(s1)  // C2 = echo S1
        } else {
            let dh = generateRTMPDHKeyPair()
            let c1 = buildRTMPEC1(dhKeyPair: dh, scheme: 1)
            var c0c1 = Data([0x06])
            c0c1.append(c1)
            try await session.transport.write(c0c1)

            let s0 = try await session.transport.readExact(1)
            guard s0[0] == 0x06 || s0[0] == 0x03 else {
                throw FFmpegError.mediaFailure("Unsupported RTMPE server version 0x\(String(s0[0], radix: 16))")
            }
            let s1 = try await session.transport.readExact(1536)
            _ = try await session.transport.readExact(1536)  // S2

            let validated = try validateRTMPHandshakeBlock(s1, isServerBlock: true)
            let c2 = buildSignedHandshakeEcho(peerDigest: validated.digest, isServer: false)
            try await session.transport.write(c2)

            let sharedSecret = computeRTMPDHSharedSecret(
                peerPublicKeyBytes: validated.dhPublicKey, privateKey: dh.privateKey)
            let (c2s, s2c) = deriveRTMPERC4Ciphers(
                sharedSecret: sharedSecret,
                clientPublicKey: dh.publicKeyBytes,
                serverPublicKey: validated.dhPublicKey
            )
            session.upgradeToEncrypted(sendCipher: c2s, recvCipher: s2c)
        }
    }

    /// Executes the server side of the RTMP handshake (supports both plain `0x03` and encrypted `0x06`).
    public static func performServerHandshake(session: RTMPChunkSession) async throws -> Bool {
        let c0 = try await session.transport.readExact(1)
        let c1 = try await session.transport.readExact(1536)
        if c0[0] == 0x06 {
            let validated = try validateRTMPHandshakeBlock(c1, isServerBlock: false)
            let serverDH = generateRTMPDHKeyPair()
            let s1 = buildRTMPES1(dhKeyPair: serverDH, scheme: validated.scheme)
            let s2 = buildSignedHandshakeEcho(peerDigest: validated.digest, isServer: true)
            var reply = Data([0x06])
            reply.append(s1)
            reply.append(s2)
            try await session.transport.write(reply)
            _ = try await session.transport.readExact(1536)  // C2

            let sharedSecret = computeRTMPDHSharedSecret(
                peerPublicKeyBytes: validated.dhPublicKey, privateKey: serverDH.privateKey)
            let (c2s, s2c) = deriveRTMPERC4Ciphers(
                sharedSecret: sharedSecret,
                clientPublicKey: validated.dhPublicKey,
                serverPublicKey: serverDH.publicKeyBytes
            )
            // On server side: send with s2c, recv with c2s
            session.upgradeToEncrypted(sendCipher: s2c, recvCipher: c2s)
            return true
        } else if c0[0] == 0x03 {
            var reply = Data([0x03])
            reply.append(Data(repeating: 0x55, count: 1536))  // S1
            reply.append(c1)  // S2 = echo C1
            try await session.transport.write(reply)
            _ = try await session.transport.readExact(1536)  // C2
            return false
        } else {
            throw FFmpegError.mediaFailure("Unknown RTMP client version 0x\(String(c0[0], radix: 16))")
        }
    }

    // MARK: - 6. URI Parsing & End-to-End Publish / Play Flows

    public enum Scheme: String, Sendable, CaseIterable {
        case rtmp, rtmps, rtmpt, rtmpts, rtmpe, rtmpte, ffrtmphttp, ffrtmpcrypt

        public var defaultPort: UInt16 {
            switch self {
            case .rtmp, .rtmpe, .ffrtmpcrypt: 1935
            case .rtmps, .rtmpts: 443
            case .rtmpt, .ffrtmphttp: 80
            case .rtmpte: 80
            }
        }

        public var usesTLS: Bool { self == .rtmps || self == .rtmpts }
        public var usesHTTP: Bool { self == .rtmpt || self == .rtmpts || self == .rtmpte || self == .ffrtmphttp }
        public var usesEncryption: Bool { self == .rtmpe || self == .rtmpte || self == .ffrtmpcrypt }
    }

    public struct ParsedRTMPURI: Sendable {
        public let scheme: Scheme
        public let host: String
        public let port: UInt16
        public let app: String
        public let streamName: String
        public let tcUrl: String
        public let allowInsecureTLS: Bool
        public let query: [String: String]
    }

    public static func detectScheme(_ uri: String) -> Scheme? {
        let lower = uri.lowercased()
        for s in Scheme.allCases {
            if lower.hasPrefix("\(s.rawValue)://") { return s }
        }
        return nil
    }

    public static func parseURI(_ uri: String) throws -> ParsedRTMPURI {
        guard let scheme = detectScheme(uri) else {
            throw FFmpegError.invalidArguments("Unsupported RTMP URI '\(uri)'")
        }
        let parsed = try V14Protocols.parseHostPortQuery(
            uri, scheme: scheme.rawValue, defaultPort: scheme.defaultPort)
        let components = parsed.path.split(separator: "/").map(String.init)
        let app = components.first ?? "live"
        let streamName = components.count >= 2 ? components.dropFirst().joined(separator: "/") : "stream"
        let tcUrl = "\(scheme.rawValue)://\(parsed.host):\(parsed.port)/\(app)"
        let insecure = parsed.query["verify"] == "0" || parsed.query["verify"] == "false"
        return ParsedRTMPURI(
            scheme: scheme,
            host: parsed.host,
            port: parsed.port,
            app: app,
            streamName: streamName,
            tcUrl: tcUrl,
            allowInsecureTLS: insecure,
            query: parsed.query
        )
    }

    private static func openTransport(for parsed: ParsedRTMPURI) async throws -> any RTMPByteTransport {
        if parsed.scheme.usesHTTP {
            let t = RTMPTTransport(
                host: parsed.host, port: parsed.port,
                useTLS: parsed.scheme.usesTLS, allowInsecure: parsed.allowInsecureTLS)
            try await t.openSession()
            return t
        } else if parsed.scheme.usesTLS {
            return try await TLSRTMPTransport(
                host: parsed.host, port: parsed.port, allowInsecure: parsed.allowInsecureTLS)
        } else {
            let fd = try V15HTTPAndGopherProtocols.connectTCP(host: parsed.host, port: parsed.port)
            return POSIXSocketRTMPTransport(fd: fd, closeOnDeinit: true)
        }
    }

    /// Runs the full RTMP 1.0 Publish sequence over any `RTMPByteTransport`.
    public static func runPublish(
        transport: any RTMPByteTransport,
        app: String,
        streamName: String,
        tcUrl: String,
        encrypted: Bool,
        data: Data
    ) async throws {
        let session = RTMPChunkSession(transport: transport)
        try await performClientHandshake(session: session, encrypted: encrypted)
        try await session.sendSetChunkSize(4096)

        // 1. connect (txn 1)
        try await session.sendCommand([
            .string("connect"),
            .number(1),
            .object([
                ("app", .string(app)),
                ("type", .string("nonprivate")),
                ("flashVer", .string("FMLE/3.0 (compatible; SwiftFFmpeg/\(Capabilities.version))")),
                ("tcUrl", .string(tcUrl)),
            ]),
        ])
        _ = try await waitForCommandResponse(session: session, transactionID: 1)

        // 2. releaseStream (txn 2) & FCPublish (txn 3)
        try await session.sendCommand([.string("releaseStream"), .number(2), .null, .string(streamName)])
        try await session.sendCommand([.string("FCPublish"), .number(3), .null, .string(streamName)])

        // 3. createStream (txn 4)
        try await session.sendCommand([.string("createStream"), .number(4), .null])
        let createResp = try await waitForCommandResponse(session: session, transactionID: 4)
        let streamID = UInt32(createResp.count >= 4 ? (createResp[3].numberValue ?? 1.0) : 1.0)

        // 4. publish (txn 5)
        try await session.sendCommand(
            [.string("publish"), .number(5), .null, .string(streamName), .string("live")],
            streamID: streamID,
            csid: 8
        )
        try await waitForOnStatus(session: session, expectedPrefix: "NetStream.Publish")

        // 5. Stream FLV tags (or wrap raw payload as FLV script/video payload if not FLV)
        let tags = extractFLVTags(from: data)
        for tag in tags {
            let csid: Int = (tag.type == 8) ? 4 : (tag.type == 9 ? 6 : 4)
            let msg = RTMPMessage(
                chunkStreamID: csid,
                timestamp: tag.timestampMillis,
                messageTypeID: tag.type,
                messageStreamID: streamID,
                payload: tag.payload
            )
            try await session.sendMessage(msg)
        }

        // 6. FCUnpublish & deleteStream
        try await session.sendCommand([.string("FCUnpublish"), .number(6), .null, .string(streamName)])
        try await session.sendCommand([.string("deleteStream"), .number(7), .null, .number(Double(streamID))])
    }

    /// Runs the full RTMP 1.0 Play sequence over any `RTMPByteTransport` and returns valid FLV container bytes.
    public static func runPlay(
        transport: any RTMPByteTransport,
        app: String,
        streamName: String,
        tcUrl: String,
        encrypted: Bool,
        maxMediaMessages: Int = 10_000
    ) async throws -> Data {
        let session = RTMPChunkSession(transport: transport)
        try await performClientHandshake(session: session, encrypted: encrypted)
        try await session.sendSetChunkSize(4096)

        // 1. connect (txn 1)
        try await session.sendCommand([
            .string("connect"),
            .number(1),
            .object([
                ("app", .string(app)),
                ("flashVer", .string("LNX 9,0,124,2")),
                ("tcUrl", .string(tcUrl)),
                ("fpad", .boolean(false)),
                ("capabilities", .number(15)),
                ("audioCodecs", .number(3191)),
                ("videoCodecs", .number(252)),
                ("videoFunction", .number(1)),
            ]),
        ])
        _ = try await waitForCommandResponse(session: session, transactionID: 1)

        // 2. createStream (txn 2)
        try await session.sendCommand([.string("createStream"), .number(2), .null])
        let createResp = try await waitForCommandResponse(session: session, transactionID: 2)
        let streamID = UInt32(createResp.count >= 4 ? (createResp[3].numberValue ?? 1.0) : 1.0)

        // 3. play (txn 3)
        try await session.sendCommand(
            [.string("play"), .number(3), .null, .string(streamName), .number(-2000)],
            streamID: streamID,
            csid: 8
        )

        var tags: [FLVContainer.Tag] = []
        var hasVideo = false
        var hasAudio = false

        while tags.count < maxMediaMessages {
            let msg: RTMPMessage
            do {
                msg = try await session.receiveMessage(handleControl: true)
            } catch {
                break  // EOF after receiving stream
            }
            if msg.messageTypeID == 8 || msg.messageTypeID == 9 || msg.messageTypeID == 18 {
                if msg.messageTypeID == 8 { hasAudio = true }
                if msg.messageTypeID == 9 { hasVideo = true }
                tags.append(
                    FLVContainer.Tag(type: msg.messageTypeID, timestampMillis: msg.timestamp, payload: msg.payload))
            } else if msg.messageTypeID == 20 {
                let vals = (try? decodeAMF0(msg.payload)) ?? []
                if vals.first?.stringValue == "onStatus", vals.count >= 4,
                    let code = vals[3]["code"]?.stringValue
                {
                    if code == "NetStream.Play.Stop" || code == "NetStream.Play.Complete"
                        || code == "NetStream.Play.UnpublishNotify"
                    {
                        break
                    }
                    if code == "NetStream.Play.StreamNotFound" || code == "NetStream.Play.Failed" {
                        throw FFmpegError.mediaFailure("RTMP play failed: \(code)")
                    }
                }
            }
        }

        return FLVContainer.encodeFLV(hasVideo: hasVideo, hasAudio: hasAudio, tags: tags)
    }

    private static func waitForCommandResponse(
        session: RTMPChunkSession,
        transactionID: Double
    ) async throws -> [AMF0Value] {
        for _ in 0..<64 {
            let msg = try await session.receiveMessage(handleControl: true)
            guard msg.messageTypeID == 20 else { continue }
            let vals = try decodeAMF0(msg.payload)
            guard let name = vals.first?.stringValue else { continue }
            let txn = vals.count >= 2 ? (vals[1].numberValue ?? -1) : -1
            if name == "_result" && txn == transactionID {
                return vals
            }
            if name == "_error" && txn == transactionID {
                throw FFmpegError.mediaFailure("RTMP command txn \(Int(transactionID)) returned _error")
            }
        }
        throw FFmpegError.mediaFailure("Timed out waiting for RTMP _result (txn \(Int(transactionID)))")
    }

    private static func waitForOnStatus(session: RTMPChunkSession, expectedPrefix: String) async throws {
        for _ in 0..<64 {
            let msg = try await session.receiveMessage(handleControl: true)
            guard msg.messageTypeID == 20 else { continue }
            let vals = try decodeAMF0(msg.payload)
            if vals.first?.stringValue == "onStatus", vals.count >= 4,
                let code = vals[3]["code"]?.stringValue
            {
                if code.hasPrefix(expectedPrefix) { return }
                if code.contains("Failed") || code.contains("Rejected") || code.contains("BadName") {
                    throw FFmpegError.mediaFailure("RTMP onStatus error: \(code)")
                }
            }
        }
        throw FFmpegError.mediaFailure("Timed out waiting for RTMP onStatus(\(expectedPrefix))")
    }

    private static func extractFLVTags(from data: Data) -> [FLVContainer.Tag] {
        let bytes = Array(data)
        if bytes.count >= 13 && bytes[0] == 0x46 && bytes[1] == 0x4C && bytes[2] == 0x56 {
            let dataOffset = Int(
                (UInt32(bytes[5]) << 24) | (UInt32(bytes[6]) << 16)
                    | (UInt32(bytes[7]) << 8) | UInt32(bytes[8])
            )
            var pos = dataOffset + 4
            var tags: [FLVContainer.Tag] = []
            while pos + 11 <= bytes.count {
                let tagType = bytes[pos]
                let dataSize = (Int(bytes[pos + 1]) << 16) | (Int(bytes[pos + 2]) << 8) | Int(bytes[pos + 3])
                let tsLow = (UInt32(bytes[pos + 4]) << 16) | (UInt32(bytes[pos + 5]) << 8) | UInt32(bytes[pos + 6])
                let tsExt = UInt32(bytes[pos + 7]) << 24
                let bodyStart = pos + 11
                let bodyEnd = bodyStart + dataSize
                guard bodyEnd <= bytes.count else { break }
                tags.append(
                    FLVContainer.Tag(
                        type: tagType, timestampMillis: tsLow | tsExt, payload: Data(bytes[bodyStart..<bodyEnd])))
                pos = bodyEnd + 4
            }
            if !tags.isEmpty { return tags }
        }
        return [FLVContainer.Tag(type: 18, timestampMillis: 0, payload: data)]
    }

    /// Public high-level RTMP family output entry point (`rtmp`, `rtmps`, `rtmpt`, `rtmpts`, `rtmpe`, `rtmpte`, `ffrtmphttp`, `ffrtmpcrypt`).
    public static func writeRTMP(uri: String, data: Data) async throws {
        let parsed = try parseURI(uri)
        let transport = try await openTransport(for: parsed)
        defer { Task { await transport.close() } }
        try await runPublish(
            transport: transport,
            app: parsed.app,
            streamName: parsed.streamName,
            tcUrl: parsed.tcUrl,
            encrypted: parsed.scheme.usesEncryption,
            data: data
        )
    }

    /// Public high-level RTMP family input entry point (`rtmp`, `rtmps`, `rtmpt`, `rtmpts`, `rtmpe`, `rtmpte`, `ffrtmphttp`, `ffrtmpcrypt`).
    public static func readRTMP(uri: String) async throws -> Data {
        let parsed = try parseURI(uri)
        let transport = try await openTransport(for: parsed)
        defer { Task { await transport.close() } }
        return try await runPlay(
            transport: transport,
            app: parsed.app,
            streamName: parsed.streamName,
            tcUrl: parsed.tcUrl,
            encrypted: parsed.scheme.usesEncryption
        )
    }
}
