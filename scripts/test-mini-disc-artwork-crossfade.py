#!/usr/bin/env python3
"""Exercise the real Swift mini-disc handoff with delayed and cancelled image loads."""
from pathlib import Path
import subprocess
import sys
import tempfile

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/Components/PlayerBars.swift").read_text()
start = source.index("struct MiniPlayer: View")
opening = source.index("{", start)
depth, end = 1, opening + 1
while depth:
    depth += (source[end] == "{") - (source[end] == "}")
    end += 1
mini = source[start:end]

checks = {
    "disc_keeps_the_last_print_during_load": "ForEach(layers)" in mini and ".task(id: request)" in mini,
    "only_incoming_print_fades": ".transition(.asymmetric(insertion: .opacity, removal: .identity))" in mini,
    "disc_crossfades_on_key_change": "withAnimation(.easeInOut(duration: 0.24))" in mini,
    "reduce_motion_skips_crossfade": "@Environment(\\.accessibilityReduceMotion) private var reduceMotion" in mini,
    "return_cache_stays_in_the_path": "snap.cacheKey == expected.cacheKey" in mini,
    "foil_only_on_a_missing_print": (
        "if let snap = layer.snapshot" in mini and "else if !hideDisc" in mini
        and mini.index("Image(uiImage: CaseCDArt.silver)") > mini.index("CaseCD(open:")
    ),
    "missing_artwork_never_uses_sample_cover": (
        "guard art != nil || discOfficial != nil || DemoMode.enabled else { return nil }" in mini
        and "snapshot: snap" in mini
    ),
    "official_only_artwork_can_still_resolve": "OfficialCoverStore.shared.image(for: official" in mini,
    "mini_face_crops_the_dark_cut_edge": (
        "static let faceScale: CGFloat = 1.04" in source
        and ".scaleEffect(MiniBar.faceScale)\n        .clipShape(CDRing(inner: MiniBar.hubRatio), style: FillStyle(eoFill: true))" in mini
    ),
    "hub_is_clear_with_fine_outlines_only": (
        "static let hubRatio: CGFloat = faceScale * 0.31" in source
        and "CDRing(inner: 0.127 / 0.31)" in mini
        and ".stroke(" in mini.split("private var centerRing: some View {")[-1].split("var body:")[0]
        and ".fill(" not in mini.split("private var centerRing: some View {")[-1].split("var body:")[0]
    ),
    "hub_outside_rotating_artwork_and_hidden_during_flight": (
        0 <= mini.find(".modifier(MiniDiscRotation(") < mini.find(".overlay { if !hideDisc { centerRing } }")
    ),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

logic = mini[mini.index("private struct DiscRequest"):mini.index("private var discFace:")]
swift = r"""
import Foundation
typealias UIImage = String
struct Artwork: Hashable {
    let id: String
    func url(width: Int, height: Int) -> URL? { URL(string: "https://example.invalid/" + id) }
}
struct OfficialCoverQuery { let id: String }
enum DemoMode { static let enabled = false }
enum ArtworkFill {
    static let detailSide: CGFloat = 320
    static func pixels(side: CGFloat, scale: CGFloat) -> Int { Int(side * scale) }
}
final class ArtworkCache {
    static let shared = ArtworkCache()
    var waiting: CheckedContinuation<UIImage?, Never>?
    func image(for url: URL, pixelSize: Int) async -> UIImage? {
        await withCheckedContinuation { waiting = $0 }
    }
    func resume(_ result: UIImage?) { waiting!.resume(returning: result); waiting = nil }
    func cachedHomeCover(for url: URL) -> UIImage? { nil }
    func homeCrateImage(for url: URL) async -> UIImage? { "shelf" }
    func detailPreview(for artwork: Artwork?, official: OfficialCoverQuery?, pixels: Int) -> UIImage? { nil }
}
enum OfficialCoverStore {
    static let shared = Store()
    struct Store {
        func image(for query: OfficialCoverQuery, pixelSize: Int) async -> UIImage? { query.id + "-official" }
    }
}
struct MiniArtworkSnapshot {
    static var cached: [String: UIImage] = [:]
    var cacheKey: String, image: UIImage?, remote: Bool
    init(coverName: String, artwork: Artwork?, homeURL: URL, image: UIImage) {
        self.cacheKey = homeURL.absoluteString; self.image = image; self.remote = true
    }
    init(coverName: String, artwork: Artwork?, official: OfficialCoverQuery?, scale: CGFloat) {
        cacheKey = artwork?.id ?? "official:" + (official?.id ?? "none")
        image = Self.cached[cacheKey]; remote = artwork != nil
    }
}
struct Motion {
    static func easeInOut(duration: Double) -> Motion { Motion() }
}
var completions = [() -> Void]()
func withoutAnimation(_ action: () -> Void) { action() }
func withAnimation(_ animation: Motion, _ action: () -> Void, completion: @escaping () -> Void) {
    action(); completions.append(completion)
}
@propertyWrapper final class State<T> {
    var wrappedValue: T
    init(wrappedValue: T) { self.wrappedValue = wrappedValue }
}
final class Model {
    var miniRenderedArtwork: MiniArtworkSnapshot?, miniArtwork: MiniArtworkSnapshot?
    var isPreparing = false, isPlaying = false
    var currentSongID: String?
    var coverPlaybackPending: (albumID: String, request: Int)?
    func isCurrentPlaybackRequest(_ request: Int) -> Bool { true }
}
struct Bar {
    let music = Model(), zm = Model(), displayScale: CGFloat = 3, discCoverName = "sample"
    var discArtwork: Artwork?, discOfficial: OfficialCoverQuery?, homeCoverURL: URL?
    var reduceMotion = false
    @State var homeCover: (url: URL, image: UIImage?)?
""" + logic.replace("private ", "") + r"""
    var displayed: [String] { prints.map { $0.snapshot?.image ?? "foil" } }
    func load() async { await resolveDisc(discRequest, initial: nil) }
}
@MainActor func run() async {
    let cache = ArtworkCache.shared
    MiniArtworkSnapshot.cached["A"] = "A"
    var bar = Bar(discArtwork: Artwork(id: "A"), discOfficial: OfficialCoverQuery(id: "A"))
    await bar.load()
    MiniArtworkSnapshot.cached.removeAll()
    precondition(bar.displayed == ["A"] && bar.zm.miniRenderedArtwork?.image == "A")
    bar.music.isPlaying = true
    bar.discArtwork = nil; bar.discOfficial = nil
    await bar.load()
    precondition(bar.displayed == ["A"] && completions.isEmpty)
    bar.music.currentSongID = "songB"
    bar.discArtwork = Artwork(id: "B"); bar.discOfficial = OfficialCoverQuery(id: "B")
    bar.zm.coverPlaybackPending = ("B", 2)
    await bar.load()
    bar.zm.coverPlaybackPending = nil; bar.music.isPreparing = true
    await bar.load()
    precondition(bar.displayed == ["A"] && completions.isEmpty)
    bar.music.isPreparing = false
    let b = Task { [bar] in await bar.load() }
    while cache.waiting == nil { await Task.yield() }
    precondition(bar.displayed == ["A"])
    cache.resume("B"); await b.value
    precondition(bar.displayed == ["A", "B"] && completions.count == 1)
    bar.homeCoverURL = URL(string: "https://example.invalid/B/448")
    await bar.resolveHomeCover()
    await bar.load()
    precondition(bar.displayed == ["A", "B"] && completions.count == 1)
    completions.removeFirst()()
    precondition(bar.displayed == ["B"])
    bar.homeCoverURL = nil; bar.discOfficial = OfficialCoverQuery(id: "C"); bar.discArtwork = Artwork(id: "C")
    let stale = Task { [bar] in await bar.load() }
    while cache.waiting == nil { await Task.yield() }
    stale.cancel()
    bar.discArtwork = nil
    bar.discOfficial = OfficialCoverQuery(id: "D")
    await bar.load()
    cache.resume("C"); await stale.value
    precondition(bar.displayed == ["B", "D-official"] && bar.zm.miniRenderedArtwork?.image == "D-official")
    bar.discOfficial = OfficialCoverQuery(id: "E")
    await bar.load()
    completions.removeFirst()()
    precondition(bar.displayed == ["D-official", "E-official"])
    completions.removeFirst()()
    precondition(bar.displayed == ["E-official"])
    bar.discOfficial = nil
    bar.reduceMotion = true
    await bar.load()
    precondition(bar.displayed == ["foil"] && completions.isEmpty)
    print("PASS: cold loads, one opaque handoff per album, cancellation, overlapping fades and real missing art")
}
await run()
"""
with tempfile.TemporaryDirectory(prefix="sidea-mini-disc-") as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text(swift)
    subprocess.run(["xcrun", "swift", str(path)], check=True, timeout=30)
