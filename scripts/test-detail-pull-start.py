#!/usr/bin/env python3
"""Compile production pull state and cover callback; test first-pixel motion, return and touch ownership.
No simulator/device UI is used. The recognizers' minimumDistance is checked separately.
"""
from pathlib import Path
import importlib.util,re,subprocess,tempfile
root=Path(__file__).resolve().parents[1]
s=(root/'Side.A/Side.A/Views/AlbumDetailView.swift').read_text()
spec=importlib.util.spec_from_file_location('blocks',Path(__file__).with_name('check-crate-motion.py'))
blocks=importlib.util.module_from_spec(spec);spec.loader.exec_module(blocks)
cover=blocks.block(s,'private var coverPull: some Gesture')
blank=blocks.block(s,'private struct LyricsBlankPullArea: View')
assert 'DragGesture(minimumDistance: 0,' in cover
assert 'DragGesture(minimumDistance: 0,' in blank
assert 'DragGesture(minimumDistance: 10,' in blocks.block(s,'private var albumSwipe: some Gesture')
# Compile the actual cover onChanged body, not a separate restatement of the displacement math.
changed=blocks.block(cover,'.onChanged { v in').split('{ v in',1)[1].rsplit('}',1)[0]
swift=r'''
import Foundation
import CoreGraphics
struct V { var translation: CGSize; var startLocation=CGPoint(x:100,y:100) }
enum ZoomLog { static func log(_ text: String) {} }
enum DetailPullDiagnostics { static func end() {} }
final class Cover {
 static let edgeZone:CGFloat=28
 var lyricsMode=false, lyricsClosePending=false, swipeBusy=false
 var allowsSheetPullDismiss=true, landed=true, closing=false, lyricsSideUp=false
 var coverAxisV:Bool?, swipeAxisH:Bool?, pullingDown=false, pullRejectLogged=false
 var coverPullEligibility=DetailPullEligibility()
 var y:CGFloat=0
 func userInteracted(dragging: Bool) {}
 func cancelDismissDrag() { y=0 }
 func beginDismissDrag(_ dy:CGFloat) { y=max(0,dy) }
 func update(_ v:V) {
'''+changed+r'''
 }
}
'''+blocks.block(s,'struct DetailPullEligibility')+'\n'+blocks.block(s,'struct LyricsBlankPullState')+r'''
func check(_ ok: @autoclosure ()->Bool,_ msg:String) { if !ok() { fatalError(msg) } }
let c=Cover()
c.update(V(translation:.zero))
check(c.coverAxisV == nil && !c.pullingDown,"touch-down must not lock or start dismissal")
for dy:CGFloat in [0.25,0.5,1,2,5,9,10,11,40,8,1,0,0.5] {
 c.update(V(translation:CGSize(width:0,height:dy)))
 check(c.y==dy,"cover first segment and reversal must retain full translation; no 10pt dead zone")
}
let jitter=Cover()
jitter.update(V(translation:CGSize(width:0.5,height:0.25)))
check(jitter.coverAxisV == nil,"subpixel sideways jitter must remain undecided")
jitter.update(V(translation:CGSize(width:0.5,height:2)))
check(jitter.y==2,"downward motion after initial sideways jitter must retain its full distance")
let sideways=Cover()
sideways.update(V(translation:CGSize(width:12,height:1)))
sideways.update(V(translation:CGSize(width:12,height:40)))
check(!sideways.pullingDown,"a committed horizontal drag must not become a late dismissal")
let ownedByPager=Cover()
ownedByPager.swipeAxisH=true
ownedByPager.update(V(translation:CGSize(width:0,height:20)))
check(!ownedByPager.pullingDown,"the pager's committed gesture must not also dismiss")
var l=LyricsBlankPullState()
check(l.update(translation:.zero,enabled:true)==nil,"blank touch-down must remain undecided")
for dy:CGFloat in [0.25,0.5,1,2,5,9,10,11,120,8,1,0] {
 check(l.update(translation:CGSize(width:0,height:dy),enabled:true)==dy,"blank first segment and reversal must follow exactly")
}
check(l.finish(predictedHeight:0)==false,"a pull returned to zero must cancel even after passing 100pt")
var short=LyricsBlankPullState()
_ = short.update(translation:CGSize(width:0,height:5),enabled:true)
check(short.finish(predictedHeight:5)==false,"motion is not the close threshold")
var finish=LyricsBlankPullState()
_ = finish.update(translation:CGSize(width:0,height:101),enabled:true)
check(finish.finish(predictedHeight:101)==true,"existing 100pt close threshold unchanged")
var scroll=LyricsBlankPullState()
check(scroll.update(translation:CGSize(width:0,height:-0.25),enabled:true)==nil,"upward scroll must not hand off into dismiss")
check(scroll.update(translation:CGSize(width:0,height:80),enabled:true)==nil,"same rejected touch cannot become late dismiss")
check(scroll.finish(predictedHeight:500)==nil,"scroll ownership must not close page")
var horizontal=LyricsBlankPullState()
check(horizontal.update(translation:CGSize(width:12,height:0.25),enabled:true)==nil,"horizontal ownership unchanged")
check(horizontal.update(translation:CGSize(width:12,height:60),enabled:true)==nil,"horizontal touch must not hand off late")
var blankJitter=LyricsBlankPullState()
check(blankJitter.update(translation:CGSize(width:0.5,height:0.25),enabled:true)==nil,"blank jitter must remain undecided")
check(blankJitter.update(translation:CGSize(width:0.5,height:2),enabled:true)==2,"blank downward motion must recover from subpixel sideways jitter")
let page=Cover();page.allowsSheetPullDismiss=false;page.update(V(translation:CGSize(width:0,height:2)))
check(!page.pullingDown,"non-sheet cover must not gain new close gesture")
// Qualification is latched at touch start, never acquired from accumulated movement.
let gatePairs: [((Cover) -> Void, (Cover) -> Void)] = [
 ({ $0.landed = false }, { $0.landed = true }),
 ({ $0.swipeBusy = true }, { $0.swipeBusy = false }),
 ({ $0.lyricsMode = true }, { $0.lyricsMode = false }),
 ({ $0.lyricsClosePending = true }, { $0.lyricsClosePending = false }),
 ({ $0.lyricsSideUp = true }, { $0.lyricsSideUp = false }),
 ({ $0.swipeAxisH = true }, { $0.swipeAxisH = nil })
]
for (block, allow) in gatePairs {
 let gated = Cover(); block(gated)
 gated.update(V(translation:.zero))
 gated.update(V(translation:CGSize(width:0,height:0.5)))
 allow(gated)
 gated.update(V(translation:CGSize(width:0,height:62)))
 check(gated.y == 0 && !gated.pullingDown,"initially rejected touch must not late-join at 62pt")
}
let invalidated = Cover()
invalidated.update(V(translation:CGSize(width:0,height:2)))
invalidated.swipeBusy = true
invalidated.update(V(translation:CGSize(width:0,height:8)))
invalidated.swipeBusy = false
invalidated.update(V(translation:CGSize(width:0,height:62)))
check(invalidated.y == 0 && !invalidated.pullingDown,"mid-touch invalidation must cancel once, not rejoin")
var ownership = DetailPullEligibility()
check(!ownership.accepts(false) && !ownership.accepts(true),"qualification cannot upgrade mid-touch")
ownership.reset()
check(ownership.accepts(true),"a new eligible touch must be allowed without losing its first displacement")
var gatedBlank = LyricsBlankPullState()
_ = gatedBlank.update(translation:.zero,enabled:false)
check(gatedBlank.update(translation:CGSize(width:0,height:62),enabled:true) == nil,
      "blank lyric area cannot late-join when enabled changes")
_ = gatedBlank.cancel()
check(gatedBlank.update(translation:CGSize(width:0,height:0.25),enabled:true) == 0.25,
      "fresh lyric drag follows its first small displacement")
print("PASS: initial rejected-to-allowed, permanent rejection, fresh ownership reset and mid-touch cancellation")
print("PASS: first-pixel motion, initial jitter, pager ownership, reversal, unchanged close threshold and scroll ownership")
'''
with tempfile.TemporaryDirectory(prefix='sidea-pull-start-') as td:
 p=Path(td);(p/'main.swift').write_text(swift)
 subprocess.run(['xcrun','swiftc',str(p/'main.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True)
