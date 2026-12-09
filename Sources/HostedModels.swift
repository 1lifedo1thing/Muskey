import Foundation

/// A model that Muskey doesn't come with, as it is hosted: where it is, its SHA-256 and its size in bytes. The Mac's
/// `ModelDownload` and the iPhone app download the same files.
struct HostedModel: Sendable {
    let url: URL
    let sha256: String
    let size: Int

    /// The stems model, as a zipped Core ML package of 328 MB.
    static let stems = HostedModel(url: URL(string: "https://files.lowtechguys.com/muskey/models/BSRoformerSW-388.mlpackage.zip")!,
                                   sha256: "1205d30d46e31e0a332ce926a9b058d293f7530f52974785ccb002d0c8e4eda2", size: 328_096_464)

    /// The woodwind and brass heads of the 53-stem model, which play together as the Winds stem, as a zipped Core ML
    /// package of 83 MB.
    static let winds = HostedModel(url: URL(string: "https://files.lowtechguys.com/muskey/models/BSRoformerWinds-388.mlpackage.zip")!,
                                   sha256: "eba3fc2088852e84a94512445a22ad2a985799010ef738439fa53bc75bdb0cc3", size: 82_776_494)

    /// Whisper large-v3-turbo for whisper.cpp, the way its authors publish it.
    static let whisper = HostedModel(url: URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo.bin")!,
                                     sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69", size: 1_624_555_275)

    /// Dettato's transcriber, which turns a stem into notes, as four zipped Core ML packages and the weights of the GRUs
    /// that run between them, 33 MB in all. `make dettato-model` converts it from kobimusic/dettato at the commit in the
    /// file name.
    static let dettato = HostedModel(url: URL(string: "https://files.lowtechguys.com/muskey/models/Dettato-9b72425.zip")!,
                                     sha256: "947abc9d1caf6932dcd7ed051745644d79497183ffd95ed6195b122f67276756", size: 33_437_377)

    /// The model that reads sung words for timing lyrics, as a zipped Core ML package and the list of its characters.
    /// `make aligner-model` converts it from facebook/omniASR-CTC-300M-v2. Earlier versions of Muskey download the
    /// first version, Aligner-omniASR-CTC-300M.zip, which stays hosted for them.
    static let aligner = HostedModel(url: URL(string: "https://files.lowtechguys.com/muskey/models/Aligner-omniASR-CTC-300M-v2.zip")!,
                                     sha256: "0afa9dee4aeaed4359ae7234cd9033dd7794d3d07aaad8e84c0455538b308394", size: 289_322_828)

    /// The file that an install writes next to the model, with the name of the hosted file that the model came from.
    /// A model installed from an earlier file, or before installs wrote this, can then be offered as an update.
    static let sourceFile = "source.txt"

    /// Records next to an installed model that it came from this file.
    func mark(_ folder: URL) throws {
        try Data(url.lastPathComponent.utf8).write(to: folder.appending(path: Self.sourceFile))
    }

    /// Whether the model in `folder` came from this file.
    func isSource(of folder: URL) -> Bool {
        (try? String(contentsOf: folder.appending(path: Self.sourceFile), encoding: .utf8)) == url.lastPathComponent
    }
}
