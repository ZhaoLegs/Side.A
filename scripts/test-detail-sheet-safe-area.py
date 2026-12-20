#!/usr/bin/env python3
"""Run the production sheet container in real iOS SwiftUI, without touch injection.

Requires a booted simulator, passed with --simulator. Unlike the arithmetic
layout test, this exercises ignoresSafeArea in UIHostingController/fullScreenCover.
Only the album content is replaced with measured header/cover/player rectangles.
"""
from pathlib import Path
import argparse
import importlib.util
import json
import plistlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--simulator", required=True)
args = parser.parse_args()
library = (root / "Side.A/Side.A/Views/LibraryView.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", root / "scripts/check-crate-motion.py")
blocks = importlib.util.module_from_spec(spec)
spec.loader.exec_module(blocks)
viewport = blocks.block(library, "struct DetailSheetViewport")
if "struct DetailSheetContainer" in library:
    container = blocks.block(library, "struct DetailSheetContainer")
    start = library.index("DetailSheetContainer(viewport:", library.index(".fullScreenCover("))
    end = library.index(".presentationBackground", start)
    rendering = library[start:end]
else:
    container = ""
    start = library.index("detailPage(native: true)")
    end = library.index(".presentationBackground", start)
    rendering = library[start:end]
rendering = rendering.replace("zm.sheetViewport", "viewport").replace("zm.sheetDrag", "drag")
swift = r'''
import SwiftUI
import UIKit
struct DetailPullGeometryProbe: ViewModifier {
    let label: String
    func body(content: Content) -> some View { content }
}
@MainActor final class Metrics {
    static let shared = Metrics()
    var y: [String: CGFloat] = [:]
}
struct Position: View {
    let name: String
    var body: some View {
        GeometryReader { g in
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                    Metrics.shared.y[name] = $0
                }
                .onAppear { Metrics.shared.y[name] = g.frame(in: .global).minY }
        }
    }
}
''' + viewport + "\n" + container + r'''
struct Root: View {
    @State private var presented = false
    @State private var drag: CGFloat = 0
    @State private var viewport: DetailSheetViewport? = .init(
        size: CGSize(width: 402, height: 874), topInset: 62, bottomInset: 34)
    @State private var started = false
    func detailPage(native: Bool) -> some View {
        ZStack(alignment: .top) {
            GeometryReader { _ in Color.clear }
            VStack(spacing: 0) {
                Color.yellow.frame(height: 32).background(Position(name: "header"))
                Color.cyan.frame(height: 240).padding(.top, 50).background(Position(name: "cover"))
                Spacer()
                Color.orange.frame(height: 44).background(Position(name: "player"))
            }
            .padding(.top, viewport?.topInset ?? 0)
            .padding(.bottom, viewport?.bottomInset ?? 0)
            .background(Color.gray)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12))
            .ignoresSafeArea(.container, edges: [])
        }
        .ignoresSafeArea(.container, edges: [])
    }
    var body: some View {
        Color.green.ignoresSafeArea()
            // Capture the measured window before presentation. A closure with no
            // state dependency can otherwise retain the 402 x 874 initial stub.
            .fullScreenCover(isPresented: $presented) { [viewport] in
''' + rendering + r'''
                    .presentationBackground(.clear)
                    .interactiveDismissDisabled(true)
            }
            .task {
                guard !started else { return }
                started = true
                try? await Task.sleep(for: .milliseconds(500))
                let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows).first(where: \.isKeyWindow)!
                viewport = DetailSheetViewport(size: window.bounds.size,
                    topInset: window.safeAreaInsets.top, bottomInset: window.safeAreaInsets.bottom)
                try? await Task.sleep(for: .milliseconds(200))
                presented = true
                try? await Task.sleep(for: .seconds(1))
                var rows: [[String: Any]] = []
                var failures: [String] = []
                let initial = Metrics.shared.y
                if let y = initial["header"], abs(y - window.safeAreaInsets.top) > 0.01 {
                    failures.append("Header must start at the measured window inset")
                }
                let samples: [CGFloat] = [0, 0.25, 0.5, 1, 2, 5, 10, 20, 40, 47.75, 48, 48.25,
                                         50, 62, 80, 100, 180, 100, 80, 50, 48.25, 48, 40, 10, 1, 0]
                for distance in samples {
                    var quiet = Transaction(); quiet.disablesAnimations = true
                    withTransaction(quiet) { drag = distance }
                    try? await Task.sleep(for: .milliseconds(120))
                    for name in ["header", "cover", "player"] {
                        guard let before = initial[name], let after = Metrics.shared.y[name] else {
                            failures.append("Missing geometry for \(name)")
                            continue
                        }
                        let actual = after - before
                        rows.append(["element": name, "input": distance, "actual": actual])
                        if abs(actual - distance) > 0.01 {
                            failures.append("\(name): input \(distance)pt moved \(actual)pt")
                        }
                    }
                }
                let report: [String: Any] = [
                    "samples": rows, "failures": failures,
                    "window": ["width": window.bounds.width, "height": window.bounds.height,
                               "top": window.safeAreaInsets.top, "bottom": window.safeAreaInsets.bottom]
                ]
                let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                    .write(to: dir.appendingPathComponent("result.json"))
                print("SAFE AREA TEST COMPLETE")
                exit(0)
            }
    }
}
@main struct Probe: App { var body: some Scene { WindowGroup { Root() } } }
'''

identifier = "com.local.VinylSheetRegression"
with tempfile.TemporaryDirectory(prefix="vinyl-sheet-runtime-") as temporary:
    folder = Path(temporary)
    app = folder / "SheetRegression.app"
    app.mkdir()
    source = folder / "Probe.swift"
    source.write_text(swift)
    (app / "Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": identifier, "CFBundleExecutable": "SheetRegression",
        "CFBundleName": "SheetRegression", "CFBundlePackageType": "APPL",
        "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
        "MinimumOSVersion": "17.0", "UIDeviceFamily": [1], "UILaunchScreen": {},
        "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait"],
    }))
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-path"], text=True).strip()
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", "-sdk", sdk,
                    "-target", "arm64-apple-ios17.0-simulator", str(source),
                    "-o", str(app / "SheetRegression")], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", str(app)], check=True)
    subprocess.run(["xcrun", "simctl", "install", args.simulator, str(app)], check=True, timeout=60)
    try:
        subprocess.run(["xcrun", "simctl", "launch", "--console", "--terminate-running-process",
                        args.simulator, identifier], check=True, timeout=60)
        container_path = Path(subprocess.check_output(
            ["xcrun", "simctl", "get_app_container", args.simulator, identifier, "data"], text=True).strip())
        report = json.loads((container_path / "Documents/result.json").read_text())
        print(json.dumps(report, ensure_ascii=False, indent=2))
        assert not report["failures"], "Real SwiftUI layout did not follow the requested displacement"
        assert len(report["samples"]) == 78
    finally:
        subprocess.run(["xcrun", "simctl", "uninstall", args.simulator, identifier], check=False, timeout=30)
print("PASS: real SwiftUI header/cover/player follow all 26 pull and return distances without safe-area jumps")
