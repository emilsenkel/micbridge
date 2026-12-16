import AVFoundation
import CoreAudio
import Foundation

// Plays raw PCM (s16le, 48 kHz, mono) from stdin into the output device named
// by the first argument (default: the system default output).

func deviceID(named name: String) -> AudioObjectID? {
    var size: UInt32 = 0
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                                         mScope: kAudioObjectPropertyScopeGlobal,
                                         mElement: kAudioObjectPropertyElementMain)
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    let n = Int(size) / MemoryLayout<AudioObjectID>.size
    var ids = [AudioObjectID](repeating: 0, count: n)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    for id in ids {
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

let engine = AVAudioEngine()
let player = AVAudioPlayerNode()
engine.attach(player)
let playFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                              sampleRate: 48000,
                              channels: 1,
                              interleaved: false)!
engine.connect(player, to: engine.mainMixerNode, format: playFormat)

if CommandLine.arguments.count > 1 {
    guard let id = deviceID(named: CommandLine.arguments[1]) else {
        FileHandle.standardError.write(
            "micplay: no audio device named \(CommandLine.arguments[1])\n".data(using: .utf8)!)
        exit(1)
    }
    var dev = id
    AudioUnitSetProperty(engine.outputNode.audioUnit!,
                         kAudioOutputUnitProperty_CurrentDevice,
                         kAudioUnitScope_Global, 0, &dev,
                         UInt32(MemoryLayout<UInt32>.size))
    FileHandle.standardError.write(
        "micplay: output -> \(CommandLine.arguments[1]) (\(id))\n".data(using: .utf8)!)
}

try! engine.start()
player.play()

let inFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                             sampleRate: 48000,
                             channels: 1,
                             interleaved: true)!
let conv = AVAudioConverter(from: inFormat, to: playFormat)!
let chunk = 960 * 2
var leftover = Data()

while true {
    let data = FileHandle.standardInput.readData(ofLength: chunk)
    if data.isEmpty { break }
    leftover.append(data)
    let usable = leftover.count - leftover.count % 2
    let slice = leftover.prefix(usable)
    leftover = leftover.dropFirst(usable)
    let frames = AVAudioFrameCount(usable / 2)
    guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: frames) else { continue }
    inBuf.frameLength = frames
    _ = slice.withUnsafeBytes { raw in
        memcpy(inBuf.int16ChannelData![0], raw.baseAddress!, usable)
    }
    guard let out = AVAudioPCMBuffer(pcmFormat: playFormat, frameCapacity: frames) else { continue }
    var err: NSError?
    var fed = false
    conv.convert(to: out, error: &err) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return inBuf
    }
    if err == nil { player.scheduleBuffer(out) }
}
