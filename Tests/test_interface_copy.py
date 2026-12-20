"""Offline checks for the shared UI catalog. Run with --audit for remaining bilingual literals."""
from pathlib import Path
import json
import re
import shutil
import subprocess
import tempfile
from functools import lru_cache
import sys
import unittest

SOURCES = Path(__file__).resolve().parents[1] / "Sources"
CATALOG = SOURCES / "DesignSystem" / "InterfaceCopy.swift"
SCREENS = [
    "AccountGate", "CommandPaletteSheet", "MainIDEWorkspaceView+Keyboard",
    "AIAgentSidePanel+EmptyState", "AIAgentSidePanel+Header", "AIChatComposerView",
    "AgentPanelComponents", "AIChatMessageRow", "AgentHunkDiffReviewSheet",
    "FloatingBackgroundAgentPillHost", "AIChatHistoryDrawer", "ProjectAgentToolsSheet",
]
# The first argument may contain interpolation with nested calls and quotes.
EXPR = r'\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)'
LITERAL = re.compile(
    r'\b(?:tr|localizedAIProviderModels|localizedAIProviderTransportModels|localizedCodexAccountCore|localizedEditorContinuityCore|localizedLocalAIAuthCore)\(\s*"(?:' + EXPR + r'|\\.|[^"\\\n])*",\s*'
    r'("(?:\\.|[^"\\\n])*")\s*(?:\)|,\s*values:)'
)
SLOTS = re.compile(r"\{\d+\}|\{\{[^}]+\}\}")


@lru_cache(maxsize=1)
def catalog():
    table = CATALOG.read_text("utf-8").split('private static let table = """', 1)[1].split('"""', 1)[0]
    rows = [line.split("|") for line in table.strip().splitlines()]
    for path in sorted(CATALOG.parent.glob("AppStringCatalog*.swift")):
        source = path.read_text("utf-8")
        payload = source.split('private static let source = ###"""', 1)[1].split('"""###', 1)[0]
        # Keep duplicate keys visible to test_unique_and_complete.
        entries = json.loads(payload, object_pairs_hook=list)
        for key, translations in entries:
            if (key.lower() >= "m") != path.stem.endswith("MZ"):
                raise ValueError(f"Misplaced key {key} in {path.name}")
            rows.append([key, *translations])
    return rows


def missing(files):
    en = {row[0] for row in catalog()}
    keys = {json.loads(key) for path in files for key in LITERAL.findall(path.read_text("utf-8"))}
    return keys - en


class InterfaceCopyTests(unittest.TestCase):
    def test_unique_and_complete(self):
        keys = set()
        for row in catalog():
            self.assertEqual(len(row), 6, row)
            self.assertTrue(all(value.strip() for value in row), row)
            self.assertNotIn(row[0], keys)
            keys.add(row[0])
            # Translated starter actions must preserve command names and tool identifiers.
            for identifier in re.findall(r'(?:^/[a-z]+|@\w+|get_file_outline|find_symbol)', row[0]):
                self.assertTrue(all(identifier in value for value in row), row)

    def test_all_bilingual_literals(self):
        self.assertEqual(missing(SOURCES.rglob("*.swift")), set())

    def test_placeholder_integrity(self):
        for key, *values in catalog():
            for value in values:
                self.assertEqual(sorted(SLOTS.findall(key)), sorted(SLOTS.findall(value)), (key, value))
                self.assertNotRegex(value, r"▁|⁇|�|<unk>|&quot;|[\\]uFFFD")
                self.assertFalse(set(re.findall(r"\d{2,}", key)) - set(re.findall(r"\d{2,}", value)), (key, value))

    def test_english_fallback(self):
        neutral = {"ChatGPT (Plus / Pro / Business)", "GitHub: @{0}", "email@domain.com", "Base (diff3)"}
        for key, *values in catalog():
            if len(key) > 10 and key not in neutral:
                self.assertNotIn(key, values, key)

    @unittest.skipUnless(shutil.which("swiftc") and sys.platform == "linux", "Run in Linux with Swift 6")
    def test_language_switches(self):
        # Compile the real Foundation-only language code without the SwiftUI view helpers.
        source = CATALOG.with_name("AppLocalization.swift").read_text("utf-8")
        source = source.split("public struct CompatibleNavigationContainer", 1)[0]
        source = source.replace("import SwiftUI", "").replace("import UIKit", "")
        with tempfile.TemporaryDirectory() as temporary:
            work = Path(temporary)
            (work / "Language.swift").write_text(source, encoding="utf-8")
            (work / "main.swift").write_text(SWIFT_CHECK, encoding="utf-8")
            sources = [str(path) for path in sorted(CATALOG.parent.glob("AppStringCatalog*.swift"))]
            subprocess.run(["swiftc", "-swift-version", "5", "-warnings-as-errors", *sources,
                            str(CATALOG), "Language.swift", "main.swift", "-o", "check"],
                           cwd=work, check=True)
            subprocess.run([str(work / "check")], cwd=work, check=True)

    def test_agent_tool_titles(self):
        domain = (SOURCES / "Features/AI/Domain/OnDeviceAgentCore.swift").read_text("utf-8")
        body = domain.split("func localizedName(isVietnamese: Bool)", 1)[1].split("\n    }", 1)[0]
        labels = re.findall(r'"([^"\n]+)"\s*$', body, flags=re.MULTILINE)
        self.assertGreaterEqual(len(labels), 39)
        self.assertFalse(set(labels) - {row[0] for row in catalog()})

    def test_core_screen_literals(self):
        by_name = {path.stem: path for path in SOURCES.rglob("*.swift")}
        for name in SCREENS:
            with self.subTest(screen=name):
                self.assertEqual(missing([by_name[name]]), set())


SWIFT_CHECK = r"""
import Foundation
import Observation

final class Flag: @unchecked Sendable { var changed = false }
let rows = AppStringCatalog.rows.merging(AppStringCatalogMZ.rows) { _, _ in fatalError("Duplicate key") }
precondition(rows.count > 3000)
let languages: [AppLanguage] = [.chineseSimplified, .japanese, .korean, .russian, .spanish]
let value = "100% %@ {0} {1} 🗂️"
for language in AppLanguage.allCases + AppLanguage.allCases.reversed() {
    let flag = Flag()
    _ = withObservationTracking {
        L10n.tr("Tệp", "Files")
    } onChange: {
        flag.changed = true
    }
    AppLanguage.syncCachedCurrentFromDefaults(language)
    precondition(flag.changed)
    let column = languages.firstIndex(of: language)
    for (key, translations) in rows {
        let expected = column.map { translations[$0] } ?? (language == .english ? key : "VI")
        precondition(L10n.tr("VI", key) == expected, key)
    }
    let actual = L10n.tr("Tệp: \(value)", "Files: {0}", values: [value])
    precondition(actual.contains(value))
    precondition(language.assistantInstruction.contains(language.nativeName))
}
precondition(InterfaceCopy.render("{1} {0} {{api_key}} {1}", values: [value, "Z"]) == "Z \(value) {{api_key}} Z")
precondition(AppLanguage.japanese.tr("Tệp", "Files", ja: "override") == "override")
"""


if __name__ == "__main__":
    if "--audit" in sys.argv:
        for directory in sorted(SOURCES.glob("Features/*/Presentation")):
            print(directory.parent.name, len(missing(directory.rglob("*.swift"))))
        print("Distinct missing bilingual keys across Sources:", len(missing(SOURCES.rglob("*.swift"))))
    else:
        unittest.main()
