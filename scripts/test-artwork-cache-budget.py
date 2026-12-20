#!/usr/bin/env python3
"""Ensure artwork caching stays bounded and CD-sized on long-lived home sessions."""
from pathlib import Path
import sys

source = (Path(__file__).resolve().parents[1] / "Side.A/Side.A/AppleMusicViews.swift").read_text()


def block(marker):
    if marker not in source:
        return ""
    start = source.index(marker)
    opening = source.index("{", start)
    depth = 1
    end = opening + 1
    while depth:
        depth += (source[end] == "{") - (source[end] == "}")
        end += 1
    return source[start:end]


image_load = block("func image(for url:")
store = block("private func store(")
prefetch = block("func prefetchAfterHomeSettles(")
warm = block("func warmCached(_ items:")
trim = block("private func scheduleTrim()")
compact = block("private func compactOnDisk")

checks = {
    "memory_budget_reduced": "static let memoryLimit = 64 * 1024 * 1024" in source
    and "memory.totalCostLimit = Self.memoryLimit" in source,
    "disk_budget_reduced": "static let diskLimit = 80 * 1024 * 1024" in source,
    "home_cover_size_is_bounded": "static let homeCoverPixelSize = 768" in source
    and "pixelSize: Int = ArtworkCache.homeCoverPixelSize" in prefetch
    and prefetch.index("guard !items.isEmpty") < prefetch.index("Task.sleep")
    and "func warmCached(_ items: [OfficialCoverQuery], pixelSize: Int = ArtworkCache.homeCoverPixelSize)" in source,
    "large_downloads_are_compacted": "private func compactDiskData(_ data: Data)" in source
    and "private func compactOnDisk(_ data: Data, at file: URL)" in source
    and "compactOnDisk(data, at: f)" in image_load
    and "CGImageDestinationCreateWithData" in source,
    "writes_schedule_disk_trim": "private func scheduleTrim()" in source
    and "if source == 2 { scheduleTrim() }" in store,
    "trim_bursts_and_allow_trailing_writes": "guard !trimScheduled" in trim
    and trim.index("trimScheduled = true") < trim.index("io.asyncAfter")
    < trim.index("self.trimScheduled = false") < trim.index("self.trim()"),
    "compaction_preserves_display_latency": "Task.detached(priority: .utility)" in compact,
    "compaction_skips_evicted_files": compact.index("io.async") < compact.index("fileExists")
    < compact.index("compacted.write"),
}

failed = [name for name, passed in checks.items() if not passed]
if failed:
    print("FAIL: " + ", ".join(failed))
    sys.exit(1)

print("PASS: artwork cache uses bounded CD-sized warming, background compaction, and incremental trimming.")
