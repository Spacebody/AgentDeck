import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import agentdeckd as d
import claude_status_quota as c


class ClaudeStatusTests(unittest.TestCase):
    def test_fallback_and_boundaries(self):
        with tempfile.TemporaryDirectory() as root:
            path = Path(root)
            src = {"path": path}
            c.record(path, {"session_id": "do-not-store", "rate_limits": {
                "five_hour": {"used_percentage": 0, "resets_at": 300},
                "seven_day": {"used_percentage": True, "resets_at": 500}}}, 100)
            f = path/c.FILENAME
            self.assertNotIn("do-not-store", f.read_text())
            self.assertEqual(f.stat().st_mode & 0o777, 0o600)
            self.assertIsNone(c.read(path/"other", 101))
            self.assertIsNone(c.read(path, 300))
            self.assertIsNone(c.read(path, 99))
            old = {"stale": True, "error": "429", "sampled_at": d._iso_at(50),
                   "windows": [{"id":"seven_day_opus","used_percent":42}]}
            with patch.object(d.time, "time", return_value=101):
                got = d._claude_with_statusline(src, old)
                self.assertTrue(got["ok"])
                fresh, kept = d._quota_view(got,"claude_oauth",101)["windows"]
                self.assertEqual((fresh["used_percent"],fresh["source"],fresh["stale"]), (0,"claude_statusline",False))
                self.assertEqual((kept["sampled_at"],kept["stale"]), (old["sampled_at"], True))
                newer = dict(old, sampled_at=d._iso_at(101))
                self.assertIs(d._claude_with_statusline(src,newer),newer)
                self.assertFalse(d._claude_with_statusline(src,{"no_quota":True}).get("ok"))
                self.assertTrue(d._claude_with_statusline(src,{"no_quota":True,"kind":"no_login"})["ok"])
                for stale in (False, True):
                    same = dict(old, stale=stale, windows=[dict(id="five_hour", used_percent=90,resets_at=300)])
                    self.assertIs(d._claude_with_statusline(src,same),same)

    def test_expired_unsafe_and_unrecognized_files(self):
        with tempfile.TemporaryDirectory() as root:
            path=Path(root)
            f=path/c.FILENAME
            c.record(path, {"rate_limits":{"seven_day":{"used_percentage":24,"resets_at":1000}}}, 100)
            self.assertIsNone(c.read(path,401))
            f.chmod(0o644)
            self.assertIsNone(c.read(path,101))
            moved=path/"target"
            f.rename(moved)
            f.symlink_to(moved)
            self.assertIsNone(c.read(path,101))
