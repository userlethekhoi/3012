"""Fast repository checks that run before Xcode compilation."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / "Sources"
WORKFLOW = ROOT / ".github/workflows/build-ipa.yml"


class ArchitectureTests(unittest.TestCase):
    def test_release_requires_opt_in(self):
        workflow = WORKFLOW.read_text(encoding="utf8")
        release = workflow.split("\n  release:\n", 1)[1]
        self.assertIn("if: github.event_name == 'workflow_dispatch' && inputs.publish == true && github.ref == 'refs/heads/main'\n", release)
        self.assertRegex(workflow, r"(?s)publish:\n.*?type: boolean\n +default: false")
        self.assertNotIn("contents: write", workflow.split("\n  release:\n")[0])

    def test_source_paths(self):
        files = list(SOURCES.rglob("*.swift"))
        self.assertEqual(len(files), len({f.name.casefold() for f in files}))
        for script in [WORKFLOW, *ROOT.glob("Tests/run_*.sh")]:
            for path in re.findall(r"(?<!/)\bSources/[\w+./-]+\.swift", script.read_text(encoding="utf8")):
                self.assertTrue((ROOT / path).is_file(), path)

    def test_domain_is_independent_of_ui(self):
        domain = list(SOURCES.glob("Features/*/Domain/*.swift"))
        self.assertTrue(domain)
        for path in domain + list(ROOT.glob("Modules/WorkspaceKit/Sources/**/*.swift")):
            self.assertNotRegex(path.read_text(encoding="utf8"), r"(?m)^\s*import (SwiftUI|UIKit)\b", str(path))

    def test_swift_file_size(self):
        for path in SOURCES.rglob("*.swift"):
            self.assertLessEqual(len(path.read_text(encoding="utf8").splitlines()), 2000, str(path))

    def test_view_models_have_no_concrete_service_dependencies(self):
        for path in SOURCES.rglob("*ViewModel.swift"):
            body = path.read_text(encoding="utf8")
            self.assertNotRegex(body, r"\b(?:WorkspaceManager|\w+Service|\w+Coordinator)\b", str(path))

    def test_view_actions_do_not_call_service_singletons(self):
        for path in SOURCES.glob("Features/*/Presentation/**/*.swift"):
            body = path.read_text(encoding="utf8")
            self.assertNotRegex(body, r"\b\w+(?:Service|Coordinator|Presenter)\.shared\.", str(path))

    def test_existing_user_storage(self):
        project = (ROOT / "project.yml").read_text(encoding="utf8")
        self.assertIn("PRODUCT_BUNDLE_IDENTIFIER: com.dev.app3012\n", project)
        vault = SOURCES / "Infrastructure/Security/KeychainVault.swift"
        self.assertIn('"com.dev.app3012.vault"', vault.read_text(encoding="utf8"))
        history = SOURCES / "Features/AI/Application/AIAgentService+Sessions.swift"
        body = history.read_text(encoding="utf8")
        for component in ('"3012AIAgent"', '"sessions.json"'):
            self.assertIn(component, body)

    def test_regression_entry_points(self):
        runner = (ROOT / "Tests/CoreRegressionTests.swift").read_text(encoding="utf8")
        cases = [name for path in ROOT.glob("Tests/Regression/*.swift")
                 for name in re.findall(r"static func (test\w+)\(", path.read_text(encoding="utf8"))]
        self.assertGreaterEqual(len(cases), 54)
        self.assertCountEqual(cases, re.findall(r"\b(test\w+)\(", runner))


if __name__ == "__main__":
    unittest.main()
