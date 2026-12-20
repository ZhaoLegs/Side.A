#!/usr/bin/env python3
"""Check localization completeness and actual compiled bundle lookup/formatting."""
import argparse
import importlib.util
import json
from pathlib import Path
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source_root = root / "Side.A/Side.A"
catalog_path = source_root / "Localizable.xcstrings"
catalog = json.loads(catalog_path.read_text())
strings = catalog["strings"]
languages = ["de", "en", "es", "fr", "ja", "ko", "zh-Hans", "zh-Hant"]
calls = re.compile(r'\bL\("((?:[^"\\]|\\.)*)"\)')
used = {}
for path in source_root.rglob("*.swift"):
    text = path.read_text()
    for match in calls.finditer(text):
        try:
            key = json.loads('"' + match.group(1) + '"')
        except json.JSONDecodeError:
            continue
        used.setdefault(key, []).append(f"{path.relative_to(root)}:{text[:match.start()].count(chr(10)) + 1}")
missing = {key: places for key, places in used.items() if key not in strings}
assert not missing, f"Missing catalog keys cause Chinese fallback: {missing}"

specifier = re.compile(r'%(?:\d+\$)?(?:lld|d|@|f|ld)')
for key, entry in strings.items():
    localizations = entry.get("localizations", {})
    for language in languages:
        unit = localizations.get(language, {}).get("stringUnit", {})
        value = unit.get("value", "")
        assert value and unit.get("state") == "translated", f"{language}: incomplete {key!r}"
        assert sorted(specifier.findall(value)) == sorted(specifier.findall(key)), \
            f"{language}: changed formatting arguments in {key!r}"
        if language in ["de", "en", "es", "fr", "ko"]:
            assert not re.search(r"[\u3400-\u9fff]", value), f"{language}: Chinese leaked into {key!r}"
print(f"PASS: {len(used)} static localization keys; {len(strings)} entries complete in eight languages")

parser = argparse.ArgumentParser()
parser.add_argument("--bundle", type=Path, help="Validate the archived iOS app's compiled language resources")
args = parser.parse_args()
spec = importlib.util.spec_from_file_location("motion", root / "scripts/check-crate-motion.py")
motion = importlib.util.module_from_spec(spec)
spec.loader.exec_module(motion)
detail = (source_root / "Views/AlbumDetailView.swift").read_text()
offset = motion.block(detail, "static func offsetLabel")
support = r"""
import Foundation
var languageBundle: Bundle!
func L(_ key: String) -> String { languageBundle.localizedString(forKey: key, value: key, table: nil) }
func check(_ value: @autoclosure () -> Bool, _ message: String) {
    if !value() { print("FAIL: \(message)"); exit(1) }
}
"""
checks = r"""
let resourceRoot = URL(fileURLWithPath: CommandLine.arguments[1])
let cases = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))) as! [String: [String: String]]
for language in cases.keys.sorted() {
    languageBundle = Bundle(path: resourceRoot.appendingPathComponent("\(language).lproj").path)
    check(languageBundle != nil, "missing compiled localization \(language)")
    for (key, expected) in cases[language]! {
        check(L(key) == expected, "\(language): compiled lookup fell back for \(key)")
    }
    for ms in [-1000, -50, 0, 50, 1000] {
        let label = LyricsTiming.offsetLabel(ms)
        check(label.contains(String(abs(ms))), "lyric offset must retain its numeric value")
        if ["de", "en", "es", "fr", "ko"].contains(language) {
            check(label.range(of: "[\\u3400-\\u9fff]", options: .regularExpression) == nil,
                  "\(language): lyric offset contains Chinese")
        }
    }
    print("PASS: \(language) compiled lookup and lyric-offset formatting")
}
"""
with tempfile.TemporaryDirectory(prefix="vinyl-localization-") as temp:
    folder = Path(temp)
    bundle = args.bundle
    if bundle is None:
        bundle = folder / "resources"
        bundle.mkdir()
        subprocess.run(["xcrun", "xcstringstool", "compile", "--output-directory", str(bundle),
                        str(catalog_path)], check=True)
    cases = {
        language: {key: strings[key]["localizations"][language]["stringUnit"]["value"] for key in used}
        for language in languages
    }
    values = folder / "expected.json"
    values.write_text(json.dumps(cases, ensure_ascii=False))
    swift = folder / "main.swift"
    swift.write_text(support + "enum LyricsTiming {\n" + offset + "\n}\n" + checks)
    binary = folder / "check"
    subprocess.run(["xcrun", "swiftc", "-O", str(swift), "-o", str(binary)], check=True)
    subprocess.run([str(binary), str(bundle), str(values)], check=True)
