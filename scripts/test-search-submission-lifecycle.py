#!/usr/bin/env python3
"""Exercise production submission keys with retries and data-source changes."""
import ast
from pathlib import Path
import subprocess
import tempfile

path = Path(__file__).with_name("test-search-album-count.py")
tree = ast.parse(path.read_text(), filename=str(path))
tree.body = [node for node in tree.body if not isinstance(node, ast.With)]
ns = {"__file__": str(path), "__name__": "search_lifecycle"}
exec(compile(tree, str(path), "exec"), ns)
view, extract = ns["view"], ns["extract"]
swift = ns["swift"].split("@MainActor func run() async {")[0]
key = extract(view, "private struct SearchExecutionKey") if "private struct SearchExecutionKey" in view else \
    "struct SearchExecutionKey: Hashable { let term: String; var revision = 0; var demoMode = false }"
key_getter = extract(view, "private var searchTaskKey:") if "private var searchTaskKey:" in view else \
    "var searchTaskKey: SearchExecutionKey { .init(term: submitted) }"
local_submit = extract(view, "private func submitSearch()") if "private func submitSearch()" in view else \
    "func submitSearch() { submitted = query.trimmingCharacters(in: .whitespacesAndNewlines) }"
zoom_submit = extract(view, "func submitSearch(_ raw: String)") if "func submitSearch(_ raw: String)" in view else ""
native_submit = extract(view, "func searchBarSearchButtonClicked(_ searchBar: UISearchBar)")
swift += key + r"""
@MainActor final class Zoom {
    var searchSubmitted = ""
    var searchSubmissionRevision = 0
    var searchBackdrop = false
""" + zoom_submit + r"""
}
@MainActor final class UISearchBar {
    var text: String? = ""
    var cancellations = 0
    func cancelKeyboardRequest() { cancellations += 1 }
}
@MainActor final class NativeSubmit {
    let zm = Zoom()
    let searchBar = UISearchBar()
""" + native_submit + r"""
}
@MainActor final class Submission {
    var query = "Artist"
    var submitted = ""
    var submissionRevision = 0
    var inline = false
    let zmInline = Zoom()
    let music = Music()
""" + key_getter + "\n" + local_submit + r"""
}
@MainActor func lifecycle() async {
    let input = Submission()
    input.submitSearch()
    let first = input.searchTaskKey
    input.submitSearch()
    check(input.searchTaskKey != first && input.submitted == "Artist",
          "Explicit resubmission of the same term must change task identity without clearing results")
    let native = NativeSubmit()
    native.searchBar.text = "  Artist  "
    native.searchBarSearchButtonClicked(native.searchBar)
    let revision = native.zm.searchSubmissionRevision
    native.searchBarSearchButtonClicked(native.searchBar)
    check(native.zm.searchSubmissionRevision != revision && native.zm.searchSubmitted == "Artist",
          "The native search key must issue a new submission even when the term is unchanged")
    check(native.searchBar.cancellations == 2 && native.zm.searchBackdrop,
          "Repeated submissions must retain native keyboard and backdrop behavior")
    let beforeSource = input.searchTaskKey
    input.music.demoLibraryEnabled = true
    check(input.searchTaskKey != beforeSource,
          "A completed search must refresh automatically when its demo/live data source changes")
    input.music.demoLibraryEnabled = false
    Server.reset()
    let search = Search()
    Server.failures = ["library:Artist:0", "catalog:Artist:0"]
    await search.runSearch()
    check(search.shownAlbums.isEmpty && !search.searching, "A failed search must finish Loading")
    check(search.searchFailed, "Request failures must be distinguished from a successful search with no matches")
    Server.failures = []
    Server.responses["catalog:Artist"] = [[album("recovered")]]
    input.submitSearch()
    if input.searchTaskKey != first { await search.runSearch() }
    check(search.shownAlbums.map(\.id) == ["album-recovered"]
          && Server.requests.filter { $0 == "catalog:Artist:0" }.count == 2,
          "Same-term retry must issue a second request and publish recovered results")

    Server.reset()
    search.music.demoLibraryEnabled = true
    search.music.collections = [.album(album("demo"), catalog: false)]
    await search.runSearch()
    search.music.demoLibraryEnabled = false
    Server.responses["catalog:Artist"] = [[album("live")]]
    search.music.collections = []
    await search.runSearch()
    check(search.shownAlbums.map(\.id) == ["album-live"],
          "Restarting the data-source task must clear completed preview results")

    Server.reset()
    let repeatRace = Search()
    repeatRace.submitted = "Night"
    Server.songResponses["catalog:Night"] = [song("old-night", "Night")]
    Server.owningAlbums["old-night"] = [album("old")]
    Server.suspended = ["song:old-night", "song:new-night"]
    let old = Task { await repeatRace.runSearch() }
    await Server.waitFor("song:old-night")
    Server.songResponses["catalog:Night"] = [song("new-night", "Night")]
    Server.owningAlbums["new-night"] = [album("new")]
    let new = Task { await repeatRace.runSearch() }
    await Server.waitFor("song:new-night")
    old.cancel()
    Server.release("song:old-night")
    await old.value
    check(repeatRace.searching && repeatRace.albums.isEmpty,
          "A superseded same-term request must not clear the newer Loading state or publish old albums")
    Server.release("song:new-night")
    await new.value
    check(repeatRace.shownAlbums.map(\.id) == ["album-new"] && repeatRace.music.verified == [["album-new"]],
          "Only the latest same-term request may publish results and verify albums")

    Server.reset()
    let sourceRace = Search()
    Server.suspended = ["library:Artist:0"]
    Server.responses["catalog:Artist"] = [[album("old-live")]]
    let live = Task { await sourceRace.runSearch() }
    await Server.waitFor("library:Artist:0")
    sourceRace.music.demoLibraryEnabled = true
    sourceRace.music.collections = [.album(album("current-demo"), catalog: false)]
    await sourceRace.runSearch()
    live.cancel()
    Server.release("library:Artist:0")
    await live.value
    check(sourceRace.shownAlbums.map(\.id) == ["album-current-demo"] && !sourceRace.searching,
          "A late live reply must not overwrite the restarted preview data source")
    if !failures.isEmpty { failures.forEach { print("FAIL: \($0)") }; exit(1) }
    print("PASS: same-term retry/races, source refresh/races, failure feedback and recovered live results")
}
Task { await lifecycle(); exit(0) }
dispatchMain()
"""
with tempfile.TemporaryDirectory(prefix="vinyl-search-lifecycle-") as temp:
    folder = Path(temp)
    (folder / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", str(folder / "main.swift"), "-o", str(folder / "check")], check=True)
    subprocess.run([str(folder / "check")], check=True, timeout=15)
assert view.count(".task(id: searchTaskKey) { await runSearch() }") == 2
assert ".onSubmit { submitSearch() }" in view
header = extract(view, "private final class NativeSearchHeaderController:")
assert "searchBar.delegate = self" in header and "zm.submitSearch(term)" in native_submit
