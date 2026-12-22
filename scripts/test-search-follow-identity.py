#!/usr/bin/env python3
"""Validate that the production follow action never persists a different artist."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
def extract(marker):
    return blocks.block(source, marker).replace("private ", "")
helpers = extract("private static func followArtistNameKey(") if "private static func followArtistNameKey(" in source else ""
trusted_call = 'await trusted.toggleFollow(artistName: "周杰伦", catalogArtistID: "jay")' \
    if "catalogArtistID: String?" in source else 'await trusted.toggleFollow(artistName: "周杰伦")'
predicate = 'existing.isFollowing("周杰伦", catalogArtistID: "jay")' \
    if "catalogArtistID:" in extract("func isFollowing(") else 'existing.isFollowing("周杰伦")'
repeat_call = 'await existing.toggleFollow(artistName: "周杰伦", catalogArtistID: "jay", followOnly: true)' \
    if "followOnly: Bool" in source else 'await existing.toggleFollow(artistName: "周杰伦", catalogArtistID: "jay")'
swift = r"""
import Foundation
struct MusicItemID { let rawValue: String }
struct Artist { let id: MusicItemID; let name: String }
struct Response { let artists: [Artist] }
@MainActor enum Server {
    static var artists: [Artist] = []
    static var requests = 0
}
struct MusicCatalogSearchRequest {
    let term: String; let types: [Any.Type]; var limit = 5
    @MainActor func response() async throws -> Response {
        Server.requests += 1
        return Response(artists: Server.artists)
    }
}
func L(_ string: String) -> String { string }
final class Feedback {
    var messages = [String]()
    func show(_ text: String) { messages.append(text) }
}
@MainActor final class Store {
    var usesSpotify = false
    let actionFeedback = Feedback()
    struct FollowedArtist { let id: String; let name: String }
    var followedArtists: [FollowedArtist] = []
    var accessGeneration = 0
    var homeFollowAdditionTokens: [String: UUID] = [:]
    var isAddingHomeFollows = false
    var homeFollowAdditionRevision = 0
    var saved = 0
    var refreshes = 0
    func canApply(_ generation: Int) -> Bool { generation == accessGeneration }
    func saveFollowed() { saved += 1 }
    func applyUnfollowToHome(forceVisibleUpdate: Bool) {}
    func refreshHome(reloadLibrary: Bool, reloadRecommendations: Bool) async {}
    func refreshNewReleases() async { refreshes += 1 }
""" + helpers + "\n" + extract("func isFollowing(") + "\n" + extract("func toggleFollow(") + r"""
}
@MainActor func run() async {
    let wrong = Store()
    Server.artists = [Artist(id: MusicItemID(rawValue: "tribute"), name: "Artist Tribute Band")]
    await wrong.toggleFollow(artistName: "Artist")
    assert(wrong.followedArtists.isEmpty && wrong.saved == 0 && wrong.refreshes == 0,
           "A non-matching first candidate must never be saved as the selected artist")
    assert(wrong.actionFeedback.messages.isEmpty)
    assert(!wrong.isAddingHomeFollows && wrong.homeFollowAdditionTokens.isEmpty,
           "Unresolved artist identity must release the pending follow transaction")
    let exact = Store()
    Server.artists += [Artist(id: MusicItemID(rawValue: "correct"), name: "ARTIST")]
    await exact.toggleFollow(artistName: "Artist")
    assert(exact.followedArtists.map(\.id) == ["correct"], "An exact match must win over the first partial candidate")
    assert(exact.actionFeedback.messages == ["关注成功"])
    let scripts = Store()
    Server.artists = [Artist(id: MusicItemID(rawValue: "jam"), name: "蕭敬騰")]
    await scripts.toggleFollow(artistName: "萧敬腾")
    assert(scripts.followedArtists.map(\.id) == ["jam"], "Traditional/simplified artist names must share verified identity")
    let trusted = Store()
    Server.artists = [Artist(id: MusicItemID(rawValue: "wrong"), name: "Jay Tribute Band")]
    let before = Server.requests
""" + trusted_call + r"""
    assert(trusted.followedArtists.map(\.id) == ["jay"] && trusted.followedArtists.first?.name == "周杰伦"
           && Server.requests == before, "A catalog artist ID from the result must preserve its localized display name")
    let existing = Store()
    existing.followedArtists = [.init(id: "jay", name: "Jay Chou")]
""" + f"""
    assert({predicate}, "A localized caption must recognize an already-followed catalog artist ID")
    {repeat_call}
    assert({predicate} && existing.followedArtists.count == 1 && existing.saved == 0,
           "A repeated Follow action must remain followed without writing or accidentally unfollowing")
""" + r"""
    assert(existing.actionFeedback.messages.isEmpty)
    await existing.toggleFollow(artistName: "周杰伦", catalogArtistID: "jay")
    assert(existing.actionFeedback.messages == ["已取消关注"])
    print("PASS: reject wrong candidate, choose exact match, normalize script variants and follow verified catalog ID")
}
Task { await run(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-follow-identity-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=10)
