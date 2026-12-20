#!/usr/bin/env python3
"""Demo URLs must preserve pre-escaped English file names exactly once."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)

assert "private static func archiveURL(" in source, \
    "Pre-escaped demo paths are still double-encoded before AVPlayer receives them"
url_builder = blocks.block(source, "private static func archiveURL(").replace("private static ", "static ")
route = blocks.block(source, "enum DemoStreamRoute")

swift = r"""
import Foundation
enum DemoLibrary {
""" + url_builder + r"""
}
""" + route + r"""
@main struct Main {
    static func main() {
        let escaped = DemoLibrary.archiveURL(
            item: "musopen-chopin",
            path: "Nocturne%20Op.%209%20no.%202%20in%20E%20flat%20major.mp3"
        )!
        precondition(escaped.absoluteString.contains("Nocturne%20Op.%209%20no.%202%20in%20E%20flat%20major.mp3"))
        precondition(!escaped.absoluteString.contains("%2520"),
                     "Percent escapes in English catalogue names must not be encoded twice")
        let raw = DemoLibrary.archiveURL(item: "MusopenCollectionAsFlac",
                                         path: "Bach/Variation 1.mp3")!
        precondition(raw.absoluteString.hasSuffix("Bach/Variation%201.mp3"))
        let mirrors = DemoStreamRoute.urls(for: escaped)
        precondition(mirrors.count == 3 && mirrors.allSatisfy {
            $0.absoluteString.contains("Nocturne%20") && !$0.absoluteString.contains("%2520")
        })
        print("PASS: English demo paths use single percent encoding across mirrors")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="vinyl-demo-url-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(path / "main.swift"),
                    "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check")], check=True)
