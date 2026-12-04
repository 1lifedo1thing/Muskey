import AudioToolbox
import AVFoundation
import MediaToolbox
import Synchronization

/// Changes the pitch of the song that Muskey Player plays, for a Mac where Muskey can't record the system's audio and
/// its pitch change can't hear the player. Apple's time-pitch unit shifts the sound by the cents that `pitch` asks
/// for, inside the player's audio mix, after AVPlayer's rate change.
///
/// A song gets the tap only once its pitch has to change, so the songs played in their key go out untouched. Once
/// attached, the tap stays with the song, and at 0 cents the unit passes the sound through.
final class PitchTap: @unchecked Sendable {
    /// Read and written by the audio thread only, between `prepare` and `unprepare`.
    private var unit: AudioUnit?
    private var sampleTime: Float64 = 0
    private var appliedCents: Float = .nan
    /// The cents that the next render sets, as the bit pattern of a Float, written from the main thread.
    private let wantedCents = Atomic<UInt32>(0)
    /// Set by a seek: the unit drops the sound that it holds from before the move.
    private let resetWanted = Atomic<Bool>(false)

    var cents: Float {
        get { Float(bitPattern: wantedCents.load(ordering: .relaxed)) }
        set { wantedCents.store(newValue.bitPattern, ordering: .relaxed) }
    }

    func reset() { resetWanted.store(true, ordering: .relaxed) }

    init(cents: Float) { self.cents = cents }

    /// The audio mix that runs the song's audio track through the tap.
    func mix(for asset: AVAsset) async -> AVAudioMix? {
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first, let tap = makeTap() else { return nil }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        return mix
    }

    private func makeTap() -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, clientInfo, storage in storage.pointee = clientInfo },
            finalize: { tap in Unmanaged<PitchTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release() },
            prepare: { tap, maxFrames, format in PitchTap.of(tap).prepare(tap, maxFrames: maxFrames, format: format) },
            unprepare: { tap in PitchTap.of(tap).unprepare() },
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                PitchTap.of(tap).process(tap, frames: frames, buffers: buffers, framesOut: framesOut, flagsOut: flagsOut)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<PitchTap>.fromOpaque(callbacks.clientInfo!).release()
            FileHandle.standardError.write(Data("pitch tap failed (\(status))\n".utf8))
            return nil
        }
        return tap
    }

    private static func of(_ tap: MTAudioProcessingTap) -> PitchTap {
        Unmanaged<PitchTap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    }

    private func prepare(_ tap: MTAudioProcessingTap, maxFrames: CMItemCount, format: UnsafePointer<AudioStreamBasicDescription>) {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_FormatConverter, componentSubType: kAudioUnitSubType_NewTimePitch,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0
        )
        guard let component = AudioComponentFindNext(nil, &description) else { return }
        var made: AudioUnit?
        guard AudioComponentInstanceNew(component, &made) == noErr, let unit = made else { return }
        var stream = format.pointee
        let streamSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var frames = UInt32(maxFrames)
        var callback = AURenderCallbackStruct(
            inputProc: { refCon, _, _, _, frames, buffers in
                guard let buffers else { return kAudio_ParamError }
                let tap = Unmanaged<MTAudioProcessingTap>.fromOpaque(refCon).takeUnretainedValue()
                var flags = MTAudioProcessingTapFlags()
                return MTAudioProcessingTapGetSourceAudio(tap, CMItemCount(frames), buffers, &flags, nil, nil)
            },
            inputProcRefCon: Unmanaged.passUnretained(tap).toOpaque()
        )
        let steps: [OSStatus] = [
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &stream, streamSize),
            AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &stream, streamSize),
            AudioUnitSetProperty(unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &frames, UInt32(MemoryLayout<UInt32>.size)),
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, UInt32(MemoryLayout<AURenderCallbackStruct>.size)),
            AudioUnitInitialize(unit),
        ]
        // A format that the unit doesn't take leaves the song as it is.
        if let failed = steps.first(where: { $0 != noErr }) {
            FileHandle.standardError.write(Data("pitch unit refused the song's format (\(failed))\n".utf8))
            AudioComponentInstanceDispose(unit)
            return
        }
        self.unit = unit
        sampleTime = 0
        appliedCents = .nan
    }

    private func unprepare() {
        guard let unit else { return }
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }

    private func process(
        _ tap: MTAudioProcessingTap, frames: CMItemCount, buffers: UnsafeMutablePointer<AudioBufferList>,
        framesOut: UnsafeMutablePointer<CMItemCount>, flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>
    ) {
        guard let unit else {
            MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut)
            return
        }
        if resetWanted.exchange(false, ordering: .relaxed) {
            AudioUnitReset(unit, kAudioUnitScope_Global, 0)
        }
        let cents = self.cents
        if cents != appliedCents {
            appliedCents = cents
            AudioUnitSetParameter(unit, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, min(max(cents, -2400), 2400), 0)
        }
        var timestamp = AudioTimeStamp()
        timestamp.mFlags = .sampleTimeValid
        timestamp.mSampleTime = sampleTime
        var actionFlags = AudioUnitRenderActionFlags()
        let status = AudioUnitRender(unit, &actionFlags, &timestamp, 0, UInt32(frames), buffers)
        sampleTime += Float64(frames)
        framesOut.pointee = status == noErr ? frames : 0
    }
}
