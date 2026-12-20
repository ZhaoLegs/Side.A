#!/usr/bin/env python3
"""PinLog writes only when ZoomLog is enabled (Release needs --log-interactions)."""
from pathlib import Path
import sys
root = Path(__file__).resolve().parents[1]
source = (root / "Side.A/Side.A/AppleMusicStore.swift").read_text()
start = source.index("enum PinLog {")
end = source.index("\n}", start) + 3
block = source[start:end]
if "guard ZoomLog.enabled else { return }" not in block:
    print("FAIL: PinLog must be gated by ZoomLog.enabled")
    sys.exit(1)
if "@autoclosure" not in block:
    print("FAIL: PinLog payload must be autclosured so disabled builds skip string work")
    sys.exit(1)
print("PASS: PinLog is opt-in with ZoomLog")
