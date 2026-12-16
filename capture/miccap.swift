import AVFoundation
import Foundation

// Captures the default input device and streams raw PCM
// (s16le, 48 kHz, mono) to stdout.

let engine = AVAudioEngine()
let input = engine.inputNode
let inFormat = input.inputFormat(forBus: 0)
let outFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                             sampleRate: 48000,
                             channels: 1,
                             interleaved: true)!
let converter = AVAudioConverter(from: inFormat, to: outFormat)!

input.installTap(onBus: 0, bufferSize: 1024, format: inFormat) { buffer, _ in
    let frames = AVAudioFrameCount(Double(buffer.frameLength) * 48000.0 / inFormat.sampleRate) + 32
    guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: frames) else { return }
    var err: NSError?
    var fed = false
    converter.convert(to: out, error: &err) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true
        status.pointee = .haveData
        return buffer
    }
    guard err == nil, out.frameLength > 0 else { return }
    let data = Data(bytes: out.int16ChannelData![0], count: Int(out.frameLength) * 2)
    FileHandle.standardOutput.write(data)
}

try! engine.start()
FileHandle.standardError.write(
    "miccap: \(inFormat.sampleRate)Hz \(inFormat.channelCount)ch -> 48000Hz mono\n"
        .data(using: .utf8)!)
RunLoop.main.run()
