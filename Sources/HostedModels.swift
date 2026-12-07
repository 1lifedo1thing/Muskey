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
    /// `make aligner-model` converts it from facebook/omniASR-CTC-300M.
    static let aligner = HostedModel(url: URL(string: "https://files.lowtechguys.com/muskey/models/Aligner-omniASR-CTC-300M.zip")!,
                                     sha256: "ac127fe80626bc4bb4cf8f0bcae3052845b5789d9665c7e53b22443851612ef4", size: 288_929_379)
}
