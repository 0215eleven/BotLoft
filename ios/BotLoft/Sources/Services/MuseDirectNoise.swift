import CryptoKit
import Foundation
import Security

// MARK: - Minimal Proto3 Wire Codec (mirrors src/main/muse-native/protobuf.ts)

public struct MusePbField: Equatable, Sendable {
    public let field: Int
    public let wire: Int
    public let intValue: UInt64?
    public let bytesValue: Data?

    public init(field: Int, wire: Int, intValue: UInt64? = nil, bytesValue: Data? = nil) {
        self.field = field
        self.wire = wire
        self.intValue = intValue
        self.bytesValue = bytesValue
    }
}

public enum MusePbError: Error, LocalizedError, Sendable {
    case truncatedVarint
    case varintTooLong
    case fieldZero
    case truncatedBytes
    case unsupportedWireType(Int)

    public var errorDescription: String? {
        switch self {
        case .truncatedVarint: return "pb: truncated varint"
        case .varintTooLong: return "pb: varint too long"
        case .fieldZero: return "pb: field 0"
        case .truncatedBytes: return "pb: truncated bytes"
        case .unsupportedWireType(let w): return "pb: unsupported wire type \(w)"
        }
    }
}

public struct MusePbWriter: Sendable {
    private var bytes: [UInt8] = []

    public init() {}

    private mutating func writeVarint(_ v: UInt64) {
        var x = v
        while x > 0x7f {
            bytes.append(UInt8((x & 0x7f) | 0x80))
            x >>= 7
        }
        bytes.append(UInt8(x))
    }

    private mutating func writeTag(field: Int, wire: Int) {
        writeVarint(UInt64((field << 3) | wire))
    }

    @discardableResult
    public mutating func uint(_ field: Int, _ value: UInt64) -> MusePbWriter {
        writeTag(field: field, wire: 0)
        writeVarint(value)
        return self
    }

    @discardableResult
    public mutating func int64(_ field: Int, _ value: Int64) -> MusePbWriter {
        uint(field, UInt64(bitPattern: value))
    }

    @discardableResult
    public mutating func bool(_ field: Int, _ value: Bool) -> MusePbWriter {
        uint(field, value ? 1 : 0)
    }

    @discardableResult
    public mutating func data(_ field: Int, _ value: Data) -> MusePbWriter {
        writeTag(field: field, wire: 2)
        writeVarint(UInt64(value.count))
        bytes.append(contentsOf: value)
        return self
    }

    @discardableResult
    public mutating func string(_ field: Int, _ value: String) -> MusePbWriter {
        data(field, Data(value.utf8))
    }

    public func finish() -> Data {
        Data(bytes)
    }
}

public func musePbDecode(_ buf: Data) throws -> [MusePbField] {
    var out: [MusePbField] = []
    let bytes = [UInt8](buf)
    var pos = 0

    func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while true {
            guard pos < bytes.count else { throw MusePbError.truncatedVarint }
            let b = bytes[pos]
            pos += 1
            if shift >= 64 {
                if shift > 70 { throw MusePbError.varintTooLong }
            } else {
                result |= UInt64(b & 0x7f) << shift
            }
            if (b & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift > 70 { throw MusePbError.varintTooLong }
        }
    }

    while pos < bytes.count {
        let key = try readVarint()
        let field = Int(key >> 3)
        let wire = Int(key & 7)
        if field == 0 { throw MusePbError.fieldZero }
        switch wire {
        case 0:
            let val = try readVarint()
            out.append(MusePbField(field: field, wire: 0, intValue: val))
        case 2:
            let lenU64 = try readVarint()
            guard lenU64 <= UInt64(bytes.count - pos) else { throw MusePbError.truncatedBytes }
            let len = Int(lenU64)
            let slice = Data(bytes[pos..<(pos + len)])
            pos += len
            out.append(MusePbField(field: field, wire: 2, bytesValue: slice))
        case 1:
            guard pos + 8 <= bytes.count else { throw MusePbError.truncatedBytes }
            pos += 8
        case 5:
            guard pos + 4 <= bytes.count else { throw MusePbError.truncatedBytes }
            pos += 4
        default:
            throw MusePbError.unsupportedWireType(wire)
        }
    }
    return out
}

public func musePbGet(_ fields: [MusePbField], _ fieldNumber: Int) -> MusePbField? {
    fields.first { $0.field == fieldNumber }
}

/// RV challenge detection matching muse.ai (field1 bytes, field2 varint 1|2, field3 32B nonce).
public func museIsOwnerRvChallenge(_ payload: Data) -> Bool {
    guard let fields = try? musePbDecode(payload),
          let att = musePbGet(fields, 1),
          let state = musePbGet(fields, 2),
          let nonce = musePbGet(fields, 3) else {
        return false
    }
    return att.wire == 2
        && state.wire == 0
        && (state.intValue == 1 || state.intValue == 2)
        && nonce.wire == 2
        && (nonce.bytesValue?.count == 32)
}

// MARK: - Noise_XX_25519_AESGCM_SHA256 (mirrors src/main/muse-native/noise.ts)

public enum MuseNoiseError: Error, LocalizedError, Sendable {
    case poisoned
    case nonceExhausted
    case ciphertextTooShort
    case wrongPhase(String)
    case messageTooShort(Int)
    case payloadTooLarge
    case transportDead
    case badChunkHeader
    case tooManyAssemblies
    case inconsistentChunks
    case assemblyExceededBudget
    case emptyServiceResponse
    case unexpectedServerRequest

    public var errorDescription: String? {
        switch self {
        case .poisoned: return "Noise cipher state poisoned"
        case .nonceExhausted: return "Noise cipher nonce exhausted"
        case .ciphertextTooShort: return "Noise ciphertext too short"
        case .wrongPhase(let msg): return "NoiseXX wrong phase: \(msg)"
        case .messageTooShort(let len): return "NoiseXX message 2 too short (\(len))"
        case .payloadTooLarge: return "Payload too large for Noise framing"
        case .transportDead: return "Noise transport dead after prior failure"
        case .badChunkHeader: return "Bad Noise chunk header"
        case .tooManyAssemblies: return "Too many pending Noise chunk assemblies"
        case .inconsistentChunks: return "Inconsistent Noise chunks"
        case .assemblyExceededBudget: return "Noise chunk assembly exceeded 16 MiB budget"
        case .emptyServiceResponse: return "Empty ServiceResponse payload"
        case .unexpectedServerRequest: return "Unexpected request frame from server"
        }
    }
}

private enum MuseNoiseCrypto {
    static let protocolName = "Noise_XX_25519_AESGCM_SHA256"

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hmacSha256(key: Data, data: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: symKey)
        return Data(mac)
    }

    static func hkdf2(ck: Data, ikm: Data) -> (Data, Data) {
        let temp = hmacSha256(key: ck, data: ikm)
        let o1 = hmacSha256(key: temp, data: Data([0x01]))
        var o2Input = o1
        o2Input.append(0x02)
        let o2 = hmacSha256(key: temp, data: o2Input)
        return (o1, o2)
    }

    static func dh(privateKey: Curve25519.KeyAgreement.PrivateKey, remotePublicBytes: Data) throws -> Data {
        let remotePub = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: remotePublicBytes)
        let shared = try privateKey.sharedSecretFromKeyAgreement(with: remotePub)
        return shared.withUnsafeBytes { Data($0) }
    }

    static func randomBytes(_ count: Int) -> Data {
        var buf = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &buf)
        if status == errSecSuccess {
            return Data(buf)
        }
        for i in 0..<count {
            buf[i] = UInt8.random(in: 0...255)
        }
        return Data(buf)
    }
}

public final class MuseNoiseCipherState {
    private var key: SymmetricKey?
    private var nonceCounter: UInt64 = 0
    private var poisoned = false

    public init(keyData: Data? = nil) {
        if let keyData {
            self.key = SymmetricKey(data: keyData)
        }
    }

    public var hasKey: Bool { key != nil }

    private func nextIV() throws -> AES.GCM.Nonce {
        if nonceCounter == UInt64.max {
            poisoned = true
            throw MuseNoiseError.nonceExhausted
        }
        let n = nonceCounter
        nonceCounter += 1
        var iv = [UInt8](repeating: 0, count: 12)
        var be = n.bigEndian
        withUnsafeBytes(of: &be) { raw in
            for i in 0..<8 {
                iv[4 + i] = raw[i]
            }
        }
        return try AES.GCM.Nonce(data: iv)
    }

    public func encryptWithAd(_ ad: Data, plaintext: Data) throws -> Data {
        if poisoned { throw MuseNoiseError.poisoned }
        guard let key else { return plaintext }
        do {
            let iv = try nextIV()
            let sealed = try AES.GCM.seal(plaintext, using: key, nonce: iv, authenticating: ad)
            var out = Data(capacity: sealed.ciphertext.count + sealed.tag.count)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            return out
        } catch {
            poisoned = true
            throw error
        }
    }

    public func decryptWithAd(_ ad: Data, ciphertext: Data) throws -> Data {
        if poisoned { throw MuseNoiseError.poisoned }
        guard let key else { return ciphertext }
        do {
            guard ciphertext.count >= 16 else { throw MuseNoiseError.ciphertextTooShort }
            let iv = try nextIV()
            let ct = ciphertext.prefix(ciphertext.count - 16)
            let tag = ciphertext.suffix(16)
            let box = try AES.GCM.SealedBox(nonce: iv, ciphertext: ct, tag: tag)
            return try AES.GCM.open(box, using: key, authenticating: ad)
        } catch {
            poisoned = true
            throw error
        }
    }
}

public final class MuseNoiseSymmetricState {
    private var h: Data
    private var ck: Data
    private var cs = MuseNoiseCipherState()

    public init() {
        let nameBytes = Data(MuseNoiseCrypto.protocolName.utf8)
        var padded = Data(repeating: 0, count: 32)
        padded.replaceSubrange(0..<min(32, nameBytes.count), with: nameBytes.prefix(32))
        self.h = padded
        self.ck = padded
        self.mixHash(Data()) // empty prologue
    }

    public func mixHash(_ data: Data) {
        var combined = Data(capacity: h.count + data.count)
        combined.append(h)
        combined.append(data)
        h = MuseNoiseCrypto.sha256(combined)
    }

    public func mixKey(_ ikm: Data) {
        let (nextCk, k) = MuseNoiseCrypto.hkdf2(ck: ck, ikm: ikm)
        ck = nextCk
        cs = MuseNoiseCipherState(keyData: k)
    }

    public func encryptAndHash(_ plaintext: Data) throws -> Data {
        let c = try cs.encryptWithAd(h, plaintext: plaintext)
        mixHash(c)
        return c
    }

    public func decryptAndHash(_ ciphertext: Data) throws -> Data {
        let p = try cs.decryptWithAd(h, ciphertext: ciphertext)
        mixHash(ciphertext)
        return p
    }

    public func split() -> (MuseNoiseCipherState, MuseNoiseCipherState) {
        let (k1, k2) = MuseNoiseCrypto.hkdf2(ck: ck, ikm: Data())
        return (MuseNoiseCipherState(keyData: k1), MuseNoiseCipherState(keyData: k2))
    }

    public var handshakeHash: Data { h }
}

/// Noise XX initiator: `-> e ; <- e, ee, s, es ; -> s, se`.
public final class MuseNoiseXXInitiator {
    private let ss = MuseNoiseSymmetricState()
    private var e: Curve25519.KeyAgreement.PrivateKey?
    private var re: Data?
    private var rs: Data?
    private var phase = 1

    public init() {}

    public func writeMessage1(payload: Data) throws -> Data {
        guard phase == 1 else { throw MuseNoiseError.wrongPhase("writeMessage1") }
        let eph = Curve25519.KeyAgreement.PrivateKey()
        self.e = eph
        let ePub = eph.publicKey.rawRepresentation
        ss.mixHash(ePub)
        let c = try ss.encryptAndHash(payload)
        phase = 2
        var out = Data(capacity: ePub.count + c.count)
        out.append(ePub)
        out.append(c)
        return out
    }

    public func readMessage2(_ msg: Data) throws -> Data {
        guard phase == 2, let e else { throw MuseNoiseError.wrongPhase("readMessage2") }
        guard msg.count >= 96 else { throw MuseNoiseError.messageTooShort(msg.count) }
        let bytes = [UInt8](msg)
        let reData = Data(bytes[0..<32])
        self.re = reData
        ss.mixHash(reData)
        ss.mixKey(try MuseNoiseCrypto.dh(privateKey: e, remotePublicBytes: reData))
        let rsData = try ss.decryptAndHash(Data(bytes[32..<80]))
        self.rs = rsData
        ss.mixKey(try MuseNoiseCrypto.dh(privateKey: e, remotePublicBytes: rsData))
        let payload = try ss.decryptAndHash(Data(bytes[80..<bytes.count]))
        phase = 3
        return payload
    }

    public func writeMessage3(payload: Data) throws -> Data {
        guard phase == 3, let re else { throw MuseNoiseError.wrongPhase("writeMessage3") }
        let s = Curve25519.KeyAgreement.PrivateKey()
        let c1 = try ss.encryptAndHash(s.publicKey.rawRepresentation)
        ss.mixKey(try MuseNoiseCrypto.dh(privateKey: s, remotePublicBytes: re))
        let c2 = try ss.encryptAndHash(payload)
        phase = 4
        var out = Data(capacity: c1.count + c2.count)
        out.append(c1)
        out.append(c2)
        return out
    }

    /// Returns `(send, recv)` cipher states.
    public func split() throws -> (MuseNoiseCipherState, MuseNoiseCipherState) {
        guard phase == 4 else { throw MuseNoiseError.wrongPhase("split") }
        phase = 5
        return ss.split()
    }

    public var remoteStatic: Data? { rs }
    public var handshakeHash: Data { ss.handshakeHash }

    /// Build the default Msg1 protobuf payload (`field 1: 32 random bytes`).
    public static func defaultMessage1Payload() -> Data {
        var writer = MusePbWriter()
        writer.data(1, MuseNoiseCrypto.randomBytes(32))
        return writer.finish()
    }
}

// MARK: - HTTP-over-Noise Transport Framing (mirrors src/main/muse-native/transport.ts)

public enum MuseNoiseService: UInt64, Sendable {
    case daemon = 0
    case sentinel = 1
    case vault = 2
    case authd = 3
    case sshAccess = 4
}

public struct MuseNoiseHttpRequest: Sendable {
    public let service: MuseNoiseService
    public let verb: String
    public let path: String
    public let headers: [(String, String)]
    public let body: Data

    public init(
        service: MuseNoiseService = .daemon,
        verb: String,
        path: String,
        headers: [(String, String)] = [],
        body: Data = Data()
    ) {
        self.service = service
        self.verb = verb
        self.path = path
        self.headers = headers
        self.body = body
    }
}

public enum MuseNoiseInboundFrame: Sendable {
    case response(streamId: Int64, status: Int, headers: [(String, String)], body: Data, endBody: Bool)
    case bodyChunk(streamId: Int64, data: Data, endBody: Bool)
    case reset(streamId: Int64, code: Int, reason: String)
}

public final class MuseNoiseTransport {
    public static let maxChunkSize = 65_489
    public static let maxChunks = 256
    private static let maxAssemblyBytes = 0x100_0000 // 16 MiB

    private struct Assembly {
        let total: Int
        var chunks: [Int: Data]
        var bytes: Int
        let createdAt: TimeInterval
    }

    private let sendCipher: MuseNoiseCipherState
    private let recvCipher: MuseNoiseCipherState
    private var nextStreamId: Int64 = 1
    private var dead = false
    private var assemblies: [Int64: Assembly] = [:]

    public init(send: MuseNoiseCipherState, recv: MuseNoiseCipherState) {
        self.sendCipher = send
        self.recvCipher = recv
    }

    public var isDead: Bool { dead }

    private func guarded<T>(_ body: () throws -> T) throws -> T {
        if dead { throw MuseNoiseError.transportDead }
        do {
            return try body()
        } catch {
            dead = true
            throw error
        }
    }

    public func encryptRequest(_ req: MuseNoiseHttpRequest) throws -> (streamId: Int64, frames: [Data]) {
        if req.body.count > Self.maxChunkSize * Self.maxChunks {
            throw MuseNoiseError.payloadTooLarge
        }
        let streamId = nextStreamId
        var app = MusePbWriter()
        app.string(1, req.verb)
        app.string(2, req.path)
        for (k, v) in req.headers {
            var h = MusePbWriter()
            h.string(1, k)
            h.string(2, v)
            app.data(3, h.finish())
        }
        if !req.body.isEmpty {
            app.data(4, req.body)
        }
        app.bool(5, true)

        var sf = MusePbWriter()
        sf.int64(1, streamId)
        sf.data(2, app.finish())
        let frames = try wrap(service: req.service, serviceFrame: sf.finish())
        nextStreamId += 1
        return (streamId, frames)
    }

    public func encryptReset(service: MuseNoiseService = .daemon, streamId: Int64, reason: String = "") throws -> [Data] {
        var reset = MusePbWriter()
        reset.uint(1, 1) // CANCELLED
        if !reason.isEmpty {
            reset.string(2, reason)
        }
        var sf = MusePbWriter()
        sf.int64(1, streamId)
        sf.data(5, reset.finish())
        return try wrap(service: service, serviceFrame: sf.finish())
    }

    private func wrap(service: MuseNoiseService, serviceFrame: Data) throws -> [Data] {
        var sr = MusePbWriter()
        if service.rawValue != 0 {
            sr.uint(1, service.rawValue)
        }
        sr.data(2, serviceFrame)
        let payload = sr.finish()
        let total = max(1, (payload.count + Self.maxChunkSize - 1) / Self.maxChunkSize)
        if total > Self.maxChunks {
            throw MuseNoiseError.payloadTooLarge
        }
        return try guarded {
            let chunkId = Int64.random(in: Int64.min...Int64.max)
            let bytes = [UInt8](payload)
            var out: [Data] = []
            out.reserveCapacity(total)
            for i in 0..<total {
                let start = i * Self.maxChunkSize
                let end = min(start + Self.maxChunkSize, bytes.count)
                let part = start < end ? Data(bytes[start..<end]) : Data()
                var nf = MusePbWriter()
                nf.int64(1, chunkId)
                nf.uint(2, UInt64(i))
                nf.uint(3, UInt64(total))
                nf.data(4, part)
                let encrypted = try sendCipher.encryptWithAd(Data(), plaintext: nf.finish())
                out.append(encrypted)
            }
            return out
        }
    }

    public func decrypt(_ encryptedMessage: Data) throws -> MuseNoiseInboundFrame? {
        try guarded {
            let plain = try recvCipher.decryptWithAd(Data(), ciphertext: encryptedMessage)
            let nf = try musePbDecode(plain)
            let chunkId = Int64(bitPattern: musePbGet(nf, 1)?.intValue ?? 0)
            let index = Int(musePbGet(nf, 2)?.intValue ?? 0)
            let total = Int(musePbGet(nf, 3)?.intValue ?? 1)
            let payload = musePbGet(nf, 4)?.bytesValue ?? Data()

            guard total >= 1, total <= Self.maxChunks, index >= 0, index < total else {
                throw MuseNoiseError.badChunkHeader
            }

            let whole: Data
            if total == 1 {
                whole = payload
            } else {
                let now = Date().timeIntervalSince1970
                assemblies = assemblies.filter { now - $0.value.createdAt <= 60 }
                var asm = assemblies[chunkId]
                if asm == nil {
                    if assemblies.count >= 16 { throw MuseNoiseError.tooManyAssemblies }
                    asm = Assembly(total: total, chunks: [:], bytes: 0, createdAt: now)
                }
                guard var current = asm, current.total == total, current.chunks[index] == nil else {
                    throw MuseNoiseError.inconsistentChunks
                }
                current.bytes += payload.count
                if current.bytes > Self.maxAssemblyBytes {
                    throw MuseNoiseError.assemblyExceededBudget
                }
                current.chunks[index] = payload
                if current.chunks.count < total {
                    assemblies[chunkId] = current
                    return nil
                }
                assemblies.removeValue(forKey: chunkId)
                var merged = Data(capacity: current.bytes)
                for i in 0..<total {
                    if let part = current.chunks[i] {
                        merged.append(part)
                    }
                }
                whole = merged
            }

            let srFields = try musePbDecode(whole)
            guard let respBytes = musePbGet(srFields, 1)?.bytesValue, !respBytes.isEmpty else {
                throw MuseNoiseError.emptyServiceResponse
            }
            let sf = try musePbDecode(respBytes)
            let streamId = Int64(bitPattern: musePbGet(sf, 1)?.intValue ?? 0)

            if let rBytes = musePbGet(sf, 3)?.bytesValue {
                let f = try musePbDecode(rBytes)
                let status = Int(musePbGet(f, 1)?.intValue ?? 0)
                let headers = decodeHeaders(f, field: 2)
                let body = musePbGet(f, 3)?.bytesValue ?? Data()
                let endBody = (musePbGet(f, 4)?.intValue ?? 0) != 0
                return .response(streamId: streamId, status: status, headers: headers, body: body, endBody: endBody)
            }
            if let bcBytes = musePbGet(sf, 4)?.bytesValue {
                let f = try musePbDecode(bcBytes)
                let data = musePbGet(f, 1)?.bytesValue ?? Data()
                let endBody = (musePbGet(f, 2)?.intValue ?? 0) != 0
                return .bodyChunk(streamId: streamId, data: data, endBody: endBody)
            }
            if let rsBytes = musePbGet(sf, 5)?.bytesValue {
                let f = try musePbDecode(rsBytes)
                let code = Int(musePbGet(f, 1)?.intValue ?? 0)
                let reason = String(data: musePbGet(f, 2)?.bytesValue ?? Data(), encoding: .utf8) ?? ""
                return .reset(streamId: streamId, code: code, reason: reason)
            }
            if musePbGet(sf, 2) != nil {
                throw MuseNoiseError.unexpectedServerRequest
            }
            return nil
        }
    }

    private func decodeHeaders(_ fields: [MusePbField], field: Int) -> [(String, String)] {
        var out: [(String, String)] = []
        for f in fields where f.field == field {
            guard let raw = f.bytesValue, let hf = try? musePbDecode(raw) else { continue }
            let k = String(data: musePbGet(hf, 1)?.bytesValue ?? Data(), encoding: .utf8) ?? ""
            let v = String(data: musePbGet(hf, 2)?.bytesValue ?? Data(), encoding: .utf8) ?? ""
            out.append((k, v))
        }
        return out
    }
}
