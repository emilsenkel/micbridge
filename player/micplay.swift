import AVFoundation
import CoreAudio
import Foundation
import Darwin

// Plays raw PCM (s16le, 48 kHz, mono) from stdin into the output device named
// by the first argument (default: the system default output).
//
// Built on AUHAL directly with a bounded ring buffer: memory is a few MB and
// stays flat however long the stream runs. The old AVAudioEngine version
// queued a new pair of buffers per chunk in AVAudioPlayerNode and grew to
// several GB over a day.

func log(_ s: String) {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
}

func findOutputDevice(named name: String) -> AudioObjectID? {
    var size: UInt32 = 0
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                         mScope: kAudioObjectPropertyScopeGlobal,
                                         mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    let n = Int(size) / MemoryLayout<AudioObjectID>.size
    var ids = [AudioObjectID](repeating: 0, count: n)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    for id in ids {
        var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams,
                                                mScope: kAudioObjectPropertyScopeOutput,
                                                mElement: kAudioObjectPropertyElementMain)
        var ssize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &ssize) == noErr, ssize > 0 else { continue }
        var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName,
                                           mScope: kAudioObjectPropertyScopeGlobal,
                                           mElement: kAudioObjectPropertyElementMain)
        var cf: CFString = "" as CFString
        var s = UInt32(MemoryLayout<CFString>.size)
        _ = withUnsafeMutablePointer(to: &cf) { AudioObjectGetPropertyData(id, &a, 0, nil, &s, $0) }
        if (cf as String) == name { return id }
    }
    return nil
}

// Fixed-size planar ring buffer, written by the stdin thread, read by the
// realtime render callback. Holds at most one second of audio.
final class RingBuffer {
    let channels: Int
    let capacity: Int
    private let base: UnsafeMutablePointer<Float>
    private var readIndex = 0
    private var writeIndex = 0
    private var fill = 0
    private let lock = NSLock()
    private(set) var dropped = 0
    private(set) var underruns = 0

    init(channels: Int, capacity: Int) {
        self.channels = channels
        self.capacity = capacity
        self.base = UnsafeMutablePointer<Float>.allocate(capacity: channels * capacity)
        self.base.initialize(repeating: 0, count: channels * capacity)
    }

    deinit { base.deallocate() }

    var buffered: Int { lock.lock(); defer { lock.unlock() }; return fill }

    func push(_ buf: AVAudioPCMBuffer) {
        guard let data = buf.floatChannelData else { return }
        let frames = Int(buf.frameLength)
        guard frames > 0 else { return }
        lock.lock()
        defer { lock.unlock() }
        let free = capacity - fill
        if frames > free {
            let drop = frames - free
            readIndex = (readIndex + drop) % capacity
            fill -= drop
            dropped += drop
        }
        for c in 0..<channels {
            let src = data[min(c, Int(buf.format.channelCount) - 1)]
            var w = writeIndex
            var done = 0
            while done < frames {
                let take = min(frames - done, capacity - w)
                (base + c * capacity + w).update(from: src + done, count: take)
                done += take
                w = (w + take) % capacity
            }
        }
        writeIndex = (writeIndex + frames) % capacity
        fill += frames
    }

    func render(frames: Int, into ioData: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let abl = UnsafeMutableAudioBufferListPointer(ioData)
        lock.lock()
        let n = min(frames, fill)
        for (c, buffer) in abl.enumerated() {
            guard let raw = buffer.mData else { continue }
            let dst = raw.assumingMemoryBound(to: Float.self)
            if n > 0 {
                let srcCh = min(c, channels - 1)
                var r = readIndex
                var done = 0
                while done < n {
                    let take = min(n - done, capacity - r)
                    (dst + done).update(from: base + srcCh * capacity + r, count: take)
                    done += take
                    r = (r + take) % capacity
                }
            }
            if n < frames {
                (dst + n).update(repeating: 0, count: frames - n)
            }
        }
        readIndex = (readIndex + n) % capacity
        fill -= n
        if n < frames { underruns += 1 }
        lock.unlock()
        return noErr
    }

    func snapshot() -> (buffered: Int, dropped: Int, underruns: Int) {
        lock.lock()
        defer { lock.unlock() }
        return (fill, dropped, underruns)
    }
}

let ringRef: RingBuffer

// MARK: - AUHAL setup

var desc = AudioComponentDescription(componentType: kAudioUnitType_Output,
                                     componentSubType: kAudioUnitSubType_HALOutput,
                                     componentManufacturer: kAudioUnitManufacturer_Apple,
                                     componentFlags: 0,
                                     componentFlagsMask: 0)
guard let comp = AudioComponentFindNext(nil, &desc) else {
    log("micplay: no HAL output unit")
    exit(1)
}
var unitOpt: AudioUnit?
guard AudioComponentInstanceNew(comp, &unitOpt) == noErr, let unit = unitOpt else {
    log("micplay: cannot create HAL output unit")
    exit(1)
}

var enable: UInt32 = 1
AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0,
                     &enable, UInt32(MemoryLayout<UInt32>.size))
var disable: UInt32 = 0
AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1,
                     &disable, UInt32(MemoryLayout<UInt32>.size))

if CommandLine.arguments.count > 1 {
    let name = CommandLine.arguments[1]
    guard let id = findOutputDevice(named: name) else {
        log("micplay: no audio device named \(name)")
        exit(1)
    }
    var dev = id
    AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                         &dev, UInt32(MemoryLayout<UInt32>.size))
    log("micplay: output -> \(name) (\(id))")
}

var deviceFormat = AudioStreamBasicDescription()
var fmtSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
guard AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0,
                           &deviceFormat, &fmtSize) == noErr, deviceFormat.mSampleRate > 0 else {
    log("micplay: cannot read device format")
    exit(1)
}
let channels = max(1, Int(deviceFormat.mChannelsPerFrame))
let sampleRate = deviceFormat.mSampleRate

var clientFormat = AudioStreamBasicDescription()
clientFormat.mSampleRate = sampleRate
clientFormat.mFormatID = kAudioFormatLinearPCM
clientFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved
clientFormat.mBytesPerPacket = 4
clientFormat.mFramesPerPacket = 1
clientFormat.mBytesPerFrame = 4
clientFormat.mChannelsPerFrame = UInt32(channels)
clientFormat.mBitsPerChannel = 32
AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                     &clientFormat, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))

var maxFrames: UInt32 = 0
var maxSize = UInt32(MemoryLayout<UInt32>.size)
AudioUnitGetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0,
                     &maxFrames, &maxSize)
if maxFrames == 0 { maxFrames = 1024 }

let ringCapacity = max(Int(maxFrames) * 8, Int(sampleRate))
let ring = RingBuffer(channels: channels, capacity: ringCapacity)
ringRef = ring

var callback = AURenderCallbackStruct(
    inputProc: { refCon, _, _, _, frames, ioData -> OSStatus in
        guard let ioData else { return noErr }
        let r = Unmanaged<RingBuffer>.fromOpaque(refCon).takeUnretainedValue()
        return r.render(frames: Int(frames), into: ioData)
    },
    inputProcRefCon: Unmanaged.passUnretained(ring).toOpaque())
AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                     &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size))

guard AudioUnitInitialize(unit) == noErr, AudioOutputUnitStart(unit) == noErr else {
    log("micplay: cannot start audio unit")
    exit(1)
}
log("micplay: 48k mono -> \(Int(sampleRate)) Hz \(channels) ch, ring \(ringCapacity) frames")

// MARK: - stdin -> ring

let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                             channels: 1, interleaved: true)!
var outDesc = clientFormat
guard let outFormat = AVAudioFormat(streamDescription: &outDesc),
      let conv = AVAudioConverter(from: inFormat, to: outFormat) else {
    log("micplay: cannot build converter")
    exit(1)
}

let readBytes = 4096
guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat,
                                  frameCapacity: AVAudioFrameCount(readBytes / 2)),
      let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat,
                                   frameCapacity: AVAudioFrameCount(max(readBytes, Int(maxFrames) * 2))) else {
    log("micplay: cannot allocate buffers")
    exit(1)
}

let fd = FileHandle.standardInput.fileDescriptor
var carry: UInt8? = nil
var lastData = Date()
var lastStats = Date()
var nextStats = Date().addingTimeInterval(30)
var totalBytes = 0

func feed(_ frames: AVAudioFrameCount) {
    inBuf.frameLength = frames
    var fed = false
    while true {
        outBuf.frameLength = 0
        var err: NSError?
        let status = conv.convert(to: outBuf, error: &err) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return inBuf
        }
        if outBuf.frameLength > 0 { ring.push(outBuf) }
        if status == .haveData { continue }
        break
    }
}

while true {
    var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
    let ready = poll(&pfd, 1, 1000)
    if ready == 0 {
        // No data for a second: if nothing is buffered the stream is dead,
        // exit so the supervising loop reconnects instead of leaking.
        if ring.snapshot().buffered == 0 && Date().timeIntervalSince(lastData) > 5 {
            log("micplay: stream stalled, exiting")
            break
        }
        continue
    }
    if ready < 0 {
        if errno == EINTR { continue }
        log("micplay: poll failed (\(errno))")
        break
    }
    let n = read(fd, inBuf.int16ChannelData![0] + (carry == nil ? 0 : 1), readBytes - (carry == nil ? 0 : 1))
    if n <= 0 { break }
    lastData = Date()
    totalBytes += n
    var dst = inBuf.int16ChannelData![0]
    if let c = carry {
        dst[0] = Int16(bitPattern: UInt16(c) | (UInt16(UInt8(truncatingIfNeeded: Int(dst[0]))) << 8))
        dst += 1
    }
    let bytes = n
    carry = bytes % 2 == 1 ? UInt8(truncatingIfNeeded: UnsafeRawPointer(dst).load(fromByteOffset: bytes - 1, as: UInt8.self)) : nil
    let frames = bytes / 2
    if frames > 0 { feed(AVAudioFrameCount(frames)) }

    if Date() >= nextStats {
        let s = ring.snapshot()
        let secs = Date().timeIntervalSince(lastStats)
        log(String(format: "micplay: %.0fs in, buffered %d, dropped %d, underruns %d, %.0f kB/s",
                   Date().timeIntervalSince(lastData) + secs, s.buffered, s.dropped, s.underruns,
                   Double(totalBytes) / 1024 / max(secs, 1)))
        lastStats = Date()
        totalBytes = 0
        nextStats = Date().addingTimeInterval(30)
    }
}

AudioOutputUnitStop(unit)
AudioUnitUninitialize(unit)
log("micplay: stdin closed")
