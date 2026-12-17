import runpy
import unittest
from pathlib import Path

warnings = runpy.run_path(str(Path(__file__).resolve().parents[1] / "server/check_health.py"))["warnings"]


class HealthTests(unittest.TestCase):
    def test_normal(self):
        self.assertEqual(warnings({"ok": True, "queued": 0, "limits": {"minFreeRAMMB": 350}}, 52, 700), [])

    def test_admission_and_pressure(self):
        data = {"ok": False, "queued": 10, "limits": {"minFreeRAMMB": 350}}
        self.assertEqual(len(warnings(data, 85, 349)), 4)
