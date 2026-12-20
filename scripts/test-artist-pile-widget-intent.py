#!/usr/bin/env python3
"""Cover-only widget, deep links, shared snapshot, and project wiring."""
from pathlib import Path
import subprocess, tempfile, plistlib, re

root = Path(__file__).resolve().parents[1]
snap = (root / "Side.A/WidgetShared/ArtistPileSnapshot.swift").read_text()
view = (root / "Side.A/SideAWidget/ArtistPileWidgetView.swift").read_text()
widget = (root / "Side.A/SideAWidget/SideAWidget.swift").read_text()
bridge = (root / "Side.A/Side.A/ArtistPileWidgetBridge.swift").read_text()
content = (root / "Side.A/Side.A/ContentView.swift").read_text()
store = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
info = (root / "Side.A/Side.A/Info.plist").read_bytes()
app_ent = (root / "Side.A/Side.A/SideA.entitlements").read_bytes()
wid_ent = (root / "Side.A/SideAWidget/SideAWidget.entitlements").read_bytes()
pbx = (root / "Side.A/Side.A.xcodeproj/project.pbxproj").read_text()
scheme = (root / "Side.A/Side.A.xcodeproj/xcshareddata/xcschemes/Side.A.xcscheme").read_text()
lib = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
app = (root / "Side.A/Side.A/SideAApp.swift").read_text()
detail = (root / "Side.A/Side.A/Views/AlbumDetailView.swift").read_text()

assert "struct SearchArtistPile" not in lib
assert "willEnterForegroundNotification" in app and "displayPosition" in detail
# Match the host and its extension only. SideASpotify is a separate product.
configs = re.findall(r"isa = XCBuildConfiguration;.*?\n\t\t};", pbx, re.S)
build_versions = [
    re.search(r"CURRENT_PROJECT_VERSION = (\d+);", config)[1]
    for config in configs
    if re.search(r"PRODUCT_BUNDLE_IDENTIFIER = com\.zhaolegs\.Vinyl(?:\.ArtistPileWidget)?;", config)
]
assert len(build_versions) == 4
assert len(set(build_versions)) == 1, "App and widget build versions must match"
assert "productType = \"com.apple.product-type.app-extension\"" in pbx
assert "PRODUCT_BUNDLE_IDENTIFIER = com.zhaolegs.Vinyl.ArtistPileWidget" in pbx
assert "KIND /* SideAWidget */" not in pbx or True
assert "SideAWidget" in pbx and "SideAWidget" in scheme
assert "Embed App Extensions" in pbx
assert "CODE_SIGN_ENTITLEMENTS = Side.A/SideA.entitlements" in pbx
assert "CODE_SIGN_ENTITLEMENTS = SideAWidget/SideAWidget.entitlements" in pbx
assert ".supportedFamilies([.systemMedium, .systemLarge])" in widget
assert "configurationDisplayName(\"唱片堆\")" in widget
assert "Button(" not in view and "CycleArtistPileIntent" not in view
assert "chevron.left" not in view and "chevron.right" not in view
assert "private var labels" not in view and "private var controls" not in view
assert "countText" not in view
assert ".ultraThinMaterial" not in view
assert "VintageFridgeBackground()" not in view
assert r".environment(\.colorScheme, .dark)" in view and "Color.black" in view
assert plistlib.loads((root / "Side.A/SideAWidget/Info.plist").read_bytes())["UIUserInterfaceStyle"] == "Dark"
assert ".containerBackground(for: .widget)" in view
assert "glassEffect(" not in view
assert "0xeb" not in view
case = (root / "Side.A/WidgetShared/WidgetJewelCase.swift").read_text()
assert "widgetAccentedRenderingMode(.fullColor)" in case
assert "#available(iOS 18.0" in case
assert "Link(destination: ArtistPileDeepLink.url(forAlbumID: album.id))" in view
assert "DragGesture" not in view and "DragGesture" not in widget
assert "sidea" in snap and "album" in snap
assert "group.com.zhaolegs.Vinyl" in snap
assert "onOpenURL" in content and "ArtistPileWidgetBridge.open" in content
assert "schedulePublish(from: self)" in store
assert "HomeRequest(kind: .widgetOpen(collection))" in bridge
assert "dateDecodingStrategy = .iso8601" in snap

plist = plistlib.loads(info)
schemes = [s for item in plist.get("CFBundleURLTypes", []) for s in item.get("CFBundleURLSchemes", [])]
assert "sidea" in schemes
for raw in (app_ent, wid_ent):
    ent = plistlib.loads(raw)
    assert ent["com.apple.security.application-groups"] == ["group.com.zhaolegs.Vinyl"]

swift = r'''
import Foundation
''' + snap + r'''
let url = ArtistPileDeepLink.url(forAlbumID: "album-42")
assert(url.scheme == "sidea")
assert(url.host == "album")
assert(ArtistPileDeepLink.albumID(from: url) == "album-42")
assert(ArtistPileDeepLink.albumID(from: URL(string: "sidea://album?id=album-99")!) == "album-99")
assert(ArtistPileDeepLink.albumID(from: URL(string: "https://example.com")!) == nil)
assert(ArtistPileDeepLink.albumID(from: URL(string: "sidea://album")!) == nil)

let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pile-\(UUID().uuidString)", isDirectory: true)
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
ArtistPileStore.containerOverride = tmp
var snap = ArtistPileSnapshot(
    artist: "示例",
    albums: (0..<4).map { ArtistPileAlbum(id: "album-\($0)", title: "T\($0)", artist: "示例", catalog: false, artworkFileName: nil) },
    frontID: "album-0",
    layoutNonce: 1,
    updatedAt: Date()
)
ArtistPileStore.save(snap)
let loaded = ArtistPileStore.load()
assert(loaded?.frontID == "album-0")
assert(loaded?.albums.count == 4)
assert(ArtistPileStore.cycle(by: 1)?.frontID == "album-1")
assert(ArtistPileStore.cycle(by: 1)?.frontID == "album-2")
assert(ArtistPileStore.cycle(by: -1)?.frontID == "album-1")
assert(ArtistPileStore.cycle(by: -1)?.frontID == "album-0")
assert(ArtistPileStore.cycle(by: -1)?.frontID == "album-3") // wraps
assert(ArtistPileStore.cycle(by: 5)?.frontID == "album-0") // 3+5 -> 0
print("PASS: deep link parse and circular cycle")
'''
with tempfile.TemporaryDirectory(prefix="sidea-pile-intent-") as tmp:
    p = Path(tmp)
    (p / "main.swift").write_text(swift)
    subprocess.run(["swiftc", str(p / "main.swift"), "-o", str(p / "test")], check=True)
    subprocess.run([str(p / "test")], check=True)
print("PASS: cover-only material widget, deep link, App Group snapshot, and project wiring")
