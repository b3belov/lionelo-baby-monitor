import CommonCrypto
import CryptoKit
import Darwin
import Foundation

struct TuyaRegion {
    let id: String
    let host: String
    let label: String
}

let allTuyaRegions: [TuyaRegion] = [
    TuyaRegion(id: "eu-central", host: "protect-eu.ismartlife.me", label: "Central Europe (protect-eu.ismartlife.me)"),
    TuyaRegion(id: "eu-east", host: "protect-we.ismartlife.me", label: "East Europe (protect-we.ismartlife.me)"),
    TuyaRegion(id: "us-west", host: "protect-us.ismartlife.me", label: "West America (protect-us.ismartlife.me)"),
    TuyaRegion(id: "us-east", host: "protect-ue.ismartlife.me", label: "East America (protect-ue.ismartlife.me)"),
    TuyaRegion(id: "india", host: "protect-in.ismartlife.me", label: "India (protect-in.ismartlife.me)"),
    TuyaRegion(id: "singapore", host: "protect-sg.ismartlife.me", label: "Singapore (protect-sg.ismartlife.me)"),
    TuyaRegion(id: "china", host: "protect.ismartlife.me", label: "China (protect.ismartlife.me)")
]

struct CameraRecord: Codable, Sendable {
    let name: String
    let slug: String
    let deviceId: String
    let region: String
    let hdStream: String
    let sdStream: String
    let rtspHd: String
    let rtspSd: String
}

struct LocalCamerasState: Codable, Sendable {
    var region: String?
    var cameras: [CameraRecord]
}

struct LanTuyaDevice: Sendable {
    let deviceId: String
    let ip: String
    let productKey: String
    let version: String
}

struct TuyaStreamCredentials: Sendable {
    let regionHost: String
    let deviceId: String
    let email: String
    let password: String
}

private struct TuyaDiscoverSource: Decodable {
    let name: String
    let url: String
}

private struct TuyaDiscoverResponse: Decodable {
    let sources: [TuyaDiscoverSource]?
}

private struct LanBeaconPayload: Decodable {
    let ip: String?
    let gwId: String?
    let productKey: String?
    let version: String?
}

enum TuyaServiceError: LocalizedError {
    case go2rtcMissing
    case go2rtcStartFailed(String)
    case invalidCredentials(String)
    case noCamerasFound

    var errorDescription: String? {
        switch self {
        case .go2rtcMissing:
            return "Bundled go2rtc binary is missing."
        case .go2rtcStartFailed(let msg):
            return "Failed to start local streamer: \(msg)"
        case .invalidCredentials(let msg):
            return msg
        case .noCamerasFound:
            return "Logged in to Tuya Smart, but no cameras were found. Make sure the camera is paired in the Tuya Smart app."
        }
    }
}

@MainActor
final class Go2RtcManager {
    let dataDir: URL
    let configURL: URL
    let stateURL: URL
    let playerStaticDir: URL
    let go2rtcBinURL: URL

    private(set) var apiPort: UInt16 = 1984
    private(set) var rtspPort: UInt16 = 8554
    private(set) var state = LocalCamerasState(region: nil, cameras: [])
    private var process: Process?
    private var expectedStop = false

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("BabylineMonitor", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)

        self.dataDir = appSupport
        self.configURL = appSupport.appendingPathComponent("go2rtc.yaml")
        self.stateURL = appSupport.appendingPathComponent(".local-cameras.json")

        let resources = Bundle.main.resourceURL ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        self.playerStaticDir = resources.appendingPathComponent("player", isDirectory: true)
        self.go2rtcBinURL = resources.appendingPathComponent("bin/go2rtc")

        self.state = loadLocalState()
    }

    var playerBaseURL: URL {
        URL(string: "http://127.0.0.1:\(apiPort)")!
    }

    func playerURL(streamName: String?) -> URL {
        var comps = URLComponents(string: "http://127.0.0.1:\(apiPort)/player.html")!
        if let streamName, !streamName.isEmpty {
            comps.queryItems = [URLQueryItem(name: "src", value: streamName)]
        }
        return comps.url!
    }

    func start() async throws {
        guard FileManager.default.isExecutableFile(atPath: go2rtcBinURL.path) else {
            throw TuyaServiceError.go2rtcMissing
        }

        apiPort = pickFreePort(preferred: 1984)
        rtspPort = pickFreePort(preferred: 8554)
        try syncConfigListenAndStaticDir()
        try launchProcess()
        try await waitForAPI()
        reconcileStatePorts()
    }

    func restart() async throws {
        stop()
        try syncConfigListenAndStaticDir()
        try launchProcess()
        try await waitForAPI()
    }

    func stop() {
        guard let proc = process else { return }
        process = nil
        expectedStop = true
        if proc.isRunning {
            proc.terminate()
            let deadline = Date().addingTimeInterval(2.0)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
        }
        expectedStop = false
    }

    // MARK: - Tuya Connect / Disconnect

    func connectTuya(email: String, password: String, requestedRegion: String, manualDeviceId: String) async throws -> LocalCamerasState {
        let allHosts = allTuyaRegions.map(\.host)
        let candidates: [String]
        if requestedRegion == "auto" {
            candidates = allHosts
        } else if allHosts.contains(requestedRegion) {
            candidates = [requestedRegion] + allHosts.filter { $0 != requestedRegion }
        } else {
            candidates = allHosts
        }

        var matchedHost: String?
        var sources: [TuyaDiscoverSource] = []
        var noCameraHost: String?
        var lastError = "Login failed. Check your Tuya Smart email and password."

        for host in candidates {
            let result = await queryGo2rtcTuya(regionHost: host, email: email, password: password)
            switch result {
            case .ok(let found) where !found.isEmpty:
                matchedHost = host
                sources = found
            case .noCameras:
                if noCameraHost == nil { noCameraHost = host }
            case .error(let msg):
                if !msg.isEmpty { lastError = msg }
            default:
                break
            }
            if matchedHost != nil { break }
        }

        if matchedHost == nil, let validHost = noCameraHost {
            var fallbackId = manualDeviceId.trimmingCharacters(in: .whitespacesAndNewlines)
            if fallbackId.isEmpty {
                let lan = await Self.discoverLanDevices(timeoutSeconds: 3.5)
                fallbackId = lan.first?.deviceId ?? ""
            }
            guard !fallbackId.isEmpty else {
                throw TuyaServiceError.noCamerasFound
            }
            var comps = URLComponents()
            comps.scheme = "tuya"
            comps.host = validHost
            comps.queryItems = [
                URLQueryItem(name: "device_id", value: fallbackId),
                URLQueryItem(name: "email", value: email),
                URLQueryItem(name: "password", value: password)
            ]
            if let urlStr = comps.url?.absoluteString {
                matchedHost = validHost
                sources = [TuyaDiscoverSource(name: "Babyline 8.4", url: urlStr)]
            }
        }

        guard let finalHost = matchedHost, !sources.isEmpty else {
            throw TuyaServiceError.invalidCredentials(
                "\(lastError)\n\nMake sure you use your Tuya Smart email & password (not Smart Life or Lionelo Smart)."
            )
        }

        var streams: [(String, String)] = []
        var cameras: [CameraRecord] = []
        var usedSlugs = Set<String>()

        for (idx, src) in sources.enumerated() {
            let parsed = URLComponents(string: src.url)
            let deviceId = parsed?.queryItems?.first(where: { $0.name == "device_id" })?.value ?? "cam_\(idx + 1)"
            var slug = slugify(src.name, fallback: "baby_cam_\(idx + 1)")
            if usedSlugs.contains(slug) { slug = "\(slug)_\(idx + 1)" }
            usedSlugs.insert(slug)

            let hdName = "\(slug)_hd"
            let sdName = "\(slug)_sd"

            var sdComps = URLComponents(string: src.url)
            var sdItems = sdComps?.queryItems ?? []
            sdItems.removeAll(where: { $0.name == "resolution" })
            sdItems.append(URLQueryItem(name: "resolution", value: "sd"))
            sdComps?.queryItems = sdItems
            let sdUrl = sdComps?.url?.absoluteString ?? (src.url + "&resolution=sd")

            streams.append((hdName, src.url))
            streams.append((sdName, sdUrl))

            cameras.append(
                CameraRecord(
                    name: src.name.isEmpty ? "Babyline 8.4" : src.name,
                    slug: slug,
                    deviceId: deviceId,
                    region: finalHost,
                    hdStream: hdName,
                    sdStream: sdName,
                    rtspHd: "rtsp://127.0.0.1:\(rtspPort)/\(hdName)",
                    rtspSd: "rtsp://127.0.0.1:\(rtspPort)/\(sdName)"
                )
            )
        }

        try writeConfig(streams: streams)
        let newState = LocalCamerasState(region: finalHost, cameras: cameras)
        try saveLocalState(newState)
        state = newState
        try await restart()
        return newState
    }

    func disconnectTuya() async throws {
        try writeConfig(streams: [])
        try? FileManager.default.removeItem(at: stateURL)
        state = LocalCamerasState(region: nil, cameras: [])
        try await restart()
    }

    func credentials(for deviceId: String) -> TuyaStreamCredentials? {
        guard let yaml = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        for (_, rawURL) in parseSavedStreams(from: yaml) {
            guard let comps = URLComponents(string: rawURL),
                  comps.scheme == "tuya",
                  let host = comps.host, !host.isEmpty else {
                continue
            }
            let items = comps.queryItems ?? []
            let id = items.first(where: { $0.name == "device_id" })?.value ?? ""
            guard id == deviceId else { continue }
            let email = items.first(where: { $0.name == "email" })?.value ?? ""
            let password = items.first(where: { $0.name == "password" })?.value ?? ""
            guard !email.isEmpty, !password.isEmpty else { continue }
            return TuyaStreamCredentials(regionHost: host, deviceId: id, email: email, password: password)
        }
        return nil
    }

    private func parseSavedStreams(from existing: String) -> [(String, String)] {
        var savedStreams: [(String, String)] = []
        var inStreams = false
        for rawLine in existing.components(separatedBy: .newlines) {
            if rawLine.trimmingCharacters(in: .whitespaces) == "streams:" {
                inStreams = true
                continue
            }
            if inStreams {
                if !rawLine.hasPrefix("  ") && !rawLine.trimmingCharacters(in: .whitespaces).isEmpty {
                    inStreams = false
                    continue
                }
                let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
                if let colon = trimmed.firstIndex(of: ":") {
                    let key = String(trimmed[..<colon]).trimmingCharacters(in: .whitespaces)
                    var val = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if val.hasPrefix("\""), val.hasSuffix("\""),
                       let data = val.data(using: .utf8),
                       let decoded = try? JSONDecoder().decode(String.self, from: data) {
                        val = decoded
                    }
                    if !key.isEmpty && !val.isEmpty {
                        savedStreams.append((key, val))
                    }
                }
            }
        }
        return savedStreams
    }

    // MARK: - Internal Helpers

    private enum TuyaQueryOutcome {
        case ok([TuyaDiscoverSource])
        case noCameras
        case error(String)
    }

    private func queryGo2rtcTuya(regionHost: String, email: String, password: String) async -> TuyaQueryOutcome {
        var comps = URLComponents(string: "http://127.0.0.1:\(apiPort)/api/tuya")!
        comps.queryItems = [
            URLQueryItem(name: "region", value: regionHost),
            URLQueryItem(name: "email", value: email),
            URLQueryItem(name: "password", value: password)
        ]
        guard let url = comps.url else { return .error("Invalid request URL") }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
            if code == 200 {
                let decoded = try JSONDecoder().decode(TuyaDiscoverResponse.self, from: data)
                return .ok(decoded.sources ?? [])
            }
            if code == 404 {
                return .noCameras
            }
            let msg = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "HTTP \(code)"
            return .error(msg)
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private func launchProcess() throws {
        let proc = Process()
        proc.executableURL = go2rtcBinURL
        proc.arguments = ["-config", configURL.path]
        proc.currentDirectoryURL = dataDir

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            if let text = String(data: data, encoding: .utf8) {
                NSLog("[go2rtc] %@", text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.expectedStop else { return }
                NSLog("[go2rtc] exited unexpectedly")
            }
        }

        do {
            try proc.run()
            process = proc
        } catch {
            throw TuyaServiceError.go2rtcStartFailed(error.localizedDescription)
        }
    }

    private func waitForAPI() async throws {
        let url = URL(string: "http://127.0.0.1:\(apiPort)/api")!
        let deadline = Date().addingTimeInterval(10.0)
        while Date() < deadline {
            do {
                let (_, resp) = try await URLSession.shared.data(from: url)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    return
                }
            } catch {
                // wait for go2rtc to finish binding
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        throw TuyaServiceError.go2rtcStartFailed("Timed out waiting for go2rtc API on 127.0.0.1:\(apiPort).")
    }

    private func yamlQuoted(_ value: String) -> String {
        var out = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": out += "\\\\"
            case "\"": out += "\\\""
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
        return out
    }

    private func buildYAML(streams: [(String, String)]) -> String {
        var lines: [String] = [
            "api:",
            "  listen: \"127.0.0.1:\(apiPort)\"",
            "  static_dir: \(yamlQuoted(playerStaticDir.path))",
            "rtsp:",
            "  listen: \"127.0.0.1:\(rtspPort)\"",
            "webrtc:",
            "  listen: \":8555\"",
            "  candidates:",
            "    - \"127.0.0.1:8555\"",
            "  filters:",
            "    networks: [udp4, tcp4]",
            "log:",
            "  level: info"
        ]
        if !streams.isEmpty {
            lines.append("streams:")
            for (name, url) in streams {
                lines.append("  \(name): \(yamlQuoted(url))")
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    private func writeConfig(streams: [(String, String)]) throws {
        let yaml = buildYAML(streams: streams)
        try yaml.write(to: configURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }

    private func syncConfigListenAndStaticDir() throws {
        if !FileManager.default.fileExists(atPath: configURL.path) {
            try writeConfig(streams: [])
            return
        }
        let existing = try String(contentsOf: configURL, encoding: .utf8)
        let savedStreams = parseSavedStreams(from: existing)
        try writeConfig(streams: savedStreams)
    }

    private func loadLocalState() -> LocalCamerasState {
        guard let data = try? Data(contentsOf: stateURL),
              let decoded = try? JSONDecoder().decode(LocalCamerasState.self, from: data) else {
            return LocalCamerasState(region: nil, cameras: [])
        }
        return decoded
    }

    private func saveLocalState(_ newState: LocalCamerasState) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(newState)
        try data.write(to: stateURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
    }

    private func reconcileStatePorts() {
        guard !state.cameras.isEmpty else { return }
        let updated = state.cameras.map { cam in
            CameraRecord(
                name: cam.name,
                slug: cam.slug,
                deviceId: cam.deviceId,
                region: cam.region,
                hdStream: cam.hdStream,
                sdStream: cam.sdStream,
                rtspHd: "rtsp://127.0.0.1:\(rtspPort)/\(cam.hdStream)",
                rtspSd: "rtsp://127.0.0.1:\(rtspPort)/\(cam.sdStream)"
            )
        }
        state.cameras = updated
    }

    private func slugify(_ input: String, fallback: String) -> String {
        let lower = input.lowercased()
        var out = ""
        var prevUnderscore = true
        for scalar in lower.unicodeScalars {
            if (scalar >= "a" && scalar <= "z") || (scalar >= "0" && scalar <= "9") {
                out.unicodeScalars.append(scalar)
                prevUnderscore = false
            } else if !prevUnderscore {
                out.append("_")
                prevUnderscore = true
            }
        }
        while out.hasSuffix("_") { out.removeLast() }
        return out.isEmpty ? fallback : out
    }

    private func isPortAvailable(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var opt: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &opt, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    private func pickFreePort(preferred: UInt16) -> UInt16 {
        if isPortAvailable(preferred) { return preferred }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return preferred }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return preferred }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let got = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        return got == 0 ? UInt16(bigEndian: addr.sin_port) : preferred
    }

    // MARK: - Passive Tuya UDP 6667 LAN Discovery

    nonisolated static func discoverLanDevices(timeoutSeconds: Double = 3.5) async -> [LanTuyaDevice] {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                cont.resume(returning: scanUdp6667(timeoutSeconds: timeoutSeconds))
            }
        }
    }

    nonisolated private static func scanUdp6667(timeoutSeconds: Double) -> [LanTuyaDevice] {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return [] }
        defer { close(fd) }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(6667).bigEndian
        addr.sin_addr.s_addr = INADDR_ANY

        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { return [] }

        let keyData = Data(Insecure.MD5.hash(data: Data("yGAdlopoPVldABfn".utf8)))
        var found: [String: LanTuyaDevice] = [:]
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        var buf = [UInt8](repeating: 0, count: 4096)

        while Date() < deadline {
            let remaining = max(0.05, deadline.timeIntervalSinceNow)
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(remaining * 1000))
            if ready <= 0 { break }

            var srcAddr = sockaddr_in()
            var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let n = withUnsafeMutablePointer(to: &srcAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, &buf, buf.count, 0, $0, &srcLen)
                }
            }
            if n < 36 { continue }
            let packet = Data(buf[0..<n])
            if let decoded = decryptTuyaBroadcast(packet, key: keyData), let gwId = decoded.gwId {
                var ipBuf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var sinAddr = srcAddr.sin_addr
                inet_ntop(AF_INET, &sinAddr, &ipBuf, socklen_t(INET_ADDRSTRLEN))
                let senderIP = String(cString: ipBuf)
                found[gwId] = LanTuyaDevice(
                    deviceId: gwId,
                    ip: decoded.ip ?? senderIP,
                    productKey: decoded.productKey ?? "",
                    version: decoded.version ?? ""
                )
            }
        }
        return Array(found.values)
    }

    nonisolated private static func decryptTuyaBroadcast(_ packet: Data, key: Data) -> LanBeaconPayload? {
        guard packet.count >= 36,
              packet[0] == 0x00, packet[1] == 0x00, packet[2] == 0x55, packet[3] == 0xAA else {
            return nil
        }
        let payload = packet.subdata(in: 20..<(packet.count - 8))
        guard !payload.isEmpty, payload.count % 16 == 0 else { return nil }

        var outBuf = [UInt8](repeating: 0, count: payload.count + kCCBlockSizeAES128)
        var outLen = 0
        let status = key.withUnsafeBytes { keyBytes in
            payload.withUnsafeBytes { inBytes in
                CCCrypt(
                    CCOperation(kCCDecrypt),
                    CCAlgorithm(kCCAlgorithmAES),
                    CCOptions(kCCOptionECBMode),
                    keyBytes.baseAddress,
                    key.count,
                    nil,
                    inBytes.baseAddress,
                    payload.count,
                    &outBuf,
                    outBuf.count,
                    &outLen
                )
            }
        }
        guard status == kCCSuccess else { return nil }
        let raw = String(decoding: outBuf[0..<outLen], as: UTF8.self)
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}") else { return nil }
        let jsonSlice = String(raw[start...end])
        return try? JSONDecoder().decode(LanBeaconPayload.self, from: Data(jsonSlice.utf8))
    }
}
