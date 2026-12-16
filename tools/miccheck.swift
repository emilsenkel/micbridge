import AVFoundation
import CoreAudio
import Foundation

// Records N seconds from a named input device and prints the peak level.
// Usage: miccheck <device-name> <seconds> [out.caf]
// peak 0.0 means digital silence, usually a missing microphone permission.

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

let args = CommandLine.arguments
guard args.count >= 3, let secs = Double(args[2]) else {
    print("usage: miccheck <device-name> <seconds> [out.caf]")
    exit(2)
}
guard let id = deviceID(named: args[1]) else {
    print("no audio device named \(args[1])")
    exit(1)
}

let engine = AVAudioEngine()
let input = engine.inputNode
var dev = id
AudioUnitSetProperty(input.audioUnit!, kAudioOutputUnitProperty_CurrentDevice,
                     kAudioUnitScope_Global, 0, &dev, UInt32(MemoryLayout<UInt32>.size))
let f = input.inputFormat(forBus: 0)
guard f.sampleRate > 0, f.channelCount > 0 else {
    print("device \(args[1]) is not usable as input")
    exit(1)
}
print("device:", args[1], "format:", f.sampleRate, f.channelCount)

var file: AVAudioFile?
if args.count >= 4 {
    file = try? AVAudioFile(forWriting: URL(fileURLWithPath: args[3]), settings: f.settings)
}
var peak: Float = 0
input.installTap(onBus: 0, bufferSize: 1024, format: f) { buf, _ in
    if let file { try? file.write(from: buf) }
    if let d = buf.floatChannelData {
        for c in 0..<Int(buf.format.channelCount) {
            for i in 0..<Int(buf.frameLength) { peak = max(peak, abs(d[c][i])) }
        }
    }
}
try! engine.start()
Thread.sleep(forTimeInterval: secs)
print("peak:", peak)
