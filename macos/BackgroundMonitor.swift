import AVFoundation
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import VideoToolbox

/// Pure-Swift local RTSP/RTP background monitor for taskbar-only mode.
/// Connects directly to bundled go2rtc (`rtsp://127.0.0.1:<port>/<stream>`) over TCP interleaved RTP,
/// keeping Sound Alerts (G.711 PCMU/PCMA), Movement Alerts (hardware VideoToolbox H.264 -> Y-plane diff),
/// and optional background speaker playback running reliably even when the main window is closed or never opened.
final class BackgroundStreamMonitor: @unchecked Sendable {
    var onStatus: (@MainActor (_ kind: String, _ text: String) -> Void)?
    var onAudioLevel: (@MainActor (_ level: Double) -> Void)?
    var onMotionLevel: (@MainActor (_ level: Double) -> Void)?
    var onConnected: (@MainActor () -> Void)?

    private let ioQueue = DispatchQueue(label: "com.lionelo.babyline.bgmonitor.io", qos: .utility)
    private let configLock = NSLock()

    // Protected by `configLock`
    private var running = false
    private var sessionToken: UInt64 = 0
    private var targetPort: UInt16 = 8554
    private var targetStream: String = ""
    private var audioPlaybackEnabled = false
    private var audioVolume: Float = 0.85
    private var motionEnabled = false
    private var activeSocketFD: Int32 = -1

    // Audio playback engine (accessed on `ioQueue` + protected setters)
    private let audioBufferLock = NSLock()
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var audioFormat: AVAudioFormat?
    private var audioEngineRunning = false
    private var pendingAudioBuffers: Int = 0
    private var currentSampleRate: Double = 8000

    // Audio metering state (`ioQueue` only)
    private var audioSqSum: Double = 0
    private var audioSampleCount: Int = 0
    private var smoothedAudioLevel: Double = 0

    // VideoToolbox H.264 decode & 64x36 Y-plane motion state (`ioQueue` only)
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDesc: CMVideoFormatDescription?
    private var vtSession: VTDecompressionSession?
    private var waitingForIDR = true
    private var fuBuffer = Data()
    private var fuActive = false
    private var currentAuTimestamp: UInt32?
    private var currentAuNals: [Data] = []
    private var lastMotionSampleTime: CFTimeInterval = 0
    private var prevLuma: [UInt8]?
    private var smoothedMotion: Double = 0

    private static let ulawTable: [Float] = {
        (0..<256).map { raw in
            let u = ~UInt8(raw)
            let sign: Float = (u & 0x80) != 0 ? -1.0 : 1.0
            let exponent = Int((u >> 4) & 0x07)
            let mantissa = Int(u & 0x0F)
            let sample = ((mantissa << 3) + 0x84) << exponent
            let pcm = Float(sample - 0x84) * sign
            return max(-1.0, min(1.0, pcm / 32768.0))
        }
    }()

    private static let alawTable: [Float] = {
        (0..<256).map { raw in
            let a = UInt8(raw) ^ 0x55
            let sign: Float = (a & 0x80) != 0 ? 1.0 : -1.0
            let exponent = Int((a >> 4) & 0x07)
            let mantissa = Int(a & 0x0F)
            let sample: Int
            if exponent == 0 {
                sample = (mantissa << 4) + 8
            } else {
                sample = ((mantissa << 4) + 0x108) << (exponent - 1)
            }
            return max(-1.0, min(1.0, (Float(sample) * sign) / 32768.0))
        }
    }()

    deinit {
        stop()
    }

    var isRunning: Bool {
        configLock.withLock { running }
    }

    func start(
        rtspPort: UInt16,
        streamName: String,
        playAudio: Bool,
        volumePercent: Double,
        detectMotion: Bool
    ) {
        let token: UInt64 = configLock.withLock {
            sessionToken &+= 1
            running = true
            targetPort = rtspPort
            targetStream = streamName
            audioPlaybackEnabled = playAudio
            audioVolume = Float(max(0, min(100, volumePercent)) / 100.0)
            motionEnabled = detectMotion
            if activeSocketFD >= 0 {
                shutdown(activeSocketFD, SHUT_RDWR)
            }
            return sessionToken
        }

        ioQueue.async { [weak self] in
            self?.runLoop(token: token)
        }
    }

    func stop() {
        configLock.withLock {
            sessionToken &+= 1
            running = false
            if activeSocketFD >= 0 {
                shutdown(activeSocketFD, SHUT_RDWR)
            }
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            self.teardownDecoder()
            self.teardownAudioEngine()
            self.resetMeters()
        }
    }

    func updateAudio(playAudio: Bool, volumePercent: Double) {
        let vol = Float(max(0, min(100, volumePercent)) / 100.0)
        configLock.withLock {
            audioPlaybackEnabled = playAudio
            audioVolume = vol
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            if playAudio && vol > 0.001 {
                self.audioEngine?.mainMixerNode.outputVolume = vol
            } else {
                self.teardownAudioEngine()
            }
        }
    }

    func updateMotionDetection(enabled: Bool) {
        configLock.withLock {
            motionEnabled = enabled
        }
        ioQueue.async { [weak self] in
            guard let self else { return }
            if !enabled {
                self.teardownDecoder()
                self.prevLuma = nil
                self.smoothedMotion = 0
                self.publishMotion(0)
            } else {
                self.waitingForIDR = true
                self.prevLuma = nil
            }
        }
    }

    // MARK: - Main RTSP Loop (`ioQueue`)

    private func isTokenCurrent(_ token: UInt64) -> Bool {
        configLock.withLock { running && sessionToken == token }
    }

    private func runLoop(token: UInt64) {
        var retryDelay: TimeInterval = 1.5

        while isTokenCurrent(token) {
            let (port, stream) = configLock.withLock { (targetPort, targetStream) }
            guard !stream.isEmpty else {
                Thread.sleep(forTimeInterval: 0.5)
                continue
            }

            publishStatus("connecting", "Connecting…")

            do {
                try streamOnce(token: token, port: port, streamName: stream)
                retryDelay = 1.5
            } catch {
                if !isTokenCurrent(token) { break }
                NSLog("[BgMonitor] RTSP loop interrupted: %@", error.localizedDescription)
                publishStatus("error", "Reconnecting…")
            }

            teardownDecoder()
            teardownAudioEngine()
            resetMeters()

            if !isTokenCurrent(token) { break }

            // Interruptible backoff sleep
            let sleepEnd = Date().addingTimeInterval(retryDelay)
            while Date() < sleepEnd && isTokenCurrent(token) {
                Thread.sleep(forTimeInterval: 0.15)
            }
            retryDelay = min(5.0, retryDelay + 1.0)
        }
    }

    private enum AudioCodec {
        case pcmu(sampleRate: Double)
        case pcma(sampleRate: Double)
    }

    private struct TrackInfo {
        var videoControl: String?
        var audioControl: String?
        var audioCodec: AudioCodec?
        var sdpSps: Data?
        var sdpPps: Data?
    }

    private enum MonitorError: LocalizedError {
        case tcp(String)
        case rtsp(String)
        case closed

        var errorDescription: String? {
            switch self {
            case .tcp(let s): return s
            case .rtsp(let s): return s
            case .closed: return "Stream closed"
            }
        }
    }

    private func streamOnce(token: UInt64, port: UInt16, streamName: String) throws {
        let fd = try openLoopbackTCP(port: port, timeoutMs: 4000)
        configLock.withLock { activeSocketFD = fd }
        defer {
            configLock.withLock {
                if activeSocketFD == fd { activeSocketFD = -1 }
            }
            close(fd)
        }

        let baseURL = "rtsp://127.0.0.1:\(port)/\(streamName)"
        var cseq = 1
        var rxBuf = Data()

        // 1. DESCRIBE (go2rtc may take up to ~12s on cold Tuya WebRTC connect)
        let descReq = "DESCRIBE \(baseURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nAccept: application/sdp\r\nUser-Agent: BabylineMonitor/1.3\r\n\r\n"
        cseq += 1
        try writeAll(fd, data: Data(descReq.utf8))
        let descResp = try readRTSPResponse(fd, buffer: &rxBuf, token: token, timeoutSec: 18.0)
        guard descResp.statusCode == 200 else {
            throw MonitorError.rtsp("DESCRIBE failed (HTTP \(descResp.statusCode))")
        }

        let tracks = parseSDP(descResp.body, baseURL: baseURL)
        guard tracks.videoControl != nil || tracks.audioControl != nil else {
            throw MonitorError.rtsp("No supported video/audio tracks in SDP")
        }
        if let sps = tracks.sdpSps { spsData = sps }
        if let pps = tracks.sdpPps { ppsData = pps }

        var sessionId: String?
        var videoChannel: UInt8?
        var audioChannel: UInt8?
        var nextChannel: UInt8 = 0

        func setupTrack(_ controlURL: String) throws -> UInt8 {
            let ch = nextChannel
            nextChannel += 2
            var req = "SETUP \(controlURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nTransport: RTP/AVP/TCP;unicast;interleaved=\(ch)-\(ch + 1)\r\n"
            if let sessionId {
                req += "Session: \(sessionId)\r\n"
            }
            req += "\r\n"
            cseq += 1
            try writeAll(fd, data: Data(req.utf8))
            let resp = try readRTSPResponse(fd, buffer: &rxBuf, token: token, timeoutSec: 8.0)
            guard resp.statusCode == 200 else {
                throw MonitorError.rtsp("SETUP failed (\(resp.statusCode))")
            }
            if sessionId == nil, let rawSess = resp.headers["session"] {
                sessionId = rawSess.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces)
            }
            // Respect server-assigned interleaved channel if echoed back
            if let transport = resp.headers["transport"],
               let range = transport.range(of: "interleaved=") {
                let tail = transport[range.upperBound...]
                let digits = tail.prefix { $0.isNumber }
                if let parsed = UInt8(digits) {
                    return parsed
                }
            }
            return ch
        }

        if let vCtrl = tracks.videoControl {
            videoChannel = try setupTrack(vCtrl)
        }
        if let aCtrl = tracks.audioControl {
            audioChannel = try setupTrack(aCtrl)
        }

        // 3. PLAY
        var playReq = "PLAY \(baseURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nRange: npt=0.000-\r\n"
        if let sessionId {
            playReq += "Session: \(sessionId)\r\n"
        }
        playReq += "\r\n"
        cseq += 1
        try writeAll(fd, data: Data(playReq.utf8))
        let playResp = try readRTSPResponse(fd, buffer: &rxBuf, token: token, timeoutSec: 8.0)
        guard playResp.statusCode == 200 else {
            throw MonitorError.rtsp("PLAY failed (\(playResp.statusCode))")
        }

        publishStatus("live", "Live · Menu Bar")
        if let cb = onConnected {
            Task { @MainActor in cb() }
        }

        // 4. Interleaved RTP stream loop
        var lastKeepalive = Date()
        var lastMediaAt = Date()
        var chunk = [UInt8](repeating: 0, count: 16384)

        while isTokenCurrent(token) {
            // Send lightweight OPTIONS keepalive every 25s
            let now = Date()
            if now.timeIntervalSince(lastKeepalive) >= 25 {
                lastKeepalive = now
                var opt = "OPTIONS \(baseURL) RTSP/1.0\r\nCSeq: \(cseq)\r\n"
                if let sessionId { opt += "Session: \(sessionId)\r\n" }
                opt += "\r\n"
                cseq += 1
                try? writeAll(fd, data: Data(opt.utf8))
            }

            if now.timeIntervalSince(lastMediaAt) >= 15 {
                throw MonitorError.rtsp("Media timeout")
            }

            // Parse complete interleaved frames currently in `rxBuf`
            while rxBuf.count >= 4 {
                let first = rxBuf[rxBuf.startIndex]
                if first == 0x24 { // '$' TCP interleaved RTP/RTCP frame
                    let ch = rxBuf[rxBuf.startIndex + 1]
                    let len = (Int(rxBuf[rxBuf.startIndex + 2]) << 8) | Int(rxBuf[rxBuf.startIndex + 3])
                    guard rxBuf.count >= 4 + len else { break }
                    let payload = rxBuf.subdata(in: (rxBuf.startIndex + 4)..<(rxBuf.startIndex + 4 + len))
                    rxBuf.removeFirst(4 + len)

                    if let aCh = audioChannel, ch == aCh, let codec = tracks.audioCodec {
                        lastMediaAt = Date()
                        handleAudioRTP(payload, codec: codec)
                    } else if let vCh = videoChannel, ch == vCh {
                        lastMediaAt = Date()
                        if configLock.withLock({ motionEnabled }) {
                            handleVideoRTP(payload)
                        }
                    }
                } else {
                    // Embedded RTSP reply (e.g. OPTIONS 200 OK) — consume through \r\n\r\n
                    if let hdrEnd = rxBuf.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
                        let hdrData = rxBuf.subdata(in: rxBuf.startIndex..<hdrEnd.lowerBound)
                        let cl = parseContentLength(hdrData)
                        let total = hdrEnd.upperBound - rxBuf.startIndex + cl
                        guard rxBuf.count >= total else { break }
                        rxBuf.removeFirst(total)
                    } else if let dollar = rxBuf.firstIndex(of: 0x24), rxBuf.count > 2048 {
                        rxBuf.removeFirst(dollar - rxBuf.startIndex)
                    } else {
                        break
                    }
                }
            }

            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, 400)
            if ready < 0 {
                if errno == EINTR { continue }
                throw MonitorError.tcp("poll failed")
            }
            if ready == 0 { continue }

            let n = recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                rxBuf.append(chunk, count: n)
            } else if n == 0 {
                throw MonitorError.closed
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                throw MonitorError.tcp("recv failed")
            }
        }
    }

    // MARK: - RTP Audio (G.711 PCMU/PCMA -> Sound Level + Optional Speaker Playback)

    private func handleAudioRTP(_ rtp: Data, codec: AudioCodec) {
        guard let payload = stripRTPHeader(rtp), !payload.isEmpty else { return }

        let sampleRate: Double
        let table: [Float]
        switch codec {
        case .pcmu(let sr):
            sampleRate = sr
            table = Self.ulawTable
        case .pcma(let sr):
            sampleRate = sr
            table = Self.alawTable
        }

        let count = payload.count
        var samples = [Float](repeating: 0, count: count)
        var sq: Double = 0
        payload.withUnsafeBytes { raw in
            guard let ptr = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<count {
                let s = table[Int(ptr[i])]
                samples[i] = s
                sq += Double(s) * Double(s)
            }
        }

        audioSqSum += sq
        audioSampleCount += count

        // Report audio meter roughly every ~110ms (matching player.html cadence)
        let windowSamples = max(320, Int(sampleRate * 0.11))
        if audioSampleCount >= windowSamples {
            let rms = sqrt(audioSqSum / Double(audioSampleCount))
            audioSqSum = 0
            audioSampleCount = 0

            let rawLevel: Double
            if rms <= 0.0005 || !rms.isFinite {
                rawLevel = 0
            } else {
                let db = 20.0 * log10(rms)
                let norm = (db + 52.0) / 48.0
                rawLevel = max(0, min(100, (norm * 100.0).rounded()))
            }

            smoothedAudioLevel = rawLevel >= smoothedAudioLevel
                ? (smoothedAudioLevel * 0.35 + rawLevel * 0.65).rounded()
                : (smoothedAudioLevel * 0.65 + rawLevel * 0.35).rounded()

            publishAudio(smoothedAudioLevel)
        }

        let (playAudio, vol) = configLock.withLock { (audioPlaybackEnabled, audioVolume) }
        if playAudio && vol > 0.001 {
            enqueuePlaybackSamples(samples, sampleRate: sampleRate, volume: vol)
        }
    }

    private func enqueuePlaybackSamples(_ samples: [Float], sampleRate: Double, volume: Float) {
        if audioEngine == nil || !audioEngineRunning || abs(currentSampleRate - sampleRate) > 1 {
            setupAudioEngine(sampleRate: sampleRate, volume: volume)
        }
        guard let player = playerNode, let fmt = audioFormat, audioEngineRunning else { return }
        audioEngine?.mainMixerNode.outputVolume = volume

        // Cap queued buffers (~160ms max) so background audio stays low-latency
        let queued = audioBufferLock.withLock { pendingAudioBuffers }
        if queued > 8 {
            return
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(samples.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        if let ch0 = buffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    ch0.update(from: base, count: samples.count)
                }
            }
        }
        audioBufferLock.withLock { pendingAudioBuffers += 1 }
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.audioBufferLock.withLock {
                if self.pendingAudioBuffers > 0 { self.pendingAudioBuffers -= 1 }
            }
        }
        if !player.isPlaying {
            player.play()
        }
    }

    private func setupAudioEngine(sampleRate: Double, volume: Float) {
        teardownAudioEngine()
        guard let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false) else {
            return
        }
        let engine = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: fmt)
        engine.mainMixerNode.outputVolume = volume
        do {
            try engine.start()
            node.play()
            audioEngine = engine
            playerNode = node
            audioFormat = fmt
            currentSampleRate = sampleRate
            audioEngineRunning = true
            audioBufferLock.withLock { pendingAudioBuffers = 0 }
        } catch {
            NSLog("[BgMonitor] AVAudioEngine start failed: %@", error.localizedDescription)
        }
    }

    private func teardownAudioEngine() {
        audioEngineRunning = false
        playerNode?.stop()
        audioEngine?.stop()
        playerNode = nil
        audioEngine = nil
        audioFormat = nil
        audioBufferLock.withLock { pendingAudioBuffers = 0 }
    }

    // MARK: - RTP Video (H.264 RFC 6184 -> Hardware VideoToolbox -> 64x36 Y-Plane Motion Diff)

    private func handleVideoRTP(_ rtp: Data) {
        guard rtp.count >= 12 else { return }
        let ts = (UInt32(rtp[rtp.startIndex + 4]) << 24)
            | (UInt32(rtp[rtp.startIndex + 5]) << 16)
            | (UInt32(rtp[rtp.startIndex + 6]) << 8)
            | UInt32(rtp[rtp.startIndex + 7])
        let marker = (rtp[rtp.startIndex + 1] & 0x80) != 0

        guard let payload = stripRTPHeader(rtp), !payload.isEmpty else { return }

        if let prevTs = currentAuTimestamp, prevTs != ts, !currentAuNals.isEmpty {
            decodeAccessUnit(currentAuNals)
            currentAuNals.removeAll(keepingCapacity: true)
        }
        currentAuTimestamp = ts

        let header = payload[payload.startIndex]
        let nalType = header & 0x1F

        if nalType >= 1 && nalType <= 23 {
            fuActive = false
            handleCompleteNAL(payload)
        } else if nalType == 24 { // STAP-A
            fuActive = false
            var idx = payload.startIndex + 1
            while idx + 2 <= payload.endIndex {
                let sz = (Int(payload[idx]) << 8) | Int(payload[idx + 1])
                idx += 2
                guard sz > 0, idx + sz <= payload.endIndex else { break }
                handleCompleteNAL(payload.subdata(in: idx..<(idx + sz)))
                idx += sz
            }
        } else if nalType == 28, payload.count >= 2 { // FU-A
            let fuHdr = payload[payload.startIndex + 1]
            let isStart = (fuHdr & 0x80) != 0
            let isEnd = (fuHdr & 0x40) != 0
            let origType = fuHdr & 0x1F
            let fragment = payload.subdata(in: (payload.startIndex + 2)..<payload.endIndex)

            if isStart {
                fuBuffer.removeAll(keepingCapacity: true)
                fuBuffer.append((header & 0xE0) | origType)
                fuBuffer.append(fragment)
                fuActive = true
            } else if fuActive {
                fuBuffer.append(fragment)
            }

            if isEnd && fuActive {
                fuActive = false
                let nal = fuBuffer
                fuBuffer = Data()
                handleCompleteNAL(nal)
            }
        }

        if marker && !currentAuNals.isEmpty {
            decodeAccessUnit(currentAuNals)
            currentAuNals.removeAll(keepingCapacity: true)
        }
    }

    private func handleCompleteNAL(_ nal: Data) {
        guard !nal.isEmpty else { return }
        let nalType = nal[nal.startIndex] & 0x1F
        switch nalType {
        case 7: // SPS
            if spsData != nal {
                spsData = nal
                rebuildDecoderIfReady()
            }
        case 8: // PPS
            if ppsData != nal {
                ppsData = nal
                rebuildDecoderIfReady()
            }
        case 5: // IDR keyframe
            if vtSession == nil { rebuildDecoderIfReady() }
            waitingForIDR = false
            currentAuNals.append(nal)
        case 1: // Non-IDR slice
            if !waitingForIDR {
                currentAuNals.append(nal)
            }
        default:
            break
        }
    }

    private func rebuildDecoderIfReady() {
        guard let sps = spsData, let pps = ppsData else { return }
        teardownDecoder()

        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsPtr = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return -1
                }
                let ptrs: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: ptrs,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        guard status == noErr, let format = desc else { return }

        let destAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        var session: VTDecompressionSession?
        let vtStatus = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: format,
            decoderSpecification: nil,
            imageBufferAttributes: destAttrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard vtStatus == noErr, let created = session else { return }
        formatDesc = format
        vtSession = created
        waitingForIDR = true
    }

    private func decodeAccessUnit(_ nals: [Data]) {
        guard let session = vtSession, let format = formatDesc, !nals.isEmpty else { return }

        var totalBytes = 0
        for nal in nals { totalBytes += 4 + nal.count }

        var avcc = Data(capacity: totalBytes)
        for nal in nals {
            var beLen = UInt32(nal.count).bigEndian
            withUnsafeBytes(of: &beLen) { avcc.append(contentsOf: $0) }
            avcc.append(nal)
        }

        var blockBuf: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: 0,
            blockBufferOut: &blockBuf
        )
        guard createStatus == kCMBlockBufferNoErr, let block = blockBuf else { return }

        let replaceStatus = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: avcc.count
            )
        }
        guard replaceStatus == kCMBlockBufferNoErr else { return }

        var sampleBuf: CMSampleBuffer?
        var sampleSize = avcc.count
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuf
        )
        guard sbStatus == noErr, let sample = sampleBuf else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldSampleMotion = (now - lastMotionSampleTime) >= 0.25

        var infoFlags = VTDecodeInfoFlags()
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sample,
            flags: [],
            infoFlagsOut: &infoFlags
        ) { [weak self] status, _, imageBuffer, _, _ in
            guard status == noErr, shouldSampleMotion, let self, let pb = imageBuffer else { return }
            self.lastMotionSampleTime = now
            self.evaluateMotion(from: pb)
        }
        if decodeStatus != noErr {
            waitingForIDR = true
        }
    }

    /// Samples a 64x36 grayscale grid directly from the NV12 Y-plane (identical math to `player.html`).
    private func evaluateMotion(from pixelBuffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let w = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let h = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        guard w >= 16, h >= 16, let base = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else {
            return
        }

        let ptr = base.assumingMemoryBound(to: UInt8.self)
        let gridW = 64
        let gridH = 36
        let totalPixels = gridW * gridH
        var cur = [UInt8](repeating: 0, count: totalPixels)

        // 4x4 box-filtered sampling per cell to suppress single-pixel IR night-vision grain
        // (matching canvas drawImage downsampling in player.html)
        let cellW = max(1, w / gridW)
        let cellH = max(1, h / gridH)
        let stepX = max(1, cellW / 4)
        let stepY = max(1, cellH / 4)

        for gy in 0..<gridH {
            let y0 = (gy * h) / gridH
            let yEnd = min(h, y0 + cellH)
            let outRow = gy * gridW
            for gx in 0..<gridW {
                let x0 = (gx * w) / gridW
                let xEnd = min(w, x0 + cellW)
                var sum = 0
                var count = 0
                var sy = y0
                while sy < yEnd {
                    let rowOffset = sy * bytesPerRow
                    var sx = x0
                    while sx < xEnd {
                        sum += Int(ptr[rowOffset + sx])
                        count += 1
                        sx += stepX
                    }
                    sy += stepY
                }
                cur[outRow + gx] = count > 0 ? UInt8(sum / count) : 0
            }
        }

        guard let prev = prevLuma, prev.count == totalPixels else {
            prevLuma = cur
            return
        }

        var changed = 0
        for i in 0..<totalPixels {
            let diff = Int(cur[i]) - Int(prev[i])
            if diff > 20 || diff < -20 {
                changed += 1
            }
        }
        prevLuma = cur

        let ratio = Double(changed) / Double(totalPixels)
        let rawScore: Double = ratio > 0.65
            ? 0
            : min(100.0, (sqrt(ratio / 0.18) * 100.0).rounded())

        smoothedMotion = rawScore >= smoothedMotion
            ? (smoothedMotion * 0.35 + rawScore * 0.65).rounded()
            : (smoothedMotion * 0.65 + rawScore * 0.35).rounded()

        publishMotion(smoothedMotion)
    }

    private func teardownDecoder() {
        if let session = vtSession {
            VTDecompressionSessionInvalidate(session)
            vtSession = nil
        }
        formatDesc = nil
        waitingForIDR = true
        fuBuffer.removeAll(keepingCapacity: false)
        fuActive = false
        currentAuTimestamp = nil
        currentAuNals.removeAll(keepingCapacity: false)
    }

    private func resetMeters() {
        audioSqSum = 0
        audioSampleCount = 0
        smoothedAudioLevel = 0
        prevLuma = nil
        smoothedMotion = 0
        publishAudio(0)
        publishMotion(0)
    }

    // MARK: - RTP & RTSP Parsing Helpers

    private func stripRTPHeader(_ rtp: Data) -> Data? {
        guard rtp.count >= 12 else { return nil }
        let b0 = rtp[rtp.startIndex]
        let hasPadding = (b0 & 0x20) != 0
        let hasExtension = (b0 & 0x10) != 0
        let csrcCount = Int(b0 & 0x0F)

        var offset = 12 + csrcCount * 4
        guard offset <= rtp.count else { return nil }

        if hasExtension {
            guard offset + 4 <= rtp.count else { return nil }
            let extWords = (Int(rtp[rtp.startIndex + offset + 2]) << 8) | Int(rtp[rtp.startIndex + offset + 3])
            offset += 4 + extWords * 4
            guard offset <= rtp.count else { return nil }
        }

        var end = rtp.count
        if hasPadding {
            let pad = Int(rtp[rtp.endIndex - 1])
            guard pad > 0, end - pad >= offset else { return nil }
            end -= pad
        }

        return rtp.subdata(in: (rtp.startIndex + offset)..<(rtp.startIndex + end))
    }

    private func parseSDP(_ sdp: String, baseURL: String) -> TrackInfo {
        var info = TrackInfo()
        enum Section { case none, video, audio }
        var section: Section = .none
        var videoIsH264 = false

        func resolveControl(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("rtsp://") { return trimmed }
            let sep = baseURL.hasSuffix("/") ? "" : "/"
            return baseURL + sep + trimmed
        }

        for rawLine in sdp.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("m=video") {
                section = .video
                videoIsH264 = false
            } else if line.hasPrefix("m=audio") {
                section = .audio
            } else if line.hasPrefix("m=") {
                section = .none
            } else if line.hasPrefix("a=rtpmap:") {
                let lower = line.lowercased()
                if section == .video && lower.contains("h264/") {
                    videoIsH264 = true
                } else if section == .audio {
                    if let range = lower.range(of: "pcmu/") {
                        let sr = Double(lower[range.upperBound...].split(separator: "/").first ?? "8000") ?? 8000
                        info.audioCodec = .pcmu(sampleRate: sr)
                    } else if let range = lower.range(of: "pcma/") {
                        let sr = Double(lower[range.upperBound...].split(separator: "/").first ?? "8000") ?? 8000
                        info.audioCodec = .pcma(sampleRate: sr)
                    }
                }
            } else if line.hasPrefix("a=fmtp:") && section == .video {
                if let range = line.range(of: "sprop-parameter-sets=") {
                    let rest = line[range.upperBound...]
                    let val = rest.split(separator: ";").first.map(String.init) ?? ""
                    let parts = val.split(separator: ",")
                    if parts.count >= 2 {
                        info.sdpSps = Data(base64Encoded: String(parts[0]))
                        info.sdpPps = Data(base64Encoded: String(parts[1]))
                    }
                }
            } else if line.hasPrefix("a=control:") {
                let ctrl = String(line.dropFirst("a=control:".count))
                if section == .video && videoIsH264 {
                    info.videoControl = resolveControl(ctrl)
                } else if section == .audio && info.audioCodec != nil {
                    info.audioControl = resolveControl(ctrl)
                }
            }
        }
        return info
    }

    private struct RTSPResponse {
        let statusCode: Int
        let headers: [String: String]
        let body: String
    }

    private func parseContentLength(_ headerData: Data) -> Int {
        let text = String(decoding: headerData, as: UTF8.self)
        for line in text.components(separatedBy: "\r\n") {
            let lower = line.lowercased()
            if lower.hasPrefix("content-length:") {
                return Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        return 0
    }

    private func readRTSPResponse(_ fd: Int32, buffer: inout Data, token: UInt64, timeoutSec: TimeInterval) throws -> RTSPResponse {
        let deadline = Date().addingTimeInterval(timeoutSec)
        let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        var chunk = [UInt8](repeating: 0, count: 4096)

        while true {
            guard isTokenCurrent(token) else { throw MonitorError.closed }
            if let range = buffer.range(of: sep) {
                let hdrData = buffer.subdata(in: buffer.startIndex..<range.lowerBound)
                let cl = parseContentLength(hdrData)
                let total = (range.upperBound - buffer.startIndex) + cl
                if buffer.count >= total {
                    let bodyData = cl > 0 ? buffer.subdata(in: range.upperBound..<(buffer.startIndex + total)) : Data()
                    buffer.removeFirst(total)

                    let hdrStr = String(decoding: hdrData, as: UTF8.self)
                    let lines = hdrStr.components(separatedBy: "\r\n")
                    let statusParts = (lines.first ?? "").split(separator: " ")
                    let code = statusParts.count >= 2 ? (Int(statusParts[1]) ?? 500) : 500
                    var headers: [String: String] = [:]
                    for line in lines.dropFirst() {
                        if let colon = line.firstIndex(of: ":") {
                            let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                            let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                            headers[k] = v
                        }
                    }
                    return RTSPResponse(statusCode: code, headers: headers, body: String(decoding: bodyData, as: UTF8.self))
                }
            }

            let remainingMs = Int32(deadline.timeIntervalSinceNow * 1000)
            guard remainingMs > 0 else {
                throw MonitorError.rtsp("Timed out waiting for RTSP response")
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, min(300, remainingMs))
            if ready < 0 {
                if errno == EINTR { continue }
                throw MonitorError.tcp("poll failed")
            }
            if ready == 0 { continue }
            let n = recv(fd, &chunk, chunk.count, 0)
            if n > 0 {
                buffer.append(chunk, count: n)
            } else if n == 0 {
                throw MonitorError.closed
            } else if errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR {
                throw MonitorError.tcp("recv failed")
            }
        }
    }

    // MARK: - Loopback TCP Helpers

    private func openLoopbackTCP(port: UInt16, timeoutMs: Int32) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MonitorError.tcp("socket() failed") }

        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc != 0 && errno != EINPROGRESS {
            close(fd)
            throw MonitorError.tcp("connect() failed")
        }
        if rc != 0 {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            guard poll(&pfd, 1, timeoutMs) > 0 else {
                close(fd)
                throw MonitorError.tcp("connect() timeout")
            }
            var soErr: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soLen)
            guard soErr == 0 else {
                close(fd)
                throw MonitorError.tcp("connect() refused")
            }
        }
        return fd
    }

    private func writeAll(_ fd: Int32, data: Data) throws {
        var offset = 0
        let total = data.count
        let deadline = Date().addingTimeInterval(3.0)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            while offset < total {
                let remaining = max(10, Int32(deadline.timeIntervalSinceNow * 1000))
                if deadline <= Date() { throw MonitorError.tcp("write timeout") }
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                guard poll(&pfd, 1, remaining) > 0 else { throw MonitorError.tcp("write poll timeout") }
                let sent = Darwin.send(fd, base.advanced(by: offset), total - offset, 0)
                if sent > 0 {
                    offset += sent
                } else if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                    continue
                } else {
                    throw MonitorError.tcp("send failed")
                }
            }
        }
    }

    // MARK: - MainActor Callbacks

    private func publishStatus(_ kind: String, _ text: String) {
        guard let cb = onStatus else { return }
        Task { @MainActor in cb(kind, text) }
    }

    private func publishAudio(_ level: Double) {
        guard let cb = onAudioLevel else { return }
        Task { @MainActor in cb(level) }
    }

    private func publishMotion(_ level: Double) {
        guard let cb = onMotionLevel else { return }
        Task { @MainActor in cb(level) }
    }
}
