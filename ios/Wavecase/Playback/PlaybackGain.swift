import AVFoundation
import MediaToolbox

/// The server computes a constant gain from both sample and true peaks. A tap
/// applies it to decoded PCM so a safely measured boost is possible as well as
/// attenuation. AVPlayer's per-instance volume only attenuates.
func playbackMix(track: AVAssetTrack, gainDB: Double) throws -> AVAudioMix? {
    guard gainDB.isFinite else { throw AudioResource.Failure.invalidResponse }
    let gain = Float(pow(10, gainDB / 20))
    guard gain.isFinite else { throw AudioResource.Failure.invalidResponse }
    if gain == 1 { return nil }

    let parameters = AVMutableAudioMixInputParameters(track: track)
    if gain < 1 {
        parameters.setVolume(gain, at: .zero)
    } else {
        parameters.audioTapProcessor = try GainTap.make(gain: gain)
    }
    let mix = AVMutableAudioMix()
    mix.inputParameters = [parameters]
    return mix
}

private final class GainTap {
    let gain: Float
    // MediaToolbox serializes the prepare and process callbacks for each tap.
    var format = AudioStreamBasicDescription()

    private init(gain: Float) { self.gain = gain }

    static func make(gain: Float) throws -> MTAudioProcessingTap {
        let context = GainTap(gain: gain)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(context).toOpaque(),
            init: { _, clientInfo, storage in
                guard let clientInfo else { return }
                storage.pointee = Unmanaged<GainTap>.fromOpaque(clientInfo).retain().toOpaque()
            },
            finalize: { tap in
                Unmanaged<GainTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, _, format in
                Unmanaged<GainTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().format = format.pointee
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, processed, flags in
                let status = MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flags, nil, processed)
                guard status == noErr else {
                    processed.pointee = 0
                    return
                }
                Unmanaged<GainTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap))
                    .takeUnretainedValue().apply(to: buffers, frames: processed.pointee)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = withExtendedLifetime(context) {
            MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        }
        guard status == noErr, let tap else { throw AudioResource.Failure.unavailable }
        return tap
    }

    private func apply(to audio: UnsafeMutablePointer<AudioBufferList>, frames: Int) {
        let flags = format.mFormatFlags
        guard format.mFormatID == kAudioFormatLinearPCM,
              flags & kAudioFormatFlagIsBigEndian == 0 else { return }
        let isFloat = flags & kAudioFormatFlagIsFloat != 0
        let isPackedSigned = flags & kAudioFormatFlagIsSignedInteger != 0 && flags & kAudioFormatFlagIsPacked != 0
        for buffer in UnsafeMutableAudioBufferListPointer(audio) {
            guard let data = buffer.mData else { continue }
            let count = frames * Int(buffer.mNumberChannels)
            if isFloat, format.mBitsPerChannel == 32 {
                let samples = data.assumingMemoryBound(to: Float.self)
                for index in 0..<min(count, Int(buffer.mDataByteSize) / MemoryLayout<Float>.stride) {
                    samples[index] *= gain
                }
            } else if isFloat, format.mBitsPerChannel == 64 {
                let samples = data.assumingMemoryBound(to: Double.self)
                for index in 0..<min(count, Int(buffer.mDataByteSize) / MemoryLayout<Double>.stride) {
                    samples[index] *= Double(gain)
                }
            } else if isPackedSigned, format.mBitsPerChannel == 16 {
                scaleIntegerSamples(Int16.self, in: data, count: min(count, Int(buffer.mDataByteSize) / 2))
            } else if isPackedSigned, format.mBitsPerChannel == 32 {
                scaleIntegerSamples(Int32.self, in: data, count: min(count, Int(buffer.mDataByteSize) / 4))
            }
        }
    }

    private func scaleIntegerSamples<Sample: FixedWidthInteger>(
        _ type: Sample.Type, in data: UnsafeMutableRawPointer, count: Int
    ) {
        let samples = data.assumingMemoryBound(to: type)
        for index in 0..<count {
            let scaled = (Double(samples[index]) * Double(gain)).rounded()
            samples[index] = Sample(min(Double(Sample.max), max(Double(Sample.min), scaled)))
        }
    }
}
