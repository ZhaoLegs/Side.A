#!/usr/bin/env python3
"""Remote demo stream failures must fall back to local audible playback."""
import importlib.util
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
spec = importlib.util.spec_from_file_location("blocks", Path(__file__).with_name("check-crate-motion.py"))
blocks = importlib.util.module_from_spec(spec); spec.loader.exec_module(blocks)

player = blocks.block(source, "final class DemoAudioPlayer")
failed = player[player.index("private func failed(item:"):player.index("private var resumeAt:", player.index("private func failed(item:"))]
assert "startFallback(replacing: item)" in failed, \
    "A final remote-stream failure still surfaces the unavailable error instead of preserving demo playback"
assert "numberOfLoops" not in player
assert "DemoFallbackAudio.item(duration: current?.duration)" in player
assert ".AVPlayerItemDidPlayToEndTime" in blocks.block(player, "private func install(_ item:")
assert "onQueueEnd?()" in blocks.block(player, "private func ended()")
assert "player.seek(to: .zero)" in blocks.block(player, "func toggle()")
asset = blocks.block(source, "enum DemoFallbackAudio")

swift = r"""
import Foundation
import AVFoundation
""" + asset + r"""
@main struct Main {
    @MainActor static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let url = try DemoFallbackAudio.fileURL(in: directory)
        let data = try Data(contentsOf: url)
        precondition(data.count > 44)
        precondition(String(decoding: data.prefix(4), as: UTF8.self) == "RIFF")
        precondition(String(decoding: data[8..<12], as: UTF8.self) == "WAVE")
        let (item, length) = try await DemoFallbackAudio.item(duration: 7.25, in: directory)
        let duration = try await item.asset.load(.duration)
        precondition(length == 7.25 && abs(duration.seconds - 7.25) < 0.001)
        let tracks = try await item.asset.loadTracks(withMediaType: .audio)
        precondition(tracks.count == 1)
        print("PASS: procedural fallback forms a finite native audio item at the requested duration")
    }
}
"""
with tempfile.TemporaryDirectory(prefix="vinyl-demo-fallback-") as temp:
    path = Path(temp)
    (path / "main.swift").write_text(swift)
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", str(path / "main.swift"),
                    "-o", str(path / "check")], check=True)
    subprocess.run([str(path / "check"), str(path / "audio")], check=True, timeout=20)
