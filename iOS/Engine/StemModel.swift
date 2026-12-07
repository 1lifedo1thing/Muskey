import Accelerate
import CoreML
import Foundation
import os

private let log = Logger(subsystem: "com.lowtechguys.Muskey", category: "Stems")

/// STFT and inverse STFT the way `torch.stft` and `torch.istft` work with `center=True`, as the Mac's separation runs
/// them: the signal is padded by half a window on each side with its reflection, and each frame goes through a periodic
/// Hann window.
struct StemSpectrogram {
    static let size = 2048
    static let hop = 512
    static let bins = size / 2 + 1

    private let window: [Float]
    private let forwardSetup: vDSP_DFT_Setup
    private let inverseSetup: vDSP_DFT_Setup

    init() {
        window = (0 ..< Self.size).map { 0.5 - 0.5 * cos(2 * Float.pi * Float($0) / Float(Self.size)) }
        forwardSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD)!
        inverseSetup = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .INVERSE)!
    }

    static func frames(for samples: Int) -> Int { 1 + samples / hop }

    /// The bins of each frame of `signal`, real and imaginary parts, frame after frame.
    func forward(_ signal: [Float]) -> (real: [Float], imaginary: [Float]) {
        let n = Self.size, half = n / 2, count = signal.count
        var padded = [Float](repeating: 0, count: count + n)
        for i in 0 ..< count { padded[half + i] = signal[i] }
        for i in 0 ..< half {
            padded[half - 1 - i] = signal[min(count - 1, i + 1)]
            padded[half + count + i] = signal[max(0, count - 2 - i)]
        }
        let frames = Self.frames(for: count)
        var real = [Float](repeating: 0, count: frames * Self.bins)
        var imaginary = [Float](repeating: 0, count: frames * Self.bins)
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        for frame in 0 ..< frames {
            padded.withUnsafeBufferPointer { p in
                vDSP_vmul(p.baseAddress! + frame * Self.hop, 1, window, 1, &inReal, 1, vDSP_Length(n))
            }
            vDSP_DFT_Execute(forwardSetup, inReal, inImaginary, &outReal, &outImaginary)
            real.withUnsafeMutableBufferPointer { $0.baseAddress!.advanced(by: frame * Self.bins).update(from: outReal, count: Self.bins) }
            imaginary.withUnsafeMutableBufferPointer { $0.baseAddress!.advanced(by: frame * Self.bins).update(from: outImaginary, count: Self.bins) }
        }
        return (real, imaginary)
    }

    /// The signal of `length` samples back from its bins: the windowed frames overlap and add, divided by the sum of
    /// the squared windows.
    func inverse(real: UnsafePointer<Float>, imaginary: UnsafePointer<Float>, frames: Int, length: Int) -> [Float] {
        let n = Self.size, half = n / 2, bins = Self.bins
        var sum = [Float](repeating: 0, count: (frames - 1) * Self.hop + n)
        var envelope = [Float](repeating: 0, count: sum.count)
        var inReal = [Float](repeating: 0, count: n), inImaginary = [Float](repeating: 0, count: n)
        var outReal = [Float](repeating: 0, count: n), outImaginary = [Float](repeating: 0, count: n)
        var squared = [Float](repeating: 0, count: n)
        vDSP_vsq(window, 1, &squared, 1, vDSP_Length(n))
        var scale = 1 / Float(n)
        for frame in 0 ..< frames {
            let re = real + frame * bins, im = imaginary + frame * bins
            for k in 0 ..< bins {
                inReal[k] = re[k]
                inImaginary[k] = im[k]
            }
            // A real signal's spectrum mirrors itself, and the first and last bins carry no imaginary part.
            inImaginary[0] = 0
            inImaginary[half] = 0
            for k in 1 ..< half {
                inReal[n - k] = re[k]
                inImaginary[n - k] = -im[k]
            }
            vDSP_DFT_Execute(inverseSetup, inReal, inImaginary, &outReal, &outImaginary)
            vDSP_vsmul(outReal, 1, &scale, &outReal, 1, vDSP_Length(n))
            vDSP_vmul(outReal, 1, window, 1, &outReal, 1, vDSP_Length(n))
            sum.withUnsafeMutableBufferPointer { s in
                let at = s.baseAddress! + frame * Self.hop
                vDSP_vadd(at, 1, outReal, 1, at, 1, vDSP_Length(n))
            }
            envelope.withUnsafeMutableBufferPointer { e in
                let at = e.baseAddress! + frame * Self.hop
                vDSP_vadd(at, 1, squared, 1, at, 1, vDSP_Length(n))
            }
        }
        var signal = [Float](repeating: 0, count: length)
        for i in 0 ..< length where half + i < sum.count {
            let e = envelope[half + i]
            signal[i] = e > 1e-11 ? sum[half + i] / e : sum[half + i]
        }
        return signal
    }
}

enum StemModelError: LocalizedError {
    case missing
    case noOutput

    var errorDescription: String? {
        switch self {
        case .missing: "The Instruments model isn't downloaded"
        case .noOutput: "The instruments couldn't be separated"
        }
    }
}

/// iOS keeps the GPU from apps in the background, and Core ML runs the model on the CPU there instead. On the CPU it
/// takes about 5 GB (4964 MB at most in the simulator), more than iOS lets an app have on most iPhones, which would end
/// the app and the song with it. There the separation waits until the app is in front again.
enum SeparationLimits {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var inBackground = false
    static let cpuMemory: UInt64 = 5_500_000_000

    static func setBackground(_ value: Bool) { lock.withLock { inBackground = value } }

    /// What iOS still lets the app take is enough for the model on the CPU; 0 means that iOS sets no limit, as in
    /// the simulator.
    static var cpuFits: Bool {
        let available = UInt64(os_proc_available_memory())
        return available == 0 || available > cpuMemory
    }

    static var mustWait: Bool { lock.withLock { inBackground } && !cpuFits }
}

/// One of the Mac's separation models, converted to Core ML, which gives the stems of stereo audio at 44.1 kHz in
/// windows of 388 STFT frames (about 4.5 seconds):
/// - `instruments`: BS-Roformer-SW, which gives bass, drums, other, vocals, guitar and piano.
/// - `winds`: the woodwind and brass heads of MVSep's 53-stem BS-RoFormer, which find the winds in the song.
final class StemModelRunner: @unchecked Sendable {
    static let frames = 388
    static let chunk = (frames - 1) * StemSpectrogram.hop

    let kind: ModelKind
    let url: URL
    private let model: MLModel
    private let spectrogram = StemSpectrogram()

    static func fileName(_ kind: ModelKind) -> String { kind == .winds ? "BSRoformerWinds-388" : "BSRoformerSW-388" }

    private static let lock = NSLock()
    private static var loaded: [ModelKind: StemModelRunner] = [:]

    /// The model, loaded once and kept until `unload()`: loading the 335 MB of the instruments model takes seconds.
    static func shared(_ kind: ModelKind, from location: URL?) throws -> StemModelRunner {
        if let model = lock.withLock({ loaded[kind] }) { return model }
        guard let compiled = try StemModelFiles.compiled(kind, from: location) else { throw StemModelError.missing }
        let model = try StemModelRunner(kind, url: compiled)
        lock.withLock { loaded[kind] = model }
        return model
    }

    /// Frees the models' memory once nothing separates. A separation that runs keeps its own references.
    static func unload() { lock.withLock { loaded = [:] } }

    init(_ kind: ModelKind, url: URL, cpuOnly: Bool = false) throws {
        self.kind = kind
        self.url = url
        let configuration = MLModelConfiguration()
        // The GPU runs it fastest; the Neural Engine is slower and less exact with it, as on the Mac.
        configuration.computeUnits = cpuOnly ? .cpuOnly : .cpuAndGPU
        model = try MLModel(contentsOf: url, configuration: configuration)
    }

    /// The stems of `Self.chunk` frames of stereo audio, as [stem][channel][frame], in the order of the model's heads.
    func separate(_ channels: [[Float]]) throws -> [[[Float]]] {
        let frames = Self.frames, bins = StemSpectrogram.bins, width = bins * 4
        let spectra = channels.map { spectrogram.forward($0) }
        let input = try MLMultiArray(shape: [1, NSNumber(value: frames), NSNumber(value: width)], dataType: .float32)
        input.withUnsafeMutableBytes { raw, _ in
            let p = raw.bindMemory(to: Float.self).baseAddress!
            for (c, spectrum) in spectra.enumerated() {
                for i in 0 ..< frames * bins {
                    p[i * 4 + c * 2] = spectrum.real[i]
                    p[i * 4 + c * 2 + 1] = spectrum.imaginary[i]
                }
            }
        }
        let features = try MLDictionaryFeatureProvider(dictionary: ["spec": MLFeatureValue(multiArray: input)])
        var masks: MLMultiArray?
        // Masks that are all zero or not numbers, which a GPU gives back now and then, would write silence over the
        // window: it is separated once more, and a window that fails again fails the separation.
        for attempt in 0 ..< 2 {
            let output = try model.prediction(from: features)
            masks = output.featureValue(for: "masks")?.multiArrayValue
            if let masks, Self.usable(masks) { break }
            log.error("stems: the model gave back unusable masks\(attempt == 0 ? ", separating again" : "", privacy: .public)")
            masks = nil
        }
        guard let masks else { throw StemModelError.noOutput }

        let strides = masks.strides.map(\.intValue)
        var stems: [[[Float]]] = []
        var real = [Float](repeating: 0, count: frames * bins), imaginary = [Float](repeating: 0, count: frames * bins)
        try masks.withUnsafeBufferPointer(ofType: Float.self) { m in
            guard let base = m.baseAddress else { throw StemModelError.noOutput }
            for stem in 0 ..< masks.shape[1].intValue {
                var stemChannels: [[Float]] = []
                for (c, spectrum) in spectra.enumerated() {
                    for t in 0 ..< frames {
                        let row = base + stem * strides[1] + t * strides[2]
                        for f in 0 ..< bins {
                            let i = t * bins + f
                            let mr = row[(f * 4 + c * 2) * strides[3]], mi = row[(f * 4 + c * 2 + 1) * strides[3]]
                            let xr = spectrum.real[i], xi = spectrum.imaginary[i]
                            real[i] = xr * mr - xi * mi
                            imaginary[i] = xr * mi + xi * mr
                        }
                    }
                    stemChannels.append(spectrogram.inverse(real: real, imaginary: imaginary, frames: frames, length: Self.chunk))
                }
                stems.append(stemChannels)
            }
        }
        return stems
    }

    /// Masks with a value that isn't zero, and no value that isn't a number.
    static func usable(_ masks: MLMultiArray) -> Bool {
        masks.withUnsafeBufferPointer(ofType: Float.self) { m -> Bool in
            guard !m.isEmpty else { return false }
            let squares = vDSP.sumOfSquares(m)
            return squares.isFinite && squares > 0
        }
    }
}

/// Separates stereo audio at 44.1 kHz a window at a time, with both models: the six stems of the instruments model,
/// then the winds, taken out of the Other stem so the stems still add up to the song. A silent window skips the models.
final class StemWindowSeparator {
    static let stemCount = Stem.allCases.count
    private let model: StemModelRunner
    private let winds: StemModelRunner?

    init(model: StemModelRunner, winds: StemModelRunner?) {
        self.model = model
        self.winds = winds
    }

    /// The same models on the CPU only.
    convenience init(cpuFrom other: StemWindowSeparator) throws {
        try self.init(model: StemModelRunner(other.model.kind, url: other.model.url, cpuOnly: true),
                      winds: other.winds.flatMap { try? StemModelRunner($0.kind, url: $0.url, cpuOnly: true) })
    }

    func separate(_ window: [[Float]]) throws -> [[[Float]]] {
        let chunk = StemModelRunner.chunk
        let silence = [[Float]](repeating: [Float](repeating: 0, count: chunk), count: 2)
        let peak = window.map { vDSP.maximumMagnitude($0) }.max() ?? 0
        if peak < 1e-5 { return Array(repeating: silence, count: Self.stemCount) }
        var stems = try model.separate(window)
        guard stems.count >= 6 else { throw StemModelError.noOutput }
        stems = Array(stems.prefix(6))
        guard let winds, let heads = try? winds.separate(window), heads.count == 2 else { return stems + [silence] }
        let wind = (0 ..< 2).map { c in vDSP.add(heads[0][c], heads[1][c]) }
        let other = stems[Stem.other.rawValue]
        stems[Stem.other.rawValue] = (0 ..< 2).map { c in vDSP.subtract(other[c], wind[c]) }
        return stems + [wind]
    }
}

/// Where the compiled models are: what the model store downloaded (a compiled model, a package that is compiled once
/// here, or a folder holding either), or the Models folder in Application Support.
enum StemModelFiles {
    /// The model store's folder, where the Instruments model installs as `BSRoformerSW-388.mlmodelc`.
    static var folder: URL { LiveModelStore.folder }

    static func compiled(_ kind: ModelKind, from location: URL?) throws -> URL? {
        let name = StemModelRunner.fileName(kind)
        var candidates: [URL] = []
        if let location { candidates.append(location) }
        candidates += [folder.appendingPathComponent(name + ".mlmodelc"), folder.appendingPathComponent(name + ".mlpackage"), folder]
        for candidate in candidates {
            if let found = try find(name, in: candidate) { return found }
        }
        return nil
    }

    private static func find(_ name: String, in url: URL) throws -> URL? {
        let manager = FileManager.default
        var directory: ObjCBool = false
        guard manager.fileExists(atPath: url.path, isDirectory: &directory) else { return nil }
        switch url.pathExtension.lowercased() {
        case "mlmodelc": return url
        case "mlpackage", "mlmodel": return try compile(url, name: name)
        default:
            guard directory.boolValue else { return nil }
            let items = (try? manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
            let matching = items.filter { $0.deletingPathExtension().lastPathComponent == name }
            if let compiled = matching.first(where: { $0.pathExtension == "mlmodelc" }) { return compiled }
            if let package = matching.first(where: { ["mlpackage", "mlmodel"].contains($0.pathExtension) }) { return try compile(package, name: name) }
            // A download unpacked into a folder of its own.
            for item in items where item.hasDirectoryPath && !["mlmodelc", "mlpackage"].contains(item.pathExtension) {
                let inner = (try? manager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil)) ?? []
                if let compiled = inner.first(where: { $0.pathExtension == "mlmodelc" && $0.deletingPathExtension().lastPathComponent == name }) { return compiled }
            }
            return nil
        }
    }

    /// Compiles a package once, into the Models folder, where the next launch finds it.
    private static func compile(_ package: URL, name: String) throws -> URL {
        let target = folder.appendingPathComponent("Compiled").appendingPathComponent(name + ".mlmodelc")
        let manager = FileManager.default
        let sourceDate = (try? manager.attributesOfItem(atPath: package.path)[.modificationDate] as? Date) ?? .distantPast
        let targetDate = (try? manager.attributesOfItem(atPath: target.path)[.modificationDate] as? Date) ?? .distantPast
        if manager.fileExists(atPath: target.path), targetDate >= sourceDate { return target }
        final class Box: @unchecked Sendable { var result: Result<URL, Error> = .failure(StemModelError.missing) }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached {
            do { box.result = .success(try await MLModel.compileModel(at: package)) } catch { box.result = .failure(error) }
            done.signal()
        }
        done.wait()
        let compiled = try box.result.get()
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: target)
        try manager.moveItem(at: compiled, to: target)
        return target
    }
}
