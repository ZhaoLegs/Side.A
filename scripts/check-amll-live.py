#!/usr/bin/env python3
"""Opt-in live AMLL check. Requires network access and Xcode. No lyrics are printed or saved."""
from pathlib import Path
import subprocess
import tempfile


root = Path(__file__).resolve().parents[1]
swift = r"""
import Foundation

@main
struct AMLLLiveCheck {
    static func main() async {
        do {
            guard let fetch = try await AMLLTiming.load(catalogID: "535824738", duration: 269),
                  case .synced(let lines) = fetch.result, let first = lines.first else {
                print("FAIL: 535824738 did not return synced lyrics")
                exit(1)
            }
            let timed = lines.filter(\.hasWordTiming).count
            guard timed > 30, abs(first.time - 29.2) < 0.2 else {
                print("FAIL: 535824738 returned \(timed) timed lines starting at \(first.time)s")
                exit(1)
            }
            guard try await AMLLTiming.load(catalogID: "1384259102", duration: nil) == nil else {
                print("FAIL: expected a missing entry for 1384259102, check the live catalog")
                exit(1)
            }
            print("PASS: 535824738 has \(timed)/\(lines.count) timed lines starting at \(first.time)s. Missing entry returned nil.")
        } catch {
            print("FAIL: AMLL live request failed (\((error as NSError).domain) \((error as NSError).code))")
            exit(1)
        }
    }
}
"""

if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="sidea-amll-live-") as temp:
        folder = Path(temp)
        (folder / "Check.swift").write_text(swift)
        subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(root / "Side.A/Side.A/LyricsData.swift"),
                        str(folder / "Check.swift"), "-o", str(folder / "check")], check=True)
        subprocess.run([str(folder / "check")], check=True, timeout=35)
