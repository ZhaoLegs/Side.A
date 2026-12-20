#!/usr/bin/env python3
"""Album track requests must use the app selection across paths and pages."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
design = (root / "Side.A/Side.A/DesignTokens.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)
localized = blocks.block(source, "private static func localizedTracks(")
assert "AppLanguage.catalogLanguage" in localized, \
    "Catalog metadata still follows the system language instead of the app setting"
load = blocks.block(source, "private func loadSongs(")
assert "localizedTracks" in load, "Catalog albums bypass the explicit localized track request"
prewarm = blocks.block(source, "func prewarmSongs(")
assert "return full.count > library.count ? full : library" not in prewarm, \
    "Equal-length catalog completion discards localized names"
swift = r"""
import Foundation
""" + blocks.block(design, "enum MusicCatalogLanguage") + r"""
func check(_ selection: String, _ system: [String], _ expected: String) {
    precondition(MusicCatalogLanguage.resolve(selection: selection, preferredLanguages: system) == expected,
                 "App selection \(selection) must override system languages \(system)")
}
check("zh-Hans", ["en-US"], "zh-Hans")
check("zh-Hant", ["en-US"], "zh-Hant")
check("en", ["zh-Hans-CN"], "en")
check("ja", ["zh-Hant-TW"], "ja")
check("", ["zh-Hans-CN", "en-US"], "zh-Hans")
check("", ["zh-TW"], "zh-Hant")
check("", ["zh_HK"], "zh-Hant")
check("", ["en_US"], "en-US")
check("", [], "en")
precondition(MusicCatalogLanguage.requestTag(preferred: "zh-Hans",
    supported: ["en-US", "es-MX", "zh-Hans-CN"]) == "zh-Hans-CN")
precondition(MusicCatalogLanguage.requestTag(preferred: "zh-Hant",
    supported: ["zh-Hant-HK", "en-GB", "zh-Hant-TW"]) == "zh-Hant-TW")
precondition(MusicCatalogLanguage.requestTag(preferred: "en",
    supported: ["zh-Hans-CN", "en-GB"]) == "en-GB")
precondition(MusicCatalogLanguage.requestTag(preferred: "fr",
    supported: ["en-CA", "fr-CA"]) == "fr-CA")
precondition(MusicCatalogLanguage.requestTag(preferred: "en-US",
    supported: ["zh-Hans-CN", "en-GB"]) == "en-GB")
let first = MusicCatalogLanguage.url(
    path: "/v1/catalog/cn/albums/123/tracks?limit=100", language: "zh-Hans")!
let next = MusicCatalogLanguage.url(
    path: "/v1/catalog/cn/albums/123/tracks?offset=100&l=en-US", language: "zh-Hans")!
for url in [first, next] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
    precondition(items.filter { $0.name == "l" }.map(\.value) == ["zh-Hans"],
                 "Every page must keep the selected language, replacing server defaults")
}
print("PASS: app overrides system, follow-system mapping, all pagination languages")
"""
request_swift = r"""
import Foundation
struct Song: Codable {
    let id: String
    let title: String
    let artistName: String
}
struct Album { let id: String }
extension String { var rawValue: String { self } }
struct MusicItemCollection<T: Decodable>: Decodable, Sequence {
    let data: [T]
    var count: Int { data.count }
    func makeIterator() -> Array<T>.Iterator { data.makeIterator() }
}
enum AppLanguage { static var catalogLanguage = "zh-Hans" }
struct URLRequest { let url: URL; init(url: URL) { self.url = url } }
enum Transport {
    static var requests = [URL]()
    static var switchDuringResponse = false
}
struct MusicDataRequest {
    let urlRequest: URLRequest
    static var currentCountryCode: String { get async throws { "cn" } }
    struct Response {
        struct HTTP { let statusCode = 200 }
        let urlResponse = HTTP()
        let data: Data
    }
    func response() async throws -> Response {
        if urlRequest.url.path.hasPrefix("/v1/storefronts/") {
            return Response(data: Data(#"{"data":[{"attributes":{"supportedLanguageTags":["zh-Hans-CN","en-GB"]}}]}"#.utf8))
        }
        Transport.requests.append(urlRequest.url)
        if Transport.switchDuringResponse { AppLanguage.catalogLanguage = "en" }
        let page = Transport.requests.count
        let json = page == 1
            ? #"{"data":[{"id":"1","title":"七里香","artistName":"周杰伦"}],"next":"/v1/catalog/cn/albums/123/tracks?offset=1&l=en-US"}"#
            : #"{"data":[{"id":"2","title":"晴天","artistName":"周杰伦"}]}"#
        return Response(data: Data(json.utf8))
    }
}
""" + blocks.block(design, "enum MusicCatalogLanguage") + "\n" \
    + blocks.block(source, "enum TrackPrewarmBudget") + "\n" \
    + blocks.block(source, "private actor CatalogLanguageTags").replace("private ", "") + r"""
struct Collection {
""" + localized.replace("private ", "") + r"""
}
@main struct Main {
    static func main() async {
        let songs = await Collection.localizedTracks(Album(id: "123"), tag: "[test]")
        precondition(songs?.map(\.title) == ["七里香", "晴天"])
        precondition(Transport.requests.count == 2)
        for url in Transport.requests {
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(items.filter { $0.name == "l" }.map(\.value) == ["zh-Hans-CN"])
        }
        Transport.requests.removeAll()
        Transport.switchDuringResponse = true
        AppLanguage.catalogLanguage = "zh-Hans"
        let obsolete = await Collection.localizedTracks(Album(id: "123"), tag: "[test]")
        precondition(obsolete == nil, "Changed-language responses must not publish or continue pagination")
        print("PASS: production localizedTracks returns Chinese metadata on every page and rejects language races")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="vinyl-album-language-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(path / "main.swift"), "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
    (path / "requests.swift").write_text(request_swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(path / "requests.swift"),
                    "-o", str(path / "requests")], check=True)
    subprocess.run([str(path / "requests")], check=True)
