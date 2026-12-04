"""Optional Claude Code status-line receiver. Only quota windows leave stdin."""

import json
import math
import os
from pathlib import Path
import stat
import sys
import tempfile
import time


FILENAME = ".agentdeck-quota.json"
LABELS = {"five_hour": "5 小时窗口", "seven_day": "周限额"}
MAX_AGE = 300


def _safe_dir(path):
    st = path.lstat()
    return stat.S_ISDIR(st.st_mode) and st.st_uid == os.getuid() and not (st.st_mode & 0o022)


def _number(n):
    return type(n) in (int, float) and abs(n) < 2**53 and math.isfinite(n)


def _windows(raw, now):
    result = {}
    if not isinstance(raw, dict):
        return result
    for key in LABELS:
        item = raw.get(key)
        if not isinstance(item, dict):
            continue
        pct, reset = item.get("used_percentage"), item.get("resets_at")
        if _number(pct) and 0 <= pct <= 100 and _number(reset) and reset > now:
            result[key] = {"used_percentage": pct, "resets_at": reset}
    return result


def record(path, payload, now):
    windows = _windows(payload.get("rate_limits"), now) if isinstance(payload, dict) else {}
    if not windows or not _safe_dir(path):
        return
    fd, tmp = tempfile.mkstemp(dir=path, prefix=".agentdeck-quota-")
    try:
        with os.fdopen(fd, "w") as f:
            json.dump({"received": now, "windows": windows}, f)
        os.replace(tmp, path / FILENAME)
    finally:
        Path(tmp).unlink(missing_ok=True)


def read(path, now):
    try:
        if not _safe_dir(path):
            return None
        fd = os.open(path / FILENAME, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_uid != os.getuid() or st.st_mode & 0o077 or st.st_nlink != 1:
                return None
            data = json.loads(f.read(4097)) if st.st_size <= 4096 else None
        if not isinstance(data, dict):
            return None
        ts = data.get("received")
        if not _number(ts) or not 0 <= now-ts <= MAX_AGE:
            return None
        windows = _windows(data.get("windows"), now)
        if windows:
            return ts, [{"id": k, "label": LABELS[k], "used_percent": v["used_percentage"],
                         "resets_at": v["resets_at"], "source": "claude_statusline"} for k,v in windows.items()]
    except (OSError, ValueError, RecursionError):
        return None


if __name__ == "__main__":
    try:
        buf = sys.stdin.buffer.read(1024*1024+1)
        if len(buf) <= 1024*1024:
            record(Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home()/".claude").expanduser(),
                   json.loads(buf), time.time())
    except (ValueError, OSError, RecursionError):
        pass
    print("Claude Code")
