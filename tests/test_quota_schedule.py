import tempfile
import threading
import time
import json
import unittest
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

import agentdeckd as d


class ScheduleTests(unittest.TestCase):
    def setUp(self):
        schedule = patch.object(d, "_quota_schedule", d._QuotaSchedule())
        schedule.start()
        self.addCleanup(schedule.stop)

    def test_force_and_restart_respect_retry_after(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "DATA_DIR", Path(tmp)), \
                patch.object(d, "_ttl_cache", {}), patch.object(d, "_last_good", {}), \
                patch.object(d, "LAST_GOOD_FILE", None), patch.object(d.time, "time", return_value=1000) as now:
            query = Mock(side_effect=[HTTPError("", 429, "limited", {"Retry-After": "950"}, None),
                                      {"ok": True}])
            key = "claude_quota_test"
            d._resilient(key, 600, query)
            d._ttl_cache.clear()
            d._quota_schedule = d._QuotaSchedule()
            now.return_value = 1700
            self.assertFalse(d._resilient(key, 600, query)["ok"])
            query.assert_called_once()
            self.assertTrue(d._resilient("claude_quota_other", 600, lambda: {"ok": True})["ok"])
            now.return_value = 1951
            self.assertTrue(d._resilient(key, 600, query)["ok"])

    def test_backoff_and_http_date(self):
        with patch.object(d.random, "uniform", return_value=0):
            self.assertEqual([d._retry_delay(RuntimeError(), 0, n) for n in range(6)],
                             [300, 600, 1200, 2400, 3600, 3600])
            exc = HTTPError("", 429, "", {"Retry-After": "Thu, 01 Jan 1970 00:10:00 GMT"}, None)
            self.assertEqual(d._retry_delay(exc, 400, 4), 200)

    def test_cached_claude_snapshot_stays_stale_after_reorder(self):
        src = dict(id="work-2", label="Work", path=Path("/tmp/accounts/work"), is_default=False)
        key = d._source_quota_key("claude", src)
        old = {"ok": True, "sampled_at": d._iso_at(), "windows": []}
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "DATA_DIR", Path(tmp)), \
                patch.object(d, "_ttl_cache", {}), patch.object(d, "_last_good", {key: old}), \
                patch.object(d, "LAST_GOOD_FILE", None), patch.object(d, "claude_sources", return_value=[src]), \
                patch.object(d, "_claude_quota_for", side_effect=RuntimeError("429")) as query:
            self.assertTrue(d._claude_quota_accounts()[0]["stale"])
            src["id"] = "work"
            self.assertTrue(d._claude_quota_accounts_cached()[0]["stale"])
            self.assertTrue(d._claude_quota_accounts()[0]["stale"])
            query.assert_called_once()
            self.assertNotIn("stale", old)

    def test_idle_codex_remains_timestamped_until_due(self):
        now = time.time()
        quota = dict(windows=[{"used_percent": 10}], sampled_at=d._iso_at(now - 300))
        view = d._quota_view(quota, "codex_cache", now)
        self.assertFalse(view["windows"][0]["stale"])
        self.assertEqual(view["windows"][0]["sampled_at"], quota["sampled_at"])
        self.assertTrue(d._quota_view(quota, "codex_cache", now + 4000)["windows"][0]["stale"])

    def test_codex_force_during_rate_limit(self):
        manager = d.CodexQuotaManager()
        self.addCleanup(manager.stop)
        src = dict(id="default", path=Path("/tmp/codex-test"))
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "DATA_DIR", Path(tmp)), \
                patch.object(manager, "_client_for") as client:
            client.return_value.read_rate_limits_observed.side_effect = RuntimeError("HTTP 429")
            self.assertFalse(manager._refresh_source_official(src))
            self.assertFalse(manager._refresh_source_official(src))
            client.assert_called_once()

    def test_ag_recent_sample_skips_launch_and_partial_reset_wakes(self):
        now = time.time()
        snapshot = {"sampled_at": d._iso_at(now - 90)}
        with patch.object(d, "_ag_refresh_running", False), patch.object(d, "_ag_refresh_last", -1e10), \
                patch.object(d.threading, "Thread") as worker:
            d._request_ag_cli_refresh(False, snapshot)
            worker.assert_not_called()
            d._request_ag_cli_refresh(False, dict(snapshot, last_window_reset=now-10))
            worker.assert_called_once()

    def test_ag_sign_in_hides_old_account_until_new_observation(self):
        bucket = {"observed_at": 90, "remaining_fraction": 0.25}
        with patch.object(d, "_ag_sign_in_since", 100), patch.object(
                d, "_antigravity_snapshot", return_value={"quota": {"weekly": bucket}}):
            old = d._antigravity_quota()
            self.assertEqual(old["setup_state"], "sign_in")
            self.assertNotIn("windows", old)
            bucket["observed_at"] = 105
            self.assertEqual(d._antigravity_quota()["setup_state"], "ready")

    def test_qoder_force_cannot_clear_rate_limit(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "DATA_DIR", Path(tmp)), \
                patch.object(d, "_ttl_cache", {}), patch.object(d, "_last_good", {}), \
                patch.object(d, "LAST_GOOD_FILE", None):
            query = Mock(side_effect=RuntimeError("429 secret-account"))
            for _ in range(2):
                d._ttl_cache.clear()
                self.assertFalse(d._qoder_resilient("qoder_cn_quota_private", 600, query, time.monotonic()+2)["ok"])
            query.assert_called_once()
            path = Path(tmp) / "quota-cooldowns.json"
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            self.assertNotIn("private", path.read_text())
            self.assertNotIn("secret", path.read_text())
            self.assertEqual(len(json.loads(path.read_text())), 1)

    def test_idle_resume_and_reset(self):
        q = {"ok": True, "sampled_at": 100, "windows": []}
        with patch.object(d, "_ttl_cache", {"k": (400, q)}), patch.object(d.time, "time", return_value=500):
            d._adaptive_ttl("k", "claude", 300)
            self.assertEqual(d._ttl_cache["k"][0], 1000)
            d._quota_schedule.active("claude")
            d._adaptive_ttl("k", "claude", 300)
            self.assertNotIn("k", d._ttl_cache)
            d._ttl_cache["k"] = (1200, dict(q, sampled_at=420, windows=[{"resets_at": 490}]))
            d._adaptive_ttl("k", "claude", 300)
            self.assertNotIn("k", d._ttl_cache)

    def test_claude_local_before_network(self):
        import claude_status_quota as c
        with tempfile.TemporaryDirectory() as tmp, patch.object(d, "_cached_or_last_good", return_value=None), \
                patch.object(d, "_claude_quota_for") as remote:
            src = dict(path=Path(tmp), id="default", label="Default", is_default=True)
            now = int(time.time())
            c.record(src["path"], {"rate_limits": {k: {"used_percentage": 16, "resets_at": now+100}
                      for k in ("five_hour", "seven_day")}}, now)
            with patch.object(d, "claude_sources", return_value=[src]):
                self.assertEqual(len(d._claude_quota_accounts()[0]["windows"]), 2)
            remote.assert_not_called()

    def test_completion_burst_and_disabled_surface(self):
        with patch.object(d, "_daemon_shutdown_requested", threading.Event()), \
                patch.object(d.threading, "Timer") as timer, patch.object(d, "get_settings", return_value={
                    "show_claude": False, "menubar_claude": False}), patch.object(d, "_claude_quota_accounts") as read:
            for _ in range(10):
                d._queue_quota_check("claude")
            timer.assert_called_once()
            timer.call_args.args[1]()
            read.assert_not_called()
            self.assertFalse(d._quota_schedule.pending)
