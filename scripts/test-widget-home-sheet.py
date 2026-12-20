#!/usr/bin/env python3
# Execute production widget handoff with a controlled scheduler.
from pathlib import Path
import subprocess,tempfile
root=Path(__file__).resolve().parents[1]
lib=(root/'Side.A/Side.A/Views/LibraryView.swift').read_text()
bridge=(root/'Side.A/Side.A/ArtistPileWidgetBridge.swift').read_text()
a=lib.index('    private func openWidgetAlbum(');b=lib.index('    /// 迷你播放条点击',a)
helper=lib[a:b].replace('private func','func',1)
a=lib.index('enum DetailCloseReason:');b=lib.index('    /// 关注 crate',a)
close=lib[a:b]+'}\n'
assert 'zoom.homeRequest = HomeRequest(kind: .widgetOpen(collection))' in bridge
assert 'guard let zoom, zoom.homeStartupReady else { return }' in bridge
assert 'case .widgetOpen(let c):\n                        openWidgetAlbum(c, requestID: r.id)' in lib
assert 'onClose: { close(haptic: true, reason: .button) }' in lib
assert 'onGestureClose: { closeFromGesture() }' in lib
assert 'if alreadySheet || reason == .gesture { return .slide }' in close
swift='import Foundation\n'+close+r'''
struct MusicCollection { let id: String }
struct HomeRequest { let id = UUID() }
enum Tab { case library, favorites }
class Zoom {
 var homeRequest: HomeRequest?
 var homeStartupReady = false
 var pendingOpen: (() -> Void)?
 var tab = Tab.favorites
 var inlineSearch = true
 var showSettings = false
 var fromFavorites = true
 var searchResultOpen = true
 var searchSheetPresent = true
 var searchOpenedID: String?
 var externalOrigin: Int? = 1
 var extPageList: [Int]? = [1]
 var rowEntry = true
 var caseEntry = true
 var crateDetail = true
 var openFromMini = true
 var flyToTile = true
 var sheetEntry = false
}
struct Deadline {
 static func now() -> Deadline { Deadline() }
 static func + (lhs: Deadline, rhs: Double) -> Deadline {
  precondition(rhs >= 0.2, "Home overlay must finish before detail")
  return lhs
 }
}
class DispatchQueue {
 static let main = DispatchQueue()
 var jobs: [() -> Void] = []
 func asyncAfter(deadline: Deadline, execute: @escaping () -> Void) { jobs.append(execute) }
 func flush() { let batch=jobs; jobs=[]; for job in batch { job() } }
}
class Host {
 let zm = Zoom()
 var presented = false
 var closing = false
 var opens: [String] = []
 var autoplay: [Bool] = []
 var closes = 0
 func openAsSheet(_ c: MusicCollection, startPlayback: Bool) {
  precondition(zm.tab == .library && !zm.inlineSearch)
  precondition(!zm.fromFavorites && !zm.caseEntry && !zm.openFromMini)
  zm.sheetEntry = true
  presented = true
  opens.append(c.id); autoplay.append(startPlayback)
 }
 func close() { closes += 1; closing = true }
 func completeClose() {
  presented = false; closing = false
  let next = zm.pendingOpen; zm.pendingOpen = nil; next?()
 }
''' + helper + r'''
}
let c = MusicCollection(id: "album-42")
let host = Host()
let request = HomeRequest(); host.zm.homeRequest = request
host.openWidgetAlbum(c, requestID: request.id)
DispatchQueue.main.flush()
precondition(host.opens.isEmpty, "Cold home not ready must not present")
host.zm.homeStartupReady = true
host.openWidgetAlbum(c, requestID: request.id)
precondition(host.zm.tab == .library && host.opens.isEmpty, "Home first; presentation later")
DispatchQueue.main.flush()
precondition(host.opens == [c.id] && host.autoplay == [true], "Preserve autoplay argument")
precondition(DetailCloseRouting.style(reason: .button, paged: false, alreadySheet: host.zm.sheetEntry) == .slide)
precondition(DetailCloseRouting.style(reason: .gesture, paged: true, alreadySheet: host.zm.sheetEntry) == .slide)
let next = HomeRequest(); host.zm.homeRequest = next
host.openWidgetAlbum(MusicCollection(id: "album-43"), requestID: next.id)
precondition(host.closes == 1 && host.opens.count == 1, "Hot detail closes before replacement")
host.completeClose()
precondition(host.opens.count == 1, "Home before queued sheet")
DispatchQueue.main.flush()
precondition(host.opens == ["album-42", "album-43"])
let stale = Host(); stale.zm.homeStartupReady = true
let old = HomeRequest(); stale.zm.homeRequest = old
stale.openWidgetAlbum(c, requestID: old.id)
stale.zm.homeRequest = HomeRequest()
DispatchQueue.main.flush()
precondition(stale.opens.isEmpty, "Newer navigation invalidates delayed widget open")
let background = Host(); background.zm.homeStartupReady = true
let warm = HomeRequest(); background.zm.homeRequest = warm
background.openWidgetAlbum(c, requestID: warm.id)
precondition(background.opens.isEmpty && background.zm.tab == .library)
DispatchQueue.main.flush()
precondition(background.opens == [c.id])
print("PASS: cold/foreground home first, shared bottom sheet/autoplay, serialization, stale requests, unified slide close")
'''
with tempfile.TemporaryDirectory(prefix='widget-home-sheet-') as temp:
 p=Path(temp);(p/'main.swift').write_text(swift)
 subprocess.run(['swiftc',str(p/'main.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True)
