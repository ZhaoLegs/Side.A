#!/usr/bin/env python3
"""Exercise the production follow filter, including non-catalog artist fallback."""
from pathlib import Path
import subprocess, tempfile, sys

root = Path(sys.argv[1]) if len(sys.argv)>1 else Path(__file__).resolve().parents[1]
store = (root / 'Side.A/Side.A/AppleMusicStore.swift').read_text()
source = store.split("enum HomeFollowFilter {", 1)[1].split("\n}", 1)[0]
swift = r'''
import Foundation
struct MusicCollection {
    let id, artist: String
    var catalogArtistID: String? = nil
}
enum HomeFollowFilter {
''' + source + r'''
}
let follows = ["a":"周杰伦", "b":"Björk"]
let shelf = [MusicCollection(id:"1",artist:" 周杰倫  "),
             MusicCollection(id:"2",artist:"ＢJÖRK"),
             MusicCollection(id:"3",artist:"Björk",catalogArtistID:"c"),
             MusicCollection(id:"4",artist:"周杰倫"),
             MusicCollection(id:"5",artist:"other",catalogArtistID:"c")]
let ids = HomeFollowFilter.scoped(shelf, onlyFollowed:true, followedArtistNames:follows,
                                  artistOwnership:["4":["c"], "5":["b"]]).map(\.id)
precondition(ids == ["1","2","5"])
precondition(HomeFollowFilter.scoped(shelf,onlyFollowed:true,followedArtistNames:[:],artistOwnership:[:]).isEmpty)
precondition(HomeFollowFilter.scoped(shelf,onlyFollowed:false,followedArtistNames:[:],artistOwnership:[:]).count == shelf.count)
let many = (0..<500).map { MusicCollection(id:String($0),artist:"歌手\($0 % 100)") }
let names = Dictionary(uniqueKeysWithValues:(0..<50).map{(String($0),"歌手\($0)")})
let times = (0..<5).map { _ -> Double in
    let start = DispatchTime.now().uptimeNanoseconds
    let result = HomeFollowFilter.scoped(many,onlyFollowed:true,followedArtistNames:names,artistOwnership:[:])
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    precondition(result.count == 250 && result.last?.id == "449")
    return Double(elapsed) / 1e6
}
print("PASS 500 library albums, 50 follows, no catalog ID, median ms",times.sorted()[2])
'''
with tempfile.TemporaryDirectory() as temp:
    file = Path(temp) / 'main.swift'
    file.write_text(swift)
    subprocess.run(['xcrun','swiftc','-O',file,'-o',file.with_suffix('')],check=True)
    subprocess.run([file.with_suffix('')],check=True)
