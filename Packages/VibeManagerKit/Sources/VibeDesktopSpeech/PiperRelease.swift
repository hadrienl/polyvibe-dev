import Foundation
import VibeApplication

/// What reading aloud downloads on Linux (#511): Piper, a program under the GPL-3.0 licence that
/// Polyvibe neither contains nor links to, the Python packages it needs, and one voice for each
/// language. Every file is pinned: its address, its size and its SHA-256.
///
/// The licence of each file is in ADR 0047. A voice is added only once the licence of its
/// recordings, and of those of the voice it was trained from, is known to allow any use.
enum PiperRelease {
  static let version = "1.9.2"

  /// The versions of Python its packages are built for, the one of Ubuntu 24.04 first.
  static let pythons = ["3.12", "3.13", "3.14"]

  struct Voice: Sendable {
    /// Its name as its authors give it, and the licence of its recordings.
    let name: String
    let license: String
    let model: DownloadableFile
    let configuration: DownloadableFile

    var size: Int64 { model.size + configuration.size }
    var fileName: String { model.url.lastPathComponent }
  }

  /// The packages for a version of Python, as wheels: archives, unpacked without being installed.
  static func packages(python: String) -> [DownloadableFile]? {
    guard let built = builtPackages[python] else { return nil }
    return commonPackages + built
  }

  private static func package(_ path: String, _ size: Int64, _ sha256: String) -> DownloadableFile {
    file("https://files.pythonhosted.org/packages/" + path, size, sha256)
  }

  private static func file(_ address: String, _ size: Int64, _ sha256: String) -> DownloadableFile {
    guard let url = URL(string: address) else { preconditionFailure("Not an address: \(address)") }
    return DownloadableFile(url: url, size: size, sha256: sha256)
  }

  private static let commonPackages = [
    package(
      "3d/45/fc821cfc3d380a754f7056aebbaf89d3b836130466842d29870e347c8dd3/piper_tts-1.9.2-cp39-abi3-manylinux_2_17_x86_64.manylinux2014_x86_64.manylinux_2_28_x86_64.whl",
      34_809_967, "d6a62533362dc536efba5a71723a53c12676466904bea0ffe0d9e731b2e212a5"),
    package(
      "75/4d/b7a3fe939b2401acba4492e7b19881c001cc3de7a2e500147cb7832b880c/protobuf-7.37.1-cp310-abi3-manylinux2014_x86_64.whl",
      360_691, "bd78ca54d30a0569dafd4230d20891906145c06a98343e83bf71b186fca81417"),
    package(
      "ba/7b/5504f91c9c2733f693d7759e50ede5d27119d4da7e5836c46d3b5ff81d56/packaging-26.4-py3-none-any.whl",
      140_049, "81383611a09c1bc0b08b76e0fd5829d7c6824c65b27a6aee339da133f4233ea2"),
    package(
      "e6/7f/bcc7654037a71c703a330be75a85a76b0b548c8d0edbfe092a662d268724/flatbuffers-26.12.11-py3-none-any.whl",
      30_962, "d66fbef33012bcb895eed8254f91ced8c3d5ef4ed6019ae3fe96195edd53e6b3"),
    package(
      "9a/70/875f4a23bfc4731703a5835487d0d2fb999031bd415e7d17c0ae615c18b7/pathvalidate-3.3.1-py3-none-any.whl",
      24_305, "5263baab691f8e1af96092fa5137ee17df5bdfbd6cff1fcac4d6ef4bc2e1735f"),
  ]

  /// onnxruntime and numpy, built for one version of Python each.
  private static let builtPackages = [
    "3.12": [
      package(
        "a3/81/55845186c20cba59f614991f4065dea148e48eeb9749893768c85ce64327/onnxruntime-1.32.0-cp312-cp312-manylinux_2_28_x86_64.whl",
        27_780_211, "99e1074c4b2197accd5073052a465361be17b89c093b8ffb6e6bd8f986c52df8"),
      package(
        "99/61/522b973ba38987b22a4a71beaed2ea6ac9fd4f687baaa2bc9a45100625e0/numpy-2.5.5-cp312-cp312-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
        15_720_599, "704d819265e5d1064d932968e9ee85fff2103ccc78c05b878c06943ba27b8507"),
    ],
    "3.13": [
      package(
        "92/74/1f7c51522822e93aa91f633ebcd75688e2deebeca5901b2e6da8a8c5ad7c/onnxruntime-1.32.0-cp313-cp313-manylinux_2_28_x86_64.whl",
        27_780_404, "02ea12a28c069ea8510093d95a7f6ff8126bfd9fc5c0d3381c03b80fb2b424ba"),
      package(
        "40/d6/68dd5a83914bbcaf32b3165993f7955979916708cb0156d1e28231e18803/numpy-2.5.5-cp313-cp313-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
        15_713_899, "824025655df929268bfe6b47ed91a00d14209a6f760847cf150be446829e1ce4"),
    ],
    "3.14": [
      package(
        "94/b5/cd55e7f1dfcf2e5fbf3a6915a8c6b4cf81df091e81de2db40e58357ffba4/onnxruntime-1.32.0-cp314-cp314-manylinux_2_28_x86_64.whl",
        27_780_528, "48b878f9551d465aa79ee94ecaf49a1f6b5d27f2975efa775ded374db14d0af1"),
      package(
        "a4/1f/fcdce1061fba2bfb2e9bfda01fbd8132d5f7522a4f7c8e2b2f629d54ee38/numpy-2.5.5-cp314-cp314-manylinux_2_27_x86_64.manylinux_2_28_x86_64.whl",
        15_718_051, "c48960d420e90cf305cb1fde0d4e6082cc90512cda87a9acf0b6e04e91cf4abe"),
    ],
  ]

  private static func voice(
    _ name: String, license: String, folder: String, locale: String, model: (Int64, String),
    configuration: (Int64, String)
  ) -> Voice {
    let revision = "97f2183611472245675bc257b5849a85ad0e853e"
    let address =
      "https://huggingface.co/rhasspy/piper-voices/resolve/\(revision)/\(folder)/\(locale)/\(name)/medium/\(locale)-\(name)-medium.onnx"
    return Voice(
      name: name, license: license, model: file(address, model.0, model.1),
      configuration: file(address + ".json", configuration.0, configuration.1))
  }

  /// No voice for Chinese, whose own needs a model Piper downloads by itself, nor for Japanese and
  /// Korean, which have none.
  static let voices: [SpeechLanguage: Voice] = [
    .french: voice(
      "siwis", license: "CC BY 4.0", folder: "fr", locale: "fr_FR",
      model: (63_221_984, "b1d946fd68d0347155fa59bce0a018924abbef3c1561181db45ca463d83963ef"),
      configuration: (6_369, "3b3efdbcdcae930c40d8255527170ec5c87bf05e510b67f53d75fd028df40f43")),
    .english: voice(
      "ljspeech", license: "public domain", folder: "en", locale: "en_US",
      model: (63_531_379, "6f52a751e2349abe7a76735eb09dc1875298c77ea2342ffd2fef79ff81b87f22"),
      configuration: (4_972, "141d612cc0a95ed7efc1ca936b845c2364967f2e9217c5dbfcf69fc4d6c65860")),
    .german: voice(
      "thorsten", license: "CC0", folder: "de", locale: "de_DE",
      model: (63_221_984, "fd270eb3d1ebf91d763f8a0f949b1b1bebdfefaea18c3aaf8577dd34536e064f"),
      configuration: (6_455, "e5bb7410dcbbcc0be6f4544f6bc66612b315ab5cb3099ec44bb46d860bc7cca9")),
    .spanish: voice(
      "davefx", license: "CC0", folder: "es", locale: "es_ES",
      model: (63_221_984, "d2c9224e122321aac3c33343957fff4d0f465226cb74c66b0f520ca3f8c0dd07"),
      configuration: (6_175, "7d82d069eccca0f87963bd23c33166fe1ef6d24a6b231543931bfe692397f256")),
    .italian: voice(
      "paola", license: "CC0", folder: "it", locale: "it_IT",
      model: (63_221_984, "f9b8658aa8c01f8280aa88488f6e7643a639b6225a81514c40440a01f6364a20"),
      configuration: (6_114, "10e46e8534dd2d4051f1534ba6542f189f854454acea44a6d45ff464a83260fa")),
    .portuguese: voice(
      "faber", license: "CC0", folder: "pt", locale: "pt_BR",
      model: (63_221_984, "75e913eb463db0b6ac7ddf68d3e4c9ac19ace36dc3b710a81039b448352b8ffc"),
      configuration: (6_257, "6b6801319e5a70aa4d75c63343515f55d1cd671ecd1ac511586bc16216812261")),
    .russian: voice(
      "dmitri", license: "CC0", folder: "ru", locale: "ru_RU",
      model: (63_221_984, "9ed9941bac7373f2ec1be36627e0e71a349a59ca5522d4363fd50701db05193a"),
      configuration: (6_197, "c3741c9c1558fc38e902fd80d39155c32a7d019d7d17e3a43eac66b7bd3fbe09")),
  ]
}
