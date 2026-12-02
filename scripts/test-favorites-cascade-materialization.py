#!/usr/bin/env python3
"""Keep small favorite cascades fully mounted from their first appearance."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = (root / "Vinyl/Vinyl/Views/LibraryView.swift").read_text()


def block(marker):
    assert marker in source, f"Missing cascade materialization policy: {marker}"
    start = source.index(marker)
    opening = source.index("{", start)
    depth, end = 1, opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end].removeprefix("private ")


policy = block("private enum CascadeMaterializationPolicy")
cascade_start = source.index("struct CascadeView")
cascade_end = source.index("\n/// 349 (t1238u", cascade_start)
cascade = source[cascade_start:cascade_end]
assert "caseStack(eager: CascadeMaterializationPolicy.rendersAllInitially(itemCount: rowItems.count)" in cascade
assert "VStack(spacing: spacing" in cascade and "LazyVStack(spacing: spacing" in cascade

checks = r"""
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}
check(CascadeMaterializationPolicy.rendersAllInitially(itemCount: 10),
      "ten favorites must all mount when the page opens")
check(CascadeMaterializationPolicy.rendersAllInitially(itemCount: CascadeMaterializationPolicy.eagerItemLimit),
      "the eager boundary must be inclusive")
check(!CascadeMaterializationPolicy.rendersAllInitially(itemCount: CascadeMaterializationPolicy.eagerItemLimit + 1),
      "larger collections must retain lazy rendering")
print("PASS: small favorite cascades mount all CDs immediately; large collections stay lazy.")
"""

with tempfile.TemporaryDirectory(prefix="vinyl-favorites-cascade-") as temp:
    folder = Path(temp)
    swift = folder / "main.swift"
    swift.write_text("import Foundation\n" + policy + "\n" + checks)
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", "-sdk", sdk, str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
