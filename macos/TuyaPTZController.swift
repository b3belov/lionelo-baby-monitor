import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import Security

enum PTZDirection: String, Sendable {
    case up
    case right
    case down
    case left

    /// Standard Tuya IPC DP 119 (`ptz_control`) enum values.
    var tuyaCode: String {
        switch self {
        case .up: return "0"
        case .right: return "2"
        case .down: return "4"
        case .left: return "6"
        }
    }

    var inverted: PTZDirection {
        switch self {
        case .up: return .down
        case .down: return .up
        case .left: return .right
        case .right: return .left
        }
    }

    var label: String {
        switch self {
        case .up: return "Up"
        case .right: return "Right"
        case .down: return "Down"
        case .left: return "Left"
        }
    }
}

enum PTZStatus: Sendable, Equatable {
    case idle
    case connecting
    case ready(ip: String)
    case moving(direction: PTZDirection, ip: String)
    case error(String)

    var summaryText: String {
        switch self {
        case .idle:
            return "Local Wi-Fi · Ready"
        case .connecting:
            return "Connecting on local Wi-Fi…"
        case .ready(let ip):
            return "Local Wi-Fi · \(ip)"
        case .moving(let dir, _):
            return "Moving \(dir.label)…"
        case .error(let msg):
            return msg
        }
    }
}

private enum PTZError: LocalizedError {
    case missingCredentials
    case authFailed(String)
    case rsaFailed
    case noLocalKey
    case unsupportedPtz
    case lanNotFound
    case tcpFailed(String)
    case handshakeFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingCredentials:
            return "Sign in to Tuya Smart first."
        case .authFailed(let msg):
            return msg
        case .rsaFailed:
            return "Could not encrypt Tuya login payload."
        case .noLocalKey:
            return "Camera did not provide a local control key."
        case .unsupportedPtz:
            return "This camera does not report pan/tilt support."
        case .lanNotFound:
            return "Camera not found on local Wi-Fi."
        case .tcpFailed(let msg):
            return msg
        case .handshakeFailed(let msg):
            return msg
        }
    }
}

private struct TuyaLoginTokenResp: Decodable {
    struct Result: Decodable {
        let token: String
        let pbKey: String
    }
    let success: Bool
    let result: Result?
    let errorMsg: String?
    let msg: String?
}

private struct TuyaLoginResp: Decodable {
    let success: Bool
    let errorMsg: String?
    let msg: String?
}

private struct TuyaJarvisConfigResp: Decodable {
    struct Result: Decodable {
        let localKey: String?
        let supportsPtz: Bool?
    }
    let success: Bool
    let result: Result?
    let msg: String?
}

/// Pure-Swift Tuya v3.4 local LAN TCP (port 6668) PTZ controller.
/// Fetches `localKey` from the user's existing Tuya Smart session (HTTPS only, without disturbing
/// go2rtc's MQTT/WebRTC stream) and sends instant local DP 119 (`ptz_control`) / DP 116 (`ptz_stop`).
final class TuyaPTZController: @unchecked Sendable {
    var onStatusChange: (@MainActor (PTZStatus) -> Void)?

    private let queue = DispatchQueue(label: "com.lionelo.babyline.ptz", qos: .userInitiated)
    private let stateLock = NSLock()

    private var cachedKeys: [String: (localKey: Data, supportsPtz: Bool)] = [:]
    private var cachedIPs: [String: String] = [:]

    // Active Tuya v3.4 TCP session (accessed exclusively on `queue`)
    private var activeDeviceId: String?
    private var activeIP: String?
    private var sockFD: Int32 = -1
    private var sessionKey: Data?
    private var seqNo: UInt32 = 1
    private var idleCloseWork: DispatchWorkItem?
    private var safetyStopWork: DispatchWorkItem?
    private var isCurrentlyMoving = false
    private var activeMoveToken: UInt64 = 0

    private static let v34VersionHeader = Data([0x33, 0x2e, 0x34, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

    deinit {
        disconnect()
    }

    func resetCache() {
        stateLock.lock()
        cachedKeys.removeAll()
        cachedIPs.removeAll()
        stateLock.unlock()
        disconnect()
        publishStatus(.idle)
    }

    func disconnect() {
        queue.async { [weak self] in
            guard let self else { return }
            self.cancelSafetyStop()
            if self.isCurrentlyMoving {
                self.sendStopIfConnected()
                self.isCurrentlyMoving = false
            }
            self.closeSocket()
        }
    }

    /// Pre-warms `localKey`, LAN IP, and v3.4 session when opening the Pan/Tilt popover.
    func prepare(credentials: TuyaStreamCredentials?) {
        guard let credentials else {
            publishStatus(.error("Sign in to Tuya Smart first"))
            return
        }
        publishStatus(.connecting)
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let ip = try await self.connectWithRediscovery(credentials: credentials)
                self.publishStatus(.ready(ip: ip))
            } catch {
                self.publishStatus(.error(error.localizedDescription))
            }
        }
    }

    func startMove(_ direction: PTZDirection, inverted: Bool, credentials: TuyaStreamCredentials?) {
        guard let credentials else {
            publishStatus(.error("Sign in to Tuya Smart first"))
            return
        }
        let effective = inverted ? direction.inverted : direction

        stateLock.lock()
        activeMoveToken &+= 1
        let token = activeMoveToken
        stateLock.unlock()

        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let (localKey, ip) = try await self.resolveTarget(credentials: credentials, allowCachedIP: true)
                // If user already released before connection completed, do not start moving
                if self.currentMoveToken() != token { return }

                var connectedIP = ip
                do {
                    try await self.runOnQueue {
                        if self.currentMoveToken() != token { return }
                        do {
                            try self.ensureConnected(deviceId: credentials.deviceId, ip: ip, localKey: localKey)
                            try self.sendControlNew(dpsJSON: "{\"119\":\"\(effective.tuyaCode)\"}")
                        } catch {
                            // Retry once on a fresh TCP handshake if an idle socket was closed by the camera
                            self.closeSocket()
                            try self.ensureConnected(deviceId: credentials.deviceId, ip: ip, localKey: localKey)
                            try self.sendControlNew(dpsJSON: "{\"119\":\"\(effective.tuyaCode)\"}")
                        }
                        self.isCurrentlyMoving = true
                        self.scheduleSafetyStop()
                        self.scheduleIdleDisconnect()
                    }
                } catch {
                    // Cached IP may be stale after DHCP lease change — rediscover once via UDP 6667
                    self.clearCachedIP(for: credentials.deviceId)
                    let (freshKey, freshIP) = try await self.resolveTarget(credentials: credentials, allowCachedIP: false)
                    if self.currentMoveToken() != token { return }
                    connectedIP = freshIP
                    try await self.runOnQueue {
                        if self.currentMoveToken() != token { return }
                        self.closeSocket()
                        try self.ensureConnected(deviceId: credentials.deviceId, ip: freshIP, localKey: freshKey)
                        try self.sendControlNew(dpsJSON: "{\"119\":\"\(effective.tuyaCode)\"}")
                        self.isCurrentlyMoving = true
                        self.scheduleSafetyStop()
                        self.scheduleIdleDisconnect()
                    }
                }
                if self.currentMoveToken() == token {
                    self.publishStatus(.moving(direction: direction, ip: connectedIP))
                }
            } catch {
                self.clearCachedIP(for: credentials.deviceId)
                self.publishStatus(.error(error.localizedDescription))
            }
        }
    }

    private func connectWithRediscovery(credentials: TuyaStreamCredentials) async throws -> String {
        let (localKey, ip) = try await resolveTarget(credentials: credentials, allowCachedIP: true)
        do {
            try await runOnQueue {
                try self.ensureConnected(deviceId: credentials.deviceId, ip: ip, localKey: localKey)
            }
            return ip
        } catch {
            clearCachedIP(for: credentials.deviceId)
            let (freshKey, freshIP) = try await resolveTarget(credentials: credentials, allowCachedIP: false)
            try await runOnQueue {
                self.closeSocket()
                try self.ensureConnected(deviceId: credentials.deviceId, ip: freshIP, localKey: freshKey)
            }
            return freshIP
        }
    }

    func stopMove(credentials: TuyaStreamCredentials?) {
        stateLock.lock()
        activeMoveToken &+= 1
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            self.cancelSafetyStop()
            guard self.sockFD >= 0, self.sessionKey != nil else {
                self.isCurrentlyMoving = false
                return
            }
            self.sendStopIfConnected()
            self.isCurrentlyMoving = false
            self.scheduleIdleDisconnect()
            if let ip = self.activeIP {
                self.publishStatus(.ready(ip: ip))
            }
        }
    }

    // MARK: - Target Resolution (localKey + LAN IP)

    private func currentMoveToken() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeMoveToken
    }

    private func clearCachedIP(for deviceId: String) {
        stateLock.lock()
        cachedIPs.removeValue(forKey: deviceId)
        stateLock.unlock()
        UserDefaults.standard.removeObject(forKey: "PTZLastIP_\(deviceId)")
    }

    private func resolveTarget(credentials: TuyaStreamCredentials, allowCachedIP: Bool) async throws -> (Data, String) {
        // 1. Resolve localKey (cached in memory per deviceId)
        let (cachedKey, memIP) = stateLock.withLock {
            (cachedKeys[credentials.deviceId], cachedIPs[credentials.deviceId])
        }

        let localKey: Data
        if let cachedKey {
            guard cachedKey.supportsPtz else { throw PTZError.unsupportedPtz }
            localKey = cachedKey.localKey
        } else {
            let fetched = try await fetchLocalKey(credentials: credentials)
            stateLock.withLock {
                cachedKeys[credentials.deviceId] = fetched
            }
            guard fetched.supportsPtz else { throw PTZError.unsupportedPtz }
            localKey = fetched.localKey
        }

        // 2. Resolve LAN IP (memory cache -> UserDefaults hint -> UDP 6667 scan)
        if allowCachedIP {
            if let memIP, !memIP.isEmpty {
                return (localKey, memIP)
            }
            if let savedIP = UserDefaults.standard.string(forKey: "PTZLastIP_\(credentials.deviceId)"),
               !savedIP.isEmpty {
                stateLock.withLock {
                    cachedIPs[credentials.deviceId] = savedIP
                }
                return (localKey, savedIP)
            }
        }

        let devices = await Go2RtcManager.discoverLanDevices(timeoutSeconds: 3.5)
        if let matched = devices.first(where: { $0.deviceId == credentials.deviceId }), !matched.ip.isEmpty {
            stateLock.withLock {
                cachedIPs[credentials.deviceId] = matched.ip
            }
            UserDefaults.standard.set(matched.ip, forKey: "PTZLastIP_\(credentials.deviceId)")
            return (localKey, matched.ip)
        }
        throw PTZError.lanNotFound
    }

    private func countryCode(for regionHost: String) -> String {
        switch regionHost {
        case "protect-eu.ismartlife.me", "protect-we.ismartlife.me": return "EU"
        case "protect-us.ismartlife.me", "protect-ue.ismartlife.me": return "AZ"
        case "protect.ismartlife.me": return "AY"
        case "protect-in.ismartlife.me": return "IN"
        case "protect-sg.ismartlife.me": return "SG"
        default: return "EU"
        }
    }

    private func fetchLocalKey(credentials: TuyaStreamCredentials) async throws -> (localKey: Data, supportsPtz: Bool) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let host = credentials.regionHost
        let continent = countryCode(for: host)
        var cookieJar: [String: String] = [:]

        func postJSON<T: Decodable>(_ path: String, payload: [String: Any]) async throws -> T {
            guard let url = URL(string: "https://\(host)\(path)") else {
                throw PTZError.authFailed("Invalid Tuya region host.")
            }
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.setValue("*/*", forHTTPHeaderField: "Accept")
            req.setValue("https://\(host)", forHTTPHeaderField: "Origin")
            if !cookieJar.isEmpty {
                let header = cookieJar.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                req.setValue(header, forHTTPHeaderField: "Cookie")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw PTZError.authFailed("Invalid HTTP response from Tuya.")
            }
            guard http.statusCode == 200 else {
                throw PTZError.authFailed("Tuya API \(path) returned HTTP \(http.statusCode).")
            }
            if let fields = http.allHeaderFields as? [String: String] {
                for cookie in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
                    cookieJar[cookie.name] = cookie.value
                }
            }
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw PTZError.authFailed("Unexpected response format from \(path).")
            }
        }

        // 1. Fetch login token & RSA public key
        let tokResp: TuyaLoginTokenResp = try await postJSON(
            "/api/login/token",
            payload: ["countryCode": continent, "username": credentials.email, "isUid": false]
        )
        guard tokResp.success, let tok = tokResp.result else {
            throw PTZError.authFailed(tokResp.errorMsg ?? tokResp.msg ?? "Tuya login token failed.")
        }

        // 2. RSA-PKCS1v15 encrypt lowercase hex MD5(password)
        let md5Hex = Insecure.MD5.hash(data: Data(credentials.password.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        let encryptedHex = try encryptPasswordRSA(md5Hex: md5Hex, spkiBase64: tok.pbKey)

        // 3. Authenticate HTTPS session (does NOT connect MQTT, so live WebRTC is untouched)
        let isEmail = credentials.email.contains("@")
        var loginPayload: [String: Any] = [
            "countryCode": continent,
            "passwd": encryptedHex,
            "token": tok.token,
            "ifencrypt": 1,
            "options": "{\"group\":1}"
        ]
        if isEmail {
            loginPayload["email"] = credentials.email
        } else {
            loginPayload["mobile"] = credentials.email
        }
        let loginResp: TuyaLoginResp = try await postJSON(
            isEmail ? "/api/private/email/login" : "/api/private/phone/login",
            payload: loginPayload
        )
        guard loginResp.success else {
            throw PTZError.authFailed(loginResp.errorMsg ?? loginResp.msg ?? "Tuya authentication failed.")
        }

        // 4. Fetch jarvis/config for localKey + supportsPtz
        var traceBytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, traceBytes.count, &traceBytes)
        let traceId = traceBytes.map { String(format: "%02x", $0) }.joined()
        let jarvis: TuyaJarvisConfigResp = try await postJSON(
            "/api/jarvis/config",
            payload: ["devId": credentials.deviceId, "clientTraceId": traceId]
        )
        guard jarvis.success, let result = jarvis.result,
              let keyStr = result.localKey, !keyStr.isEmpty else {
            throw PTZError.noLocalKey
        }
        let keyData = Data(keyStr.utf8)
        guard keyData.count == 16 else { throw PTZError.noLocalKey }
        return (keyData, result.supportsPtz ?? true)
    }

    private func encryptPasswordRSA(md5Hex: String, spkiBase64: String) throws -> String {
        let cleaned = spkiBase64
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: " ", with: "")
        guard let der = Data(base64Encoded: cleaned) else {
            throw PTZError.rsaFailed
        }

        let attrs: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic
        ]

        var secKey: SecKey?
        var err: Unmanaged<CFError>?
        secKey = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, &err)
        if secKey == nil, let pkcs1 = stripSPKIHeader(der) {
            secKey = SecKeyCreateWithData(pkcs1 as CFData, attrs as CFDictionary, &err)
        }
        guard let publicKey = secKey else {
            throw PTZError.rsaFailed
        }

        guard let cipher = SecKeyCreateEncryptedData(
            publicKey,
            .rsaEncryptionPKCS1,
            Data(md5Hex.utf8) as CFData,
            &err
        ) as Data? else {
            throw PTZError.rsaFailed
        }
        return cipher.map { String(format: "%02x", $0) }.joined()
    }

    /// Extracts inner PKCS#1 RSAPublicKey bytes from an X.509 SubjectPublicKeyInfo DER blob if needed.
    private func stripSPKIHeader(_ spki: Data) -> Data? {
        let bytes = [UInt8](spki)
        var i = 0
        func readTLVLength(_ idx: inout Int) -> Int? {
            guard idx < bytes.count else { return nil }
            let first = Int(bytes[idx])
            idx += 1
            if first < 0x80 { return first }
            let count = first & 0x7f
            guard count > 0, count <= 4, idx + count <= bytes.count else { return nil }
            var val = 0
            for _ in 0..<count {
                val = (val << 8) | Int(bytes[idx])
                idx += 1
            }
            return val
        }
        // Outer SEQUENCE
        guard i < bytes.count, bytes[i] == 0x30 else { return nil }
        i += 1
        guard readTLVLength(&i) != nil else { return nil }
        // AlgorithmIdentifier SEQUENCE (skip)
        guard i < bytes.count, bytes[i] == 0x30 else { return nil }
        i += 1
        guard let algLen = readTLVLength(&i), i + algLen <= bytes.count else { return nil }
        i += algLen
        // BIT STRING containing PKCS#1 RSAPublicKey
        guard i < bytes.count, bytes[i] == 0x03 else { return nil }
        i += 1
        guard let bitLen = readTLVLength(&i), bitLen > 1, i + bitLen <= bytes.count else { return nil }
        guard bytes[i] == 0x00 else { return nil } // unused bits byte
        return Data(bytes[(i + 1)..<(i + bitLen)])
    }

    // MARK: - Tuya v3.4 Local TCP Session (`queue` only)

    private func runOnQueue(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try work()
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func ensureConnected(deviceId: String, ip: String, localKey: Data) throws {
        if sockFD >= 0, sessionKey != nil, activeDeviceId == deviceId, activeIP == ip {
            // Drain any stale unread bytes and check peer hasn't closed socket
            if isSocketHealthy(sockFD) {
                return
            }
            closeSocket()
        } else {
            closeSocket()
        }

        let fd = try openTCP(ip: ip, port: 6668, timeoutMs: 1800)
        sockFD = fd
        activeDeviceId = deviceId
        activeIP = ip
        seqNo = 1

        do {
            // 1. SESS_KEY_NEG_START (0x03): 16-byte random localNonce
            var localNonceBytes = [UInt8](repeating: 0, count: 16)
            guard SecRandomCopyBytes(kSecRandomDefault, 16, &localNonceBytes) == errSecSuccess else {
                throw PTZError.handshakeFailed("Random nonce generation failed.")
            }
            let localNonce = Data(localNonceBytes)
            try writeAll(fd, data: packV34(seq: nextSeq(), cmd: 0x03, payload: localNonce, key: localKey))

            // 2. SESS_KEY_NEG_RESP (0x04): remoteNonce (16B) + HMAC(localKey, localNonce) (32B)
            let resp = try readPacket(fd, key: localKey, timeoutMs: 2200)
            guard resp.cmd == 0x04, resp.retCode == 0, resp.macOk, resp.decrypted.count >= 48 else {
                throw PTZError.handshakeFailed("Camera rejected local v3.4 handshake.")
            }
            let remoteNonce = resp.decrypted.subdata(in: 0..<16)
            let receivedHmac = resp.decrypted.subdata(in: 16..<48)
            guard receivedHmac == hmacSHA256(key: localKey, data: localNonce) else {
                throw PTZError.handshakeFailed("Local key verification failed.")
            }

            // 3. SESS_KEY_NEG_FINISH (0x05): HMAC(localKey, remoteNonce)
            let finishMac = hmacSHA256(key: localKey, data: remoteNonce)
            try writeAll(fd, data: packV34(seq: nextSeq(), cmd: 0x05, payload: finishMac, key: localKey))

            // 4. Derive 16-byte sessionKey = AES-128-ECB-NoPad(localKey, localNonce XOR remoteNonce)
            var xored = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 {
                xored[i] = localNonceBytes[i] ^ remoteNonce[i]
            }
            sessionKey = try aes128ECB(data: Data(xored), key: localKey, encrypt: true, pkcs7: false)
            scheduleIdleDisconnect()
        } catch {
            closeSocket()
            throw error
        }
    }

    private func sendControlNew(dpsJSON: String) throws {
        guard sockFD >= 0, let key = sessionKey else {
            throw PTZError.tcpFailed("Not connected to camera.")
        }
        let ts = Int(Date().timeIntervalSince1970)
        let json = "{\"protocol\":5,\"t\":\(ts),\"data\":{\"dps\":\(dpsJSON)}}"
        var plain = Self.v34VersionHeader
        plain.append(contentsOf: json.utf8)
        let pkt = try packV34(seq: nextSeq(), cmd: 0x0d, payload: plain, key: key)
        try writeAll(sockFD, data: pkt)
        drainIncomingBriefly(sockFD, timeoutMs: 40)
    }

    private func sendStopIfConnected() {
        guard sockFD >= 0, sessionKey != nil else { return }
        try? sendControlNew(dpsJSON: "{\"116\":true}")
    }

    private func nextSeq() -> UInt32 {
        let current = seqNo
        seqNo &+= 1
        return current
    }

    private func scheduleIdleDisconnect() {
        idleCloseWork?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isCurrentlyMoving else { return }
            self.closeSocket()
        }
        idleCloseWork = item
        queue.asyncAfter(deadline: .now() + 25.0, execute: item)
    }

    private func scheduleSafetyStop() {
        cancelSafetyStop()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrentlyMoving else { return }
            self.sendStopIfConnected()
            self.isCurrentlyMoving = false
            if let ip = self.activeIP {
                self.publishStatus(.ready(ip: ip))
            }
        }
        safetyStopWork = item
        queue.asyncAfter(deadline: .now() + 8.0, execute: item)
    }

    private func cancelSafetyStop() {
        safetyStopWork?.cancel()
        safetyStopWork = nil
    }

    private func closeSocket() {
        idleCloseWork?.cancel()
        idleCloseWork = nil
        if sockFD >= 0 {
            close(sockFD)
            sockFD = -1
        }
        sessionKey = nil
    }

    // MARK: - Low-level Socket Helpers (`queue` only)

    private func openTCP(ip: String, port: UInt16, timeoutMs: Int32) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw PTZError.tcpFailed("Could not open local socket.")
        }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &addr.sin_addr) == 1 else {
            close(fd)
            throw PTZError.tcpFailed("Invalid camera IP address.")
        }

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 && errno != EINPROGRESS {
            close(fd)
            throw PTZError.tcpFailed("Could not reach camera at \(ip).")
        }

        if rc != 0 {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&pfd, 1, timeoutMs)
            guard ready > 0 else {
                close(fd)
                throw PTZError.tcpFailed("Timed out reaching camera at \(ip).")
            }
            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
            guard soErr == 0 else {
                close(fd)
                throw PTZError.tcpFailed("Camera refused local connection at \(ip).")
            }
        }
        return fd
    }

    private func isSocketHealthy(_ fd: Int32) -> Bool {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN | POLLERR | POLLHUP), revents: 0)
        let ready = poll(&pfd, 1, 0)
        if ready < 0 { return false }
        if (pfd.revents & Int16(POLLERR | POLLHUP | POLLNVAL)) != 0 { return false }
        if (pfd.revents & Int16(POLLIN)) != 0 {
            var buf = [UInt8](repeating: 0, count: 1024)
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return false }
        }
        return true
    }

    private func drainIncomingBriefly(_ fd: Int32, timeoutMs: Int32) {
        var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        if poll(&pfd, 1, timeoutMs) > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
            var buf = [UInt8](repeating: 0, count: 2048)
            _ = recv(fd, &buf, buf.count, 0)
        }
    }

    private func writeAll(_ fd: Int32, data: Data) throws {
        var offset = 0
        let total = data.count
        let deadline = Date().addingTimeInterval(2.0)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < total {
                let remaining = max(10, Int32(deadline.timeIntervalSinceNow * 1000))
                if deadline <= Date() {
                    throw PTZError.tcpFailed("Timed out sending command to camera.")
                }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let ready = poll(&pfd, 1, remaining)
                guard ready > 0 else {
                    throw PTZError.tcpFailed("Timed out sending command to camera.")
                }
                let sent = Darwin.send(fd, base.advanced(by: offset), total - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                    continue
                } else {
                    throw PTZError.tcpFailed("Lost local connection to camera.")
                }
            }
        }
    }

    private func readExact(_ fd: Int32, count: Int, deadline: Date) throws -> Data {
        var out = Data(capacity: count)
        var chunk = [UInt8](repeating: 0, count: min(4096, max(64, count)))
        while out.count < count {
            let remainingMs = Int32(deadline.timeIntervalSinceNow * 1000)
            guard remainingMs > 0 else {
                throw PTZError.tcpFailed("Timed out waiting for camera response.")
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            guard ready > 0 else {
                throw PTZError.tcpFailed("Timed out waiting for camera response.")
            }
            let want = min(chunk.count, count - out.count)
            let n = recv(fd, &chunk, want, 0)
            if n > 0 {
                out.append(chunk, count: n)
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                continue
            } else {
                throw PTZError.tcpFailed("Camera closed local connection.")
            }
        }
        return out
    }

    private struct V34Packet {
        let cmd: UInt32
        let retCode: UInt32
        let macOk: Bool
        let decrypted: Data
    }

    private func readPacket(_ fd: Int32, key: Data, timeoutMs: Int32) throws -> V34Packet {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000.0)
        let header = try readExact(fd, count: 16, deadline: deadline)
        let prefix = readUInt32BE(header, at: 0)
        guard prefix == 0x000055AA else {
            throw PTZError.handshakeFailed("Unexpected local packet header.")
        }
        let cmd = readUInt32BE(header, at: 8)
        let bodyLen = Int(readUInt32BE(header, at: 12))
        guard bodyLen >= 40, bodyLen <= 65536 else {
            throw PTZError.handshakeFailed("Unexpected local packet length.")
        }
        let rest = try readExact(fd, count: bodyLen, deadline: deadline)
        var full = Data(capacity: 16 + bodyLen)
        full.append(header)
        full.append(rest)

        let retCode = readUInt32BE(rest, at: 0)
        let encEnd = bodyLen - 36
        let encrypted = rest.subdata(in: 4..<encEnd)
        let mac = rest.subdata(in: encEnd..<(bodyLen - 4))
        let signedSlice = full.subdata(in: 0..<(16 + encEnd))
        let macOk = (mac == hmacSHA256(key: key, data: signedSlice))

        let decrypted: Data
        if encrypted.isEmpty {
            decrypted = Data()
        } else {
            decrypted = try aes128ECB(data: encrypted, key: key, encrypt: false, pkcs7: true)
        }
        return V34Packet(cmd: cmd, retCode: retCode, macOk: macOk, decrypted: decrypted)
    }

    // MARK: - Tuya v3.4 Crypto & Framing

    private func packV34(seq: UInt32, cmd: UInt32, payload: Data, key: Data) throws -> Data {
        let encrypted = try aes128ECB(data: payload, key: key, encrypt: true, pkcs7: true)
        let length = UInt32(encrypted.count + 32 + 4)

        var frame = Data(capacity: 16 + encrypted.count + 36)
        appendUInt32BE(&frame, 0x000055AA)
        appendUInt32BE(&frame, seq)
        appendUInt32BE(&frame, cmd)
        appendUInt32BE(&frame, length)
        frame.append(encrypted)

        let mac = hmacSHA256(key: key, data: frame)
        frame.append(mac)
        appendUInt32BE(&frame, 0x0000AA55)
        return frame
    }

    private func hmacSHA256(key: Data, data: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: symKey))
    }

    private func aes128ECB(data: Data, key: Data, encrypt: Bool, pkcs7: Bool) throws -> Data {
        var outBuf = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var outLen = 0
        var options = CCOptions(kCCOptionECBMode)
        if pkcs7 { options |= CCOptions(kCCOptionPKCS7Padding) }

        let status = key.withUnsafeBytes { keyBytes in
            data.withUnsafeBytes { inBytes in
                CCCrypt(
                    CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    options,
                    keyBytes.baseAddress,
                    key.count,
                    nil,
                    inBytes.baseAddress,
                    data.count,
                    &outBuf,
                    outBuf.count,
                    &outLen
                )
            }
        }
        guard status == kCCSuccess else {
            throw PTZError.handshakeFailed("Local AES cipher error (\(status)).")
        }
        return Data(outBuf[0..<outLen])
    }

    private func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let b0 = UInt32(data[data.startIndex + offset]) << 24
        let b1 = UInt32(data[data.startIndex + offset + 1]) << 16
        let b2 = UInt32(data[data.startIndex + offset + 2]) << 8
        let b3 = UInt32(data[data.startIndex + offset + 3])
        return b0 | b1 | b2 | b3
    }

    private func publishStatus(_ status: PTZStatus) {
        guard let handler = onStatusChange else { return }
        Task { @MainActor in
            handler(status)
        }
    }
}
