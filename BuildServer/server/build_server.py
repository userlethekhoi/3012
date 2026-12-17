#!/usr/bin/env python3
"""
3012 Theos Build & Zero-Knowledge Sync Relay Server
---------------------------------------------------
1. Accepts a zipped Theos project from the 3012 iOS app, queues it, and builds
   it inside a throw-away, network-less, unprivileged Docker container.
2. Hosts a zero-knowledge end-to-end encrypted WebSocket Relay (`/v1/sync`) for
   2-way real-time file sync between VS Code (PC) and 3012 (iOS) over 4G/5G & Wi-Fi.
   All payloads are encrypted client-side with AES-256-GCM; the server only sees
   opaque base64 blobs and SHA-256 room hashes.
3. Serves `/sync.mjs` for 1-line PC companion sync without Docker or dependencies.

Standard library only (Python 3.10+). Listens on 127.0.0.1 and is exposed to
the Internet exclusively through a Cloudflare Tunnel.
"""

import base64
import hashlib
import hmac
import io
import json
import os
import re
import shutil
import socket
import struct
import subprocess
import sys
import tarfile
import threading
import time
import uuid
from collections import defaultdict, deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

VERSION = "2.0.4"


def _env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


CFG = {
    "bind": os.environ.get("BUILD_BIND", "127.0.0.1"),
    "port": _env_int("BUILD_PORT", 8787),
    "image": os.environ.get("BUILD_IMAGE", "3012-theos-builder:latest"),
    "concurrency": max(1, _env_int("BUILD_CONCURRENCY", 2)),
    "max_queue": _env_int("BUILD_MAX_QUEUE", 30),
    "max_upload": _env_int("BUILD_MAX_UPLOAD_MB", 20) * 1024 * 1024,
    "max_project_mb": max(20, _env_int("BUILD_MAX_PROJECT_MB", 300)),
    "max_project_files": max(100, _env_int("BUILD_MAX_PROJECT_FILES", 4000)),
    "cas_batch_bytes": max(1, _env_int("BUILD_CAS_BATCH_MB", 16)) * 1024 * 1024,
    "cas_max_bytes": max(256, _env_int("BUILD_CAS_MAX_MB", 4096)) * 1024 * 1024,
    "workspaces_max_bytes": max(256, _env_int("BUILD_WORKSPACES_MAX_MB", 4096)) * 1024 * 1024,
    "workspace_ttl": max(300, _env_int("BUILD_WORKSPACE_TTL_SEC", 86400)),
    "min_free_ram_mb": max(0, _env_int("BUILD_MIN_FREE_RAM_MB", 350)),
    "timeout": _env_int("BUILD_TIMEOUT_SEC", 180),
    "memory": os.environ.get("BUILD_MEMORY", "1g"),
    "cpus": os.environ.get("BUILD_CPUS", "1.5"),
    "make_jobs": max(1, _env_int("BUILD_MAKE_JOBS", 2)),
    "burst_device": _env_int("BUILD_BURST_PER_DEVICE_MIN", 15),
    "burst_ip": _env_int("BUILD_BURST_PER_IP_MIN", 45),
    "rate_device": _env_int("BUILD_RATE_PER_DEVICE_HOUR", 0),
    "rate_ip": _env_int("BUILD_RATE_PER_IP_HOUR", 0),
    "data_dir": os.environ.get("BUILD_DATA_DIR", "/var/lib/3012-build"),
    "artifact_ttl": _env_int("BUILD_ARTIFACT_TTL_SEC", 900),
    "runtime": os.environ.get("BUILD_RUNTIME", "").strip(),
    "disk_max_percent": _env_int("BUILD_DISK_MAX_PERCENT", 90),
    "trust_cf_header": os.environ.get("BUILD_TRUST_CF_HEADER", "1") == "1",
    "max_log": 512 * 1024,
    "max_artifact_bytes": 250 * 1024 * 1024,
    "max_sync_total": _env_int("SYNC_MAX_CLIENTS", 128),
    "max_sync_per_ip": _env_int("SYNC_MAX_PER_IP", 12),
    "max_sync_per_room": _env_int("SYNC_MAX_PER_ROOM", 4),
    "max_ws_message": 16 * 1024 * 1024,
}

JOB_ID_RE = re.compile(r"^[a-f0-9]{32}$")
DEVICE_RE = re.compile(r"^[A-Za-z0-9-]{8,64}$")
FILE_RE = re.compile(r"^[A-Za-z0-9._+~-]{1,160}$")
SHA256_RE = re.compile(r"^[a-f0-9]{64}$")
SLUG_RE = re.compile(r"[^A-Za-z0-9._-]+")
ROOM_RE = re.compile(r"^[a-f0-9]{64}$")
CLIENT_ID_RE = re.compile(r"^[A-Za-z0-9._-]{4,64}$")
PUBLIC_HOST_RE = re.compile(r"^[A-Za-z0-9.-]+(?::\d{1,5})?$")
ALLOWED_EXT = (".deb", ".dylib")
SCHEMES = {"rootless", "rootful", "roothide"}
WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
CAS_MAGIC = b"3012CAS1"
CAS_CHUNK_MAX = 8 * 1024 * 1024
EMPTY_SHA256 = hashlib.sha256(b"").hexdigest()
BLOCKED_ROOT_DIRS = {".git", ".theos", "packages"}


def log(msg: str) -> None:
    sys.stdout.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
    sys.stdout.flush()


def short_hash(value: str) -> str:
    return hashlib.sha256(value.encode()).hexdigest()[:10]


def artifact_dir(job_id: str) -> str:
    return os.path.join(CFG["data_dir"], "artifacts", job_id)


def queue_file(job_id: str) -> str:
    return os.path.join(CFG["data_dir"], "queue", f"{job_id}.zip")


def remove_queue_file(job_id: str) -> None:
    try:
        os.unlink(queue_file(job_id))
    except OSError:
        pass


def stage_dir(job_id: str) -> str:
    return os.path.join(CFG["data_dir"], "stages", job_id)


def workspace_dir(ws_key: str) -> str:
    return os.path.join(CFG["data_dir"], "workspaces", ws_key)


def sanitize_slug(raw: str) -> str:
    cleaned = SLUG_RE.sub("-", (raw or "").strip()).strip("-.")
    return (cleaned[:48] or "project")


def validate_rel_path(raw_path: str):
    if not isinstance(raw_path, str) or "\x00" in raw_path or "\\" in raw_path:
        return None
    if not raw_path or len(raw_path) > 240 or raw_path.startswith("/") or raw_path.endswith("/"):
        return None
    parts = raw_path.split("/")
    if len(parts) > 12:
        return None
    for idx, part in enumerate(parts):
        if not part or part in (".", "..", ".git", ".theos"):
            return None
        if idx == 0 and part in BLOCKED_ROOT_DIRS:
            return None
    return "/".join(parts)


def host_available_ram_mb() -> int:
    try:
        with open("/proc/meminfo", "r", encoding="utf-8") as fh:
            for line in fh:
                if line.startswith("MemAvailable:"):
                    kb = int(line.split()[1])
                    return max(0, kb // 1024)
    except (OSError, ValueError, IndexError):
        pass
    return 4096


def dir_size_bytes(path: str) -> int:
    total = 0
    for root, _dirs, files in os.walk(path, followlinks=False):
        for fname in files:
            fpath = os.path.join(root, fname)
            try:
                if not os.path.islink(fpath):
                    total += os.path.getsize(fpath)
            except OSError:
                pass
    return total


class CASStore:
    def __init__(self):
        self.lock = threading.Lock()
        self.last_used = {}
        self.pinned_counts = defaultdict(int)

    def pin(self, hashes) -> None:
        if not hashes:
            return
        with self.lock:
            for sha in hashes:
                if sha and sha != EMPTY_SHA256:
                    self.pinned_counts[sha] += 1

    def unpin(self, hashes) -> None:
        if not hashes:
            return
        with self.lock:
            for sha in hashes:
                if sha in self.pinned_counts:
                    self.pinned_counts[sha] -= 1
                    if self.pinned_counts[sha] <= 0:
                        del self.pinned_counts[sha]

    def root(self) -> str:
        return os.path.join(CFG["data_dir"], "cas")

    def tmp_dir(self) -> str:
        return os.path.join(self.root(), "tmp")

    def blob_path(self, sha: str) -> str:
        return os.path.join(self.root(), sha[:2], sha)

    def has_blob(self, sha: str) -> bool:
        if sha == EMPTY_SHA256:
            return True
        if not SHA256_RE.match(sha):
            return False
        path = self.blob_path(sha)
        if os.path.isfile(path) and not os.path.islink(path):
            with self.lock:
                self.last_used[sha] = time.time()
            return True
        return False

    def missing_hashes(self, hashes: list) -> list:
        missing = []
        seen = set()
        for sha in hashes:
            if not isinstance(sha, str):
                continue
            low = sha.strip().lower()
            if not SHA256_RE.match(low) or low in seen or low == EMPTY_SHA256:
                continue
            seen.add(low)
            if not self.has_blob(low):
                missing.append(low)
        return missing

    def commit_temp_blob(self, sha: str, tmp_path: str) -> None:
        final_path = self.blob_path(sha)
        os.makedirs(os.path.dirname(final_path), exist_ok=True)
        try:
            os.chmod(tmp_path, 0o444)
        except OSError:
            pass
        with self.lock:
            os.replace(tmp_path, final_path)
            self.last_used[sha] = time.time()

    def prune(self, protected_hashes=None, target_bytes=None) -> int:
        cas_root = self.root()
        if not os.path.isdir(cas_root):
            return 0
        limit = CFG["cas_max_bytes"] if target_bytes is None else max(0, target_bytes)
        protected = protected_hashes or set()
        entries = []
        total = 0
        with self.lock:
            lu_snapshot = dict(self.last_used)
        for prefix in os.listdir(cas_root):
            if len(prefix) != 2:
                continue
            pdir = os.path.join(cas_root, prefix)
            if not os.path.isdir(pdir):
                continue
            for name in os.listdir(pdir):
                if not SHA256_RE.match(name):
                    continue
                fpath = os.path.join(pdir, name)
                try:
                    st = os.stat(fpath, follow_symlinks=False)
                except OSError:
                    continue
                total += st.st_size
                last_seen = lu_snapshot.get(name, st.st_mtime)
                entries.append((last_seen, st.st_size, name, fpath))
        if total <= limit:
            return 0
        entries.sort(key=lambda item: item[0])
        removed = 0
        for _seen, size, sha, fpath in entries:
            if total <= limit:
                break
            with self.lock:
                if sha in protected or self.pinned_counts.get(sha, 0) > 0:
                    continue
                try:
                    os.chmod(fpath, 0o644)
                except OSError:
                    pass
                try:
                    os.unlink(fpath)
                    total -= size
                    removed += 1
                    self.last_used.pop(sha, None)
                except OSError:
                    pass
        return removed


CAS_STORE = CASStore()


# --------------------------------------------------------------------------- Jobs


def _manifest_blob_hashes(manifest) -> set:
    if not manifest:
        return set()
    blobs = set()
    for f in manifest.get("files", ()):
        for sha in f.get("chunks", ()):
            if sha and sha != EMPTY_SHA256:
                blobs.add(sha)
    return blobs


def verified_priority(token, now=None):
    """Only the Cloud build issuer can grant priority. Invalid claims retain standard service."""
    secret = os.environ.get("BUILD_SERVER_JWT_SECRET", "").strip()
    if len(secret) < 16 or not token or len(token) > 4096:
        return False
    try:
        header, payload, signature = token.split(".")
        expected = hmac.new(secret.encode(), f"{header}.{payload}".encode("ascii"), hashlib.sha256).digest()
        if not hmac.compare_digest(base64.urlsafe_b64encode(expected).rstrip(b"="), signature.encode("ascii")):
            return False
        def unpack(segment):
            return json.loads(base64.urlsafe_b64decode(segment + "=" * (-len(segment) % 4)))
        if unpack(header) != {"alg": "HS256", "typ": "JWT"}:
            return False
        claims = unpack(payload)
        if not isinstance(claims, dict):
            return False
        issued, expires = claims.get("iat"), claims.get("exp")
        current = time.time() if now is None else now
        return (claims.get("aud") == "3012-build-server" and claims.get("purpose") == "build_token"
                and claims.get("priority_build") is True and isinstance(claims.get("sub"), str)
                and bool(claims["sub"].strip()) and type(issued) is int and type(expires) is int
                and issued <= current + 30 and current < expires and 0 < expires - issued <= 900)
    except (ValueError, TypeError, RecursionError):
        return False


class Job:
    def __init__(
        self,
        job_id: str,
        device: str,
        ip: str,
        scheme: str,
        payload_path: str = "",
        manifest=None,
        clean_build: bool = False,
        project_slug: str = "project",
    ):
        self.id = job_id
        self.priority = False
        self.device = device
        self.ip = ip
        self.scheme = scheme
        self.payload_path = payload_path
        self.manifest = manifest
        self.clean_build = clean_build
        self.project_slug = sanitize_slug(project_slug)
        self.workspace_key = hashlib.sha256(
            f"3012-ws-v2:{self.device}:{self.project_slug}:{self.scheme}".encode()
        ).hexdigest()[:24]
        self.state = "queued"  # queued | running | succeeded | failed | cancelled
        self.log = bytearray()
        self.log_truncated = False
        self.files = []
        self.exit_code = None
        self.error = None
        self.created = time.time()
        self.started = None
        self.finished = None
        self.cancel_requested = False
        self.proc = None
        self._pinned_blobs = set()
        self.lock = threading.Lock()

    @property
    def container_name(self) -> str:
        return "b3012-" + self.id[:16]

    def append_log(self, chunk: bytes) -> None:
        if not chunk:
            return
        with self.lock:
            room = CFG["max_log"] - len(self.log)
            if room <= 0:
                self.log_truncated = True
                return
            self.log += chunk[:room]
            if len(chunk) > room:
                self.log_truncated = True

    def log_since(self, offset: int):
        with self.lock:
            total = len(self.log)
            offset = max(0, min(offset, total))
            data = bytes(self.log[offset:])
            is_active = self.state in ("queued", "running")
        # Avoid splitting a multi-byte UTF-8 sequence across incremental polls.
        if is_active and data:
            trim = 0
            n = len(data)
            tail = min(3, n)
            for k in range(1, tail + 1):
                b = data[n - k]
                if b < 0x80:
                    break
                if (b & 0xC0) == 0xC0:
                    expected = 2 if (b & 0xE0) == 0xC0 else (3 if (b & 0xF0) == 0xE0 else 4)
                    if k < expected:
                        trim = k
                    break
            if trim > 0:
                data = data[: n - trim]
        return data.decode("utf-8", "replace"), offset + len(data)


class BuildQueue:
    def __init__(self):
        self.jobs = {}
        self.pending = deque()
        self.priority_streak = 0
        self.running = set()
        self.active_ws_keys = set()
        self.ws_locks = {}
        self.pinned_blobs = {}
        self.cond = threading.Condition()
        self.rate = defaultdict(deque)

    def _allow_window(self, key: str, limit: int, window_sec: float):
        if limit <= 0:
            return True, 0
        now = time.time()
        window = self.rate[key]
        while window and now - window[0] > window_sec:
            window.popleft()
        if len(window) >= limit:
            wait_sec = max(1, int(window_sec - (now - window[0])) + 1)
            return False, wait_sec
        window.append(now)
        return True, 0

    def _check_rate_limits(self, device: str, ip: str, consume: bool = True):
        now = time.time()
        checks = [
            (
                "bd:" + device,
                CFG["burst_device"],
                60.0,
                lambda w: f"Bạn bấm build quá nhanh ({CFG['burst_device']} lần/phút) — vui lòng chờ {w} giây rồi thử lại.",
            ),
            (
                "bi:" + ip,
                CFG["burst_ip"],
                60.0,
                lambda w: f"Mạng của bạn gửi quá nhiều lệnh trong 1 phút — vui lòng chờ {w} giây rồi thử lại.",
            ),
            (
                "d:" + device,
                CFG["rate_device"],
                3600.0,
                lambda w: f"Thiết bị đã đạt giới hạn {CFG['rate_device']} lần build/giờ (chờ khoảng {max(1, (w + 59) // 60)} phút).",
            ),
            (
                "i:" + ip,
                CFG["rate_ip"],
                3600.0,
                lambda w: f"Mạng của bạn đã đạt giới hạn {CFG['rate_ip']} lần build/giờ (chờ khoảng {max(1, (w + 59) // 60)} phút).",
            ),
        ]
        active_windows = []
        for key, limit, win_sec, msg_fn in checks:
            if limit <= 0:
                continue
            window = self.rate[key]
            while window and now - window[0] > win_sec:
                window.popleft()
            if len(window) >= limit:
                wait_sec = max(1, int(win_sec - (now - window[0])) + 1)
                return msg_fn(wait_sec)
            active_windows.append(window)
        if consume:
            for window in active_windows:
                window.append(now)
        return None

    def can_accept(self, device: str, ip: str):
        with self.cond:
            replaced_count = sum(1 for j in self.pending if j.device == device)
            if len(self.pending) - replaced_count >= CFG["max_queue"]:
                return ("queue_full", "Máy chủ đang quá tải. Vui lòng thử lại sau hoặc dùng phương thức build khác.")
            rate_msg = self._check_rate_limits(device, ip, consume=False)
            if rate_msg:
                return ("rate_limited", rate_msg)
            return None

    def allow_upload_batch(self, ip: str) -> bool:
        with self.cond:
            per_min_limit = max(90, CFG["burst_ip"] * 4) if CFG["burst_ip"] > 0 else 180
            ok, _ = self._allow_window("cas:" + ip, per_min_limit, 60.0)
            return ok

    def workspace_lock(self, ws_key: str) -> threading.Lock:
        with self.cond:
            lk = self.ws_locks.get(ws_key)
            if lk is None:
                lk = threading.Lock()
                self.ws_locks[ws_key] = lk
            return lk

    def try_acquire_workspace_lock(self, ws_key: str):
        with self.cond:
            if ws_key in self.active_ws_keys:
                return None
            for j in self.pending:
                if j.workspace_key == ws_key:
                    return None
            for jid in self.running:
                j = self.jobs.get(jid)
                if j is not None and j.workspace_key == ws_key:
                    return None
            lk = self.ws_locks.setdefault(ws_key, threading.Lock())
            if not lk.acquire(blocking=False):
                return None
            return lk

    def submit(
        self,
        job_id: str,
        device: str,
        ip: str,
        scheme: str,
        payload_path: str = "",
        manifest=None,
        clean_build: bool = False,
        project_slug: str = "project",
        pro_token=None,
    ):
        priority = verified_priority(pro_token)
        job_blobs = _manifest_blob_hashes(manifest)
        if job_blobs:
            CAS_STORE.pin(job_blobs)
        replaced_unpins = []
        err = None
        job = None
        with self.cond:
            replaced = [j for j in list(self.pending) if j.device == device]
            if len(self.pending) - len(replaced) >= CFG["max_queue"]:
                err = ("queue_full", "Máy chủ đang quá tải. Vui lòng thử lại sau hoặc dùng phương thức build khác.")
            else:
                rate_msg = self._check_rate_limits(device, ip)
                if rate_msg:
                    err = ("rate_limited", rate_msg)
                else:
                    # Anti-spam: cancel any older queued (not yet started) job from the same device
                    for old in replaced:
                        self.pending.remove(old)
                        old.cancel_requested = True
                        old.state = "cancelled"
                        old.finished = time.time()
                        if old._pinned_blobs:
                            replaced_unpins.append(old._pinned_blobs)
                            old._pinned_blobs = set()
                        remove_queue_file(old.id)
                    job = Job(
                        job_id,
                        device,
                        ip,
                        scheme,
                        payload_path=payload_path,
                        manifest=manifest,
                        clean_build=clean_build,
                        project_slug=project_slug,
                    )
                    job.priority = priority
                    job._pinned_blobs = job_blobs
                    self.jobs[job.id] = job
                    self.pending.append(job)
                    self.cond.notify()
        if err is not None:
            if job_blobs:
                CAS_STORE.unpin(job_blobs)
            return None, err
        for old_blobs in replaced_unpins:
            CAS_STORE.unpin(old_blobs)
        return job, None

    def _order(self):
        # FIFO per tier. Reserve every fourth available slot for standard builds.
        standard = deque(j for j in self.pending if not j.priority)
        priority = deque(j for j in self.pending if j.priority)
        streak = self.priority_streak
        while standard or priority:
            if priority and (not standard or streak < 3):
                yield priority.popleft()
                streak += 1
            else:
                yield standard.popleft()
                streak = 0

    def position(self, job: Job) -> int:
        with self.cond:
            return next((i for i, item in enumerate(self._order(), 1) if item is job), 0)

    def next_job(self) -> Job:
        with self.cond:
            while True:
                if not self.pending or len(self.running) >= CFG["concurrency"]:
                    self.cond.wait()
                    continue
                # Leave jobs queued while the host is under memory pressure,
                # including the first build. Never bypass this guard on a timer.
                if CFG["min_free_ram_mb"] > 0 and host_available_ram_mb() < CFG["min_free_ram_mb"]:
                    self.cond.wait(timeout=2)
                    continue
                break
            running_devices = {
                self.jobs[jid].device for jid in self.running if jid in self.jobs
            }
            ordered = list(self._order())
            job = next((j for j in ordered if j.device not in running_devices), ordered[0])
            self.pending.remove(job)
            self.priority_streak = min(3, self.priority_streak + 1) if job.priority else 0
            self.running.add(job.id)
            if job.manifest is not None:
                self.active_ws_keys.add(job.workspace_key)
            return job

    def done(self, job: Job) -> None:
        unpin_set = None
        with self.cond:
            self.running.discard(job.id)
            if job._pinned_blobs:
                unpin_set = job._pinned_blobs
                job._pinned_blobs = set()
            if job.manifest is not None:
                still_running = any(
                    self.jobs.get(jid) and self.jobs[jid].manifest is not None and self.jobs[jid].workspace_key == job.workspace_key
                    for jid in self.running
                )
                if not still_running:
                    self.active_ws_keys.discard(job.workspace_key)
            self.cond.notify_all()
        if unpin_set:
            CAS_STORE.unpin(unpin_set)

    def running_count(self) -> int:
        with self.cond:
            return len(self.running)

    def pin_blobs(self, blobs) -> str:
        pin_id = uuid.uuid4().hex
        if not blobs:
            return pin_id
        blob_set = set(blobs)
        with self.cond:
            self.pinned_blobs[pin_id] = blob_set
        return pin_id

    def unpin_blobs(self, pin_id: str) -> None:
        with self.cond:
            self.pinned_blobs.pop(pin_id, None)

    def is_blob_protected(self, sha: str) -> bool:
        with self.cond:
            for pinned in self.pinned_blobs.values():
                if sha in pinned:
                    return True
            for j in list(self.pending) + [self.jobs[jid] for jid in self.running if jid in self.jobs]:
                if j.manifest:
                    for f in j.manifest.get("files", ()):
                        if sha in f.get("chunks", ()):
                            return True
            return False

    def protected_state(self):
        with self.cond:
            active_ws = set(self.active_ws_keys)
            for j in self.pending:
                if j.manifest is not None:
                    active_ws.add(j.workspace_key)
            protected_blobs = set()
            for pinned in self.pinned_blobs.values():
                protected_blobs.update(pinned)
            for j in list(self.pending) + [self.jobs[jid] for jid in self.running if jid in self.jobs]:
                if j.manifest:
                    for f in j.manifest.get("files", ()):
                        for sha in f.get("chunks", ()):
                            protected_blobs.add(sha)
            return active_ws, protected_blobs

    def cancel(self, job: Job) -> None:
        should_kill = False
        proc = None
        unpin_set = None
        cancelled_pending = False
        with self.cond:
            job.cancel_requested = True
            if job in self.pending:
                self.pending.remove(job)
                job.state = "cancelled"
                job.finished = time.time()
                if job._pinned_blobs:
                    unpin_set = job._pinned_blobs
                    job._pinned_blobs = set()
                remove_queue_file(job.id)
                cancelled_pending = True
            elif job.state == "running":
                should_kill = True
                proc = job.proc
        if cancelled_pending:
            if unpin_set:
                CAS_STORE.unpin(unpin_set)
            return
        if should_kill:
            killed_container = False
            try:
                res = subprocess.run(["docker", "kill", job.container_name], capture_output=True, timeout=20)
                killed_container = getattr(res, "returncode", 1) == 0
            except (OSError, subprocess.SubprocessError):
                pass
            if not killed_container and proc is not None and hasattr(proc, "terminate"):
                try:
                    proc.terminate()
                except (OSError, subprocess.SubprocessError):
                    pass

    def stats(self):
        with self.cond:
            return {"queued": len(self.pending), "running": len(self.running), "capacity": CFG["concurrency"]}

    def prune_workspace_locks(self, keys=None) -> int:
        with self.cond:
            protected = set(self.active_ws_keys)
            for j in self.pending:
                if j.manifest is not None:
                    protected.add(j.workspace_key)
            for jid in self.running:
                j = self.jobs.get(jid)
                if j is not None and j.manifest is not None:
                    protected.add(j.workspace_key)
            candidates = list(self.ws_locks.keys()) if keys is None else list(keys)
            removed = 0
            for ws_key in candidates:
                if ws_key in protected:
                    continue
                lk = self.ws_locks.get(ws_key)
                if lk is None or lk.locked():
                    continue
                del self.ws_locks[ws_key]
                removed += 1
            return removed

    def cleanup(self) -> None:
        now = time.time()
        with self.cond:
            expired = [j for j in self.jobs.values()
                       if j.finished and now - j.finished > CFG["artifact_ttl"]]
            for job in expired:
                del self.jobs[job.id]
            for key in [k for k, w in self.rate.items() if not w or now - w[-1] > 3600]:
                del self.rate[key]
        self.prune_workspace_locks()
        for job in expired:
            shutil.rmtree(artifact_dir(job.id), ignore_errors=True)
            remove_queue_file(job.id)


QUEUE = BuildQueue()


def prune_storage(force: bool = False, extra_protected_blobs: set[str] | None = None) -> None:
    active_ws, protected_blobs = QUEUE.protected_state()
    if extra_protected_blobs:
        protected_blobs = protected_blobs | set(extra_protected_blobs)
    ws_root_base = os.path.join(CFG["data_dir"], "workspaces")
    now = time.time()
    if os.path.isdir(ws_root_base):
        entries = []
        total_ws = 0
        for name in os.listdir(ws_root_base):
            wpath = os.path.join(ws_root_base, name)
            if not os.path.isdir(wpath):
                continue
            marker = os.path.join(wpath, ".last_used")
            try:
                mtime = os.path.getmtime(marker if os.path.exists(marker) else wpath)
            except OSError:
                mtime = now
            sz = dir_size_bytes(wpath)
            total_ws += sz
            entries.append((mtime, sz, name, wpath))
        entries.sort(key=lambda item: item[0])
        limit_ws = CFG["workspaces_max_bytes"] // 2 if force else CFG["workspaces_max_bytes"]
        for mtime, sz, name, wpath in entries:
            if name in active_ws:
                continue
            is_expired = (now - mtime) > CFG["workspace_ttl"]
            if not is_expired and total_ws <= limit_ws:
                continue
            ws_lock = QUEUE.try_acquire_workspace_lock(name)
            if ws_lock is None:
                continue
            try:
                marker = os.path.join(wpath, ".last_used")
                try:
                    fresh_mtime = os.path.getmtime(marker if os.path.exists(marker) else wpath)
                except OSError:
                    continue
                fresh_expired = (time.time() - fresh_mtime) > CFG["workspace_ttl"]
                if not fresh_expired and (total_ws <= limit_ws or fresh_mtime > mtime):
                    continue
                _purge_symlinks_in_tree(wpath)
                shutil.rmtree(wpath, ignore_errors=True)
                total_ws = max(0, total_ws - sz)
            finally:
                ws_lock.release()

    cas_target = CFG["cas_max_bytes"] // 2 if force else CFG["cas_max_bytes"]
    CAS_STORE.prune(
        protected_hashes=protected_blobs,
        target_bytes=cas_target,
    )
    QUEUE.prune_workspace_locks()


# --------------------------------------------------------------------------- Zero-Knowledge WebSocket Sync Relay


class SyncClient:
    def __init__(self, handler, ip: str, client_id: str, role: str, room: str):
        self.handler = handler
        self.ip = ip
        self.client_id = client_id
        self.role = role
        self.room = room
        self.write_lock = threading.Lock()
        self.closed = False
        self.slot_counted = False
        self.last_seen = time.time()


class SyncRelayHub:
    def __init__(self):
        self.lock = threading.Lock()
        self.rooms = defaultdict(list)  # room -> [SyncClient]
        self.by_ip = defaultdict(int)
        self.total_connections = 0

    def _release_slot_locked(self, ip: str) -> None:
        self.total_connections = max(0, self.total_connections - 1)
        if ip in self.by_ip:
            self.by_ip[ip] = max(0, self.by_ip[ip] - 1)
            if self.by_ip[ip] == 0:
                del self.by_ip[ip]

    def can_accept_ip(self, ip: str) -> bool:
        with self.lock:
            if self.total_connections >= CFG["max_sync_total"]:
                return False
            if self.by_ip[ip] >= CFG["max_sync_per_ip"]:
                return False
            return True

    def reserve_connection(self, ip: str) -> bool:
        with self.lock:
            if self.total_connections >= CFG["max_sync_total"]:
                return False
            if self.by_ip[ip] >= CFG["max_sync_per_ip"]:
                return False
            self.total_connections += 1
            self.by_ip[ip] += 1
            return True

    def release_connection(self, ip: str) -> None:
        with self.lock:
            self._release_slot_locked(ip)

    def join(self, client: SyncClient, reserved: bool = False):
        superseded = []
        with self.lock:
            peers = self.rooms[client.room]
            same = [p for p in peers if p.client_id == client.client_id]
            for old in same:
                peers.remove(old)
                if old.slot_counted:
                    self._release_slot_locked(old.ip)
                    old.slot_counted = False
                old.closed = True
                superseded.append(old)
            if len(peers) >= CFG["max_sync_per_room"]:
                if not peers:
                    del self.rooms[client.room]
                existing = None
            else:
                existing = list(peers)
                peers.append(client)
                if not reserved:
                    self.total_connections += 1
                    self.by_ip[client.ip] += 1
                client.slot_counted = True
        for old in superseded:
            conn = getattr(getattr(old, "handler", None), "connection", None)
            if conn is not None:
                try:
                    conn.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass
        return existing

    def leave(self, client: SyncClient):
        remaining = []
        superseded = False
        with self.lock:
            peers = self.rooms.get(client.room)
            if peers and client in peers:
                peers.remove(client)
                if client.slot_counted:
                    self._release_slot_locked(client.ip)
                    client.slot_counted = False
                remaining = list(peers)
                superseded = any(p.client_id == client.client_id for p in remaining)
                if not peers:
                    del self.rooms[client.room]
            elif peers:
                superseded = any(p.client_id == client.client_id for p in peers)
                if client.slot_counted:
                    self._release_slot_locked(client.ip)
                    client.slot_counted = False
            elif client.slot_counted:
                self._release_slot_locked(client.ip)
                client.slot_counted = False
            client.closed = True
        return [] if superseded else remaining

    def peers_for(self, client: SyncClient):
        with self.lock:
            return [p for p in self.rooms.get(client.room, ()) if p is not client and not p.closed]

    def stats(self):
        with self.lock:
            return {
                "syncRooms": len(self.rooms),
                "syncClients": sum(len(v) for v in self.rooms.values()),
            }


SYNC_HUB = SyncRelayHub()


def _ws_read_exact(rfile, n: int) -> bytes:
    buf = bytearray()
    while len(buf) < n:
        chunk = rfile.read(n - len(buf))
        if not chunk:
            raise EOFError("WebSocket EOF")
        buf.extend(chunk)
    return bytes(buf)


def _ws_send_frame(client: SyncClient, opcode: int, payload: bytes = b"") -> bool:
    if client.closed:
        return False
    length = len(payload)
    if length < 126:
        header = bytes([0x80 | (opcode & 0x0F), length])
    elif length < 65536:
        header = struct.pack("!BBH", 0x80 | (opcode & 0x0F), 126, length)
    else:
        header = struct.pack("!BBQ", 0x80 | (opcode & 0x0F), 127, length)
    try:
        with client.write_lock:
            if client.closed:
                return False
            client.handler.wfile.write(header + payload)
            client.handler.wfile.flush()
        return True
    except OSError:
        client.closed = True
        return False


def _ws_send_json(client: SyncClient, obj: dict) -> bool:
    data = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    return _ws_send_frame(client, 0x1, data)


def _ws_read_message(handler, client: SyncClient):
    """Read one full RFC 6455 data message from handler.rfile, handling fragmentation & control frames."""
    rfile = handler.rfile
    fragments = bytearray()
    collecting = False
    msg_opcode = 0x1

    while True:
        b1, b2 = _ws_read_exact(rfile, 2)
        fin = (b1 & 0x80) != 0
        opcode = b1 & 0x0F
        masked = (b2 & 0x80) != 0
        length = b2 & 0x7F

        if not masked:
            # RFC 6455 section 5.1: client->server frames MUST be masked
            _ws_send_frame(client, 0x8, struct.pack("!H", 1002))
            return None

        if length == 126:
            (length,) = struct.unpack("!H", _ws_read_exact(rfile, 2))
        elif length == 127:
            (length,) = struct.unpack("!Q", _ws_read_exact(rfile, 8))

        if length > CFG["max_ws_message"]:
            _ws_send_frame(client, 0x8, struct.pack("!H", 1009))
            return None

        mask_key = _ws_read_exact(rfile, 4)
        payload = bytearray(_ws_read_exact(rfile, length))
        if payload:
            m0, m1, m2, m3 = mask_key
            for i in range(len(payload)):
                r = i & 3
                payload[i] ^= m0 if r == 0 else (m1 if r == 1 else (m2 if r == 2 else m3))
        raw = bytes(payload)
        client.last_seen = time.time()

        # Control frames (may appear in between fragments)
        if opcode == 0x8:
            _ws_send_frame(client, 0x8, raw[:2] if len(raw) >= 2 else struct.pack("!H", 1000))
            return None
        if opcode == 0x9:
            _ws_send_frame(client, 0xA, raw[:125])
            continue
        if opcode == 0xA:
            continue

        if opcode in (0x1, 0x2):
            if collecting:
                _ws_send_frame(client, 0x8, struct.pack("!H", 1002))
                return None
            msg_opcode = opcode
            fragments = bytearray(raw)
            if fin:
                return msg_opcode, bytes(fragments)
            collecting = True
        elif opcode == 0x0:
            if not collecting:
                _ws_send_frame(client, 0x8, struct.pack("!H", 1002))
                return None
            if len(fragments) + len(raw) > CFG["max_ws_message"]:
                _ws_send_frame(client, 0x8, struct.pack("!H", 1009))
                return None
            fragments.extend(raw)
            if fin:
                return msg_opcode, bytes(fragments)
        else:
            _ws_send_frame(client, 0x8, struct.pack("!H", 1002))
            return None


# --------------------------------------------------------------------------- Worker


def safe_src_join(src_root: str, rel_path: str) -> str:
    base = os.path.realpath(src_root)
    joined = os.path.abspath(os.path.join(base, *rel_path.split("/")))
    if not joined.startswith(base + os.sep):
        raise ValueError("Path escapes workspace src root")
    return joined


def _purge_symlinks_in_tree(root: str) -> None:
    if os.path.islink(root):
        os.unlink(root)
        return
    if not os.path.isdir(root):
        return
    try:
        st = os.lstat(root)
        if (st.st_mode & 0o700) != 0o700:
            os.chmod(root, (st.st_mode & 0o777) | 0o700)
    except OSError:
        pass
    for cur_root, dirs, files in os.walk(root, topdown=True, followlinks=False):
        try:
            st = os.lstat(cur_root)
            if (st.st_mode & 0o700) != 0o700:
                os.chmod(cur_root, (st.st_mode & 0o777) | 0o700)
        except OSError:
            pass
        keep_dirs = []
        for d in dirs:
            dpath = os.path.join(cur_root, d)
            if os.path.islink(dpath):
                os.unlink(dpath)
            else:
                try:
                    dst = os.lstat(dpath)
                    if (dst.st_mode & 0o700) != 0o700:
                        os.chmod(dpath, (dst.st_mode & 0o777) | 0o700)
                except OSError:
                    pass
                keep_dirs.append(d)
        dirs[:] = keep_dirs
        for f in files:
            fpath = os.path.join(cur_root, f)
            if os.path.islink(fpath):
                os.unlink(fpath)


def _ensure_clean_dir(path: str, reset: bool = False) -> None:
    if os.path.islink(path) or (os.path.lexists(path) and not os.path.isdir(path)):
        os.unlink(path)
    elif reset and os.path.isdir(path):
        _purge_symlinks_in_tree(path)
        shutil.rmtree(path, ignore_errors=True)
        if os.path.islink(path) or (os.path.lexists(path) and not os.path.isdir(path)):
            os.unlink(path)
    os.makedirs(path, exist_ok=True)


def _open_nofollow(path: str, flags: int, mode: int = 0o644):
    if os.path.islink(path):
        os.unlink(path)
    nofollow = getattr(os, "O_NOFOLLOW", 0)
    return os.open(path, flags | nofollow, mode)


def _assert_inside_real_root(real_root: str, target_path: str) -> None:
    resolved = os.path.realpath(target_path)
    if resolved != real_root and not resolved.startswith(real_root + os.sep):
        raise ValueError("Resolved path escapes workspace src root")


def _container_ids():
    euid = getattr(os, "getuid", lambda: 1000)()
    egid = getattr(os, "getgid", lambda: 1000)()
    if euid == 0:
        return 1000, 1000, True
    return euid, egid, False


def _chown_no_follow(path: str, uid: int, gid: int) -> None:
    if os.path.islink(path):
        return
    lchown_fn = getattr(os, "lchown", None)
    if lchown_fn is not None:
        lchown_fn(path, uid, gid)
        return
    chown_fn = getattr(os, "chown", None)
    if chown_fn is not None:
        chown_fn(path, uid, gid, follow_symlinks=False)


def _chown_tree(path: str, uid: int, gid: int) -> None:
    if getattr(os, "lchown", None) is None and getattr(os, "chown", None) is None:
        return
    try:
        _chown_no_follow(path, uid, gid)
    except OSError:
        return
    for root, dirs, files in os.walk(path, topdown=True, followlinks=False):
        keep_dirs = []
        for d in dirs:
            dpath = os.path.join(root, d)
            if os.path.islink(dpath):
                continue
            keep_dirs.append(d)
            try:
                _chown_no_follow(dpath, uid, gid)
            except OSError:
                pass
        dirs[:] = keep_dirs
        for f in files:
            fpath = os.path.join(root, f)
            if os.path.islink(fpath):
                continue
            try:
                _chown_no_follow(fpath, uid, gid)
            except OSError:
                pass


def prepare_incremental_workspace(job: Job):
    ws_root = os.path.abspath(workspace_dir(job.workspace_key))
    src_root = os.path.join(ws_root, "src")
    out_dir = os.path.join(ws_root, "out")
    home_dir = os.path.join(ws_root, "home")
    stg_root = os.path.abspath(stage_dir(job.id))
    _ensure_clean_dir(ws_root, reset=False)
    _ensure_clean_dir(src_root, reset=False)
    _ensure_clean_dir(out_dir, reset=True)
    _ensure_clean_dir(home_dir, reset=False)
    _ensure_clean_dir(stg_root, reset=True)

    # Security: container mounts /work/{src,out,home}:rw, so purge all symlinks
    # across ws_root before host user b3012 performs any file delete/replace/chown.
    _purge_symlinks_in_tree(ws_root)
    real_src_root = os.path.realpath(src_root)

    # Touch LRU marker safely without following symlinks
    marker = os.path.join(ws_root, ".last_used")
    fd = _open_nofollow(marker, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
    os.close(fd)
    try:
        os.utime(marker, None)
    except OSError:
        pass

    manifest_file = os.path.join(ws_root, ".3012-manifest.json")
    prev_files = {}
    if os.path.islink(manifest_file):
        os.unlink(manifest_file)
    try:
        if os.path.isfile(manifest_file) and os.path.getsize(manifest_file) <= 8 * 1024 * 1024:
            mfd = os.open(manifest_file, os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0))
            with os.fdopen(mfd, "r", encoding="utf-8") as fh:
                loaded = json.load(fh)
                if isinstance(loaded, dict):
                    prev_files = loaded
    except (OSError, json.JSONDecodeError):
        prev_files = {}

    entries = job.manifest.get("files", [])
    new_paths = {f["path"] for f in entries}

    # Remove files deleted since last build and clean empty parent dirs
    for old_rel in list(prev_files.keys()):
        if old_rel not in new_paths:
            try:
                old_abs = safe_src_join(real_src_root, old_rel)
                old_parent = os.path.dirname(old_abs)
                if os.path.exists(old_parent):
                    _assert_inside_real_root(real_src_root, old_parent)
                if os.path.islink(old_abs):
                    os.unlink(old_abs)
                elif os.path.isdir(old_abs):
                    _assert_inside_real_root(real_src_root, old_abs)
                    shutil.rmtree(old_abs, ignore_errors=True)
                elif os.path.lexists(old_abs):
                    os.unlink(old_abs)
                cur = old_parent
                while cur != real_src_root and cur.startswith(real_src_root + os.sep):
                    try:
                        os.rmdir(cur)
                        cur = os.path.dirname(cur)
                    except OSError:
                        break
            except (ValueError, OSError):
                pass

    new_meta_map = {}
    updated_count = 0
    kept_count = 0
    sync_tmp = os.path.join(ws_root, f".sync_tmp.{job.id[:12]}")
    if os.path.islink(sync_tmp):
        os.unlink(sync_tmp)

    for entry in entries:
        rel = entry["path"]
        size = entry["size"]
        chunks = entry["chunks"]
        is_exec = bool(entry.get("exec", False))
        meta = {"size": size, "chunks": chunks, "exec": is_exec}
        new_meta_map[rel] = meta

        dst = safe_src_join(real_src_root, rel)
        prev_meta = prev_files.get(rel)
        if (
            prev_meta == meta
            and os.path.isfile(dst)
            and not os.path.islink(dst)
            and os.path.getsize(dst) == size
        ):
            kept_count += 1
            continue

        parent = os.path.dirname(dst)
        # Ensure no regular file or symlink blocks parent directory creation
        rel_parts = rel.split("/")[:-1]
        walk_dir = real_src_root
        for part in rel_parts:
            walk_dir = os.path.join(walk_dir, part)
            if os.path.islink(walk_dir) or (os.path.lexists(walk_dir) and not os.path.isdir(walk_dir)):
                os.unlink(walk_dir)
        os.makedirs(parent, exist_ok=True)
        _assert_inside_real_root(real_src_root, parent)
        if os.path.islink(dst):
            os.unlink(dst)
        elif os.path.isdir(dst):
            _assert_inside_real_root(real_src_root, dst)
            shutil.rmtree(dst, ignore_errors=True)

        tfd = _open_nofollow(sync_tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
        with os.fdopen(tfd, "wb") as out_fh:
            if size > 0 and chunks:
                for sha in chunks:
                    if sha == EMPTY_SHA256:
                        continue
                    bpath = CAS_STORE.blob_path(sha)
                    with open(bpath, "rb") as in_fh:
                        shutil.copyfileobj(in_fh, out_fh, length=65536)
        try:
            os.chmod(sync_tmp, 0o755 if is_exec else 0o644)
        except OSError:
            pass
        os.replace(sync_tmp, dst)
        updated_count += 1

    tmp_manifest = manifest_file + f".tmp.{job.id[:12]}"
    mfd = _open_nofollow(tmp_manifest, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o644)
    with os.fdopen(mfd, "w", encoding="utf-8") as fh:
        json.dump(new_meta_map, fh, separators=(",", ":"))
    os.replace(tmp_manifest, manifest_file)

    uid, gid, need_chown = _container_ids()
    if need_chown:
        _chown_tree(ws_root, uid, gid)

    passwd_file = None
    if uid != 1000:
        passwd_file = os.path.join(stg_root, "passwd")
        with open(passwd_file, "w", encoding="utf-8") as fh:
            fh.write(
                "root:x:0:0:root:/root:/bin/bash\n"
                f"builder:x:{uid}:{gid}:builder:/work/home:/bin/bash\n"
                "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n"
            )
        try:
            os.chmod(passwd_file, 0o644)
        except OSError:
            pass

    return ws_root, stg_root, uid, gid, passwd_file, updated_count, len(entries)


def docker_command(job: Job, ws_root=None, uid: int = 1000, gid: int = 1000, passwd_file=None, make_jobs: int = 2):
    cmd = [
        "docker", "run", "--rm", "-i",
        "--name", job.container_name,
        "--hostname", "builder",
        "--network", "none",
        "--read-only",
    ]
    if ws_root is not None:
        # Mount ONLY src/out/home subdirs over an ephemeral /work tmpfs so host metadata
        # (.3012-manifest.json, .last_used, .sync_tmp.*) is completely isolated from the container.
        cmd += [
            "--tmpfs", f"/work:rw,nosuid,nodev,size=16m,uid={uid},gid={gid},mode=0700",
            "-v", f"{os.path.join(ws_root, 'src')}:/work/src:rw",
            "-v", f"{os.path.join(ws_root, 'out')}:/work/out:rw",
            "-v", f"{os.path.join(ws_root, 'home')}:/work/home:rw",
            "--tmpfs", f"/tmp:rw,exec,nosuid,nodev,size=256m,uid={uid},gid={gid},mode=1777",
            "--user", f"{uid}:{gid}",
            "-e", "BUILD_MODE=incremental",
            "-e", "CLEAN_BUILD=" + ("1" if job.clean_build else "0"),
        ]
        if passwd_file:
            cmd += ["-v", f"{passwd_file}:/etc/passwd:ro"]
    else:
        cmd += [
            "--tmpfs", "/work:rw,exec,nosuid,nodev,size=768m,uid=1000,gid=1000,mode=0700",
            "--tmpfs", "/tmp:rw,exec,nosuid,nodev,size=256m,uid=1000,gid=1000,mode=1777",
            "--user", "1000:1000",
            "-e", "BUILD_MODE=zip",
        ]
    cmd += [
        "--cap-drop", "ALL",
        "--security-opt", "no-new-privileges",
        "--pids-limit", "256",
        "--memory", CFG["memory"],
        "--memory-swap", CFG["memory"],
        "--cpus", CFG["cpus"],
        "--cpu-shares", "256",
        "--oom-score-adj", "500",
        "--ulimit", "nofile=1024:1024",
        "--ulimit", "fsize=268435456:268435456",
        "--log-driver", "none",
        "-e", "USER=builder",
        "-e", "LOGNAME=builder",
        "-e", f"MAKE_JOBS={make_jobs}",
        "-e", "PACKAGE_SCHEME=" + job.scheme,
    ]
    if CFG["runtime"]:
        cmd += ["--runtime", CFG["runtime"]]
    cmd.append(CFG["image"])
    return cmd


MAX_ARTIFACT_FILES = 64


def extract_artifacts_stream(job: Job, stream):
    target = artifact_dir(job.id)
    os.makedirs(target, exist_ok=True)
    files = []
    seen_names = set()
    total_written = 0
    try:
        with tarfile.open(fileobj=stream, mode="r|") as tar:
            for member in tar:
                if len(files) >= MAX_ARTIFACT_FILES:
                    break
                if not member.isfile():
                    continue
                name = os.path.basename(member.name)
                if not FILE_RE.match(name) or not name.endswith(ALLOWED_EXT):
                    continue
                if name in seen_names:
                    continue
                if member.size < 0 or member.size > CFG["max_artifact_bytes"] or total_written + member.size > CFG["max_artifact_bytes"]:
                    continue
                src = tar.extractfile(member)
                if src is None:
                    continue
                path = os.path.join(target, name)
                written = 0
                oversize = False
                with open(path, "wb") as dst:
                    while True:
                        chunk = src.read(65536)
                        if not chunk:
                            break
                        written += len(chunk)
                        if written > CFG["max_artifact_bytes"] or total_written + written > CFG["max_artifact_bytes"]:
                            oversize = True
                            break
                        dst.write(chunk)
                if oversize:
                    try:
                        os.unlink(path)
                    except OSError:
                        pass
                    continue
                seen_names.add(name)
                total_written += written
                files.append({"name": name, "size": written})
                if len(files) >= MAX_ARTIFACT_FILES:
                    break
    except (tarfile.TarError, EOFError, OSError):
        pass
    return files


def run_job(job: Job) -> None:
    with QUEUE.cond:
        job.state = "running"
        job.started = time.time()
        cancelled_early = job.cancel_requested

    if cancelled_early:
        job.state = "cancelled"
        job.finished = time.time()
        remove_queue_file(job.id)
        return

    avail_ram = host_available_ram_mb()
    make_jobs = 1 if avail_ram < 450 else CFG["make_jobs"]

    is_cas = job.manifest is not None
    ws_lock = QUEUE.workspace_lock(job.workspace_key) if is_cas else None
    ws_root = None
    stg_root = None

    try:
        if ws_lock is not None:
            ws_lock.acquire()
            ws_root, stg_root, uid, gid, passwd_file, updated_cnt, total_cnt = prepare_incremental_workspace(job)
            job.append_log(
                f"[3012] Bắt đầu CAS delta build ({job.project_slug} • {job.scheme} • cập nhật {updated_cnt}/{total_cnt} file, giới hạn {CFG['timeout']}s).\n".encode()
            )
            dcmd = docker_command(
                job,
                ws_root=ws_root,
                uid=uid,
                gid=gid,
                passwd_file=passwd_file,
                make_jobs=make_jobs,
            )
        else:
            job.append_log(
                f"[3012] Bắt đầu build (scheme: {job.scheme}, giới hạn {CFG['timeout']}s, RAM {CFG['memory']}).\n".encode()
            )
            dcmd = docker_command(job, make_jobs=make_jobs)

        with QUEUE.cond:
            if job.cancel_requested:
                job.state = "cancelled"
                remove_queue_file(job.id)
                job.append_log("\n[3012] Build đã bị huỷ.\n".encode())
                return

        proc = subprocess.Popen(
            dcmd,
            stdin=subprocess.PIPE if not is_cas else subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )

        with QUEUE.cond:
            job.proc = proc
            cancelled_during_launch = job.cancel_requested

        if cancelled_during_launch:
            try:
                if proc.stdin:
                    proc.stdin.close()
            except OSError:
                pass
            try:
                if hasattr(proc, "terminate"):
                    proc.terminate()
            except (OSError, subprocess.SubprocessError):
                pass
            try:
                subprocess.run(["docker", "kill", job.container_name], capture_output=True, timeout=20)
            except (OSError, subprocess.SubprocessError):
                pass
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                try:
                    if hasattr(proc, "kill"):
                        proc.kill()
                    subprocess.run(["docker", "kill", job.container_name], capture_output=True, timeout=20)
                    proc.wait(timeout=5)
                except (OSError, subprocess.SubprocessError):
                    pass
            except (OSError, subprocess.SubprocessError):
                pass
            for stream in (proc.stdout, proc.stderr):
                try:
                    if stream:
                        stream.close()
                except OSError:
                    pass
            remove_queue_file(job.id)
            job.exit_code = getattr(proc, "returncode", None)
            job.state = "cancelled"
            job.files = []
            shutil.rmtree(artifact_dir(job.id), ignore_errors=True)
            job.append_log("\n[3012] Build đã bị huỷ.\n".encode())
            return

        def feed():
            try:
                with open(job.payload_path, "rb") as src:
                    while True:
                        chunk = src.read(65536)
                        if not chunk:
                            break
                        proc.stdin.write(chunk)
            except (BrokenPipeError, OSError):
                pass
            finally:
                try:
                    if proc.stdin:
                        proc.stdin.close()
                except OSError:
                    pass
                remove_queue_file(job.id)

        def pump_log():
            try:
                while True:
                    chunk = proc.stderr.read(8192)
                    if not chunk:
                        break
                    job.append_log(chunk)
            except OSError:
                pass

        extracted_files = []

        def pump_out():
            nonlocal extracted_files
            try:
                extracted_files = extract_artifacts_stream(job, proc.stdout)
                while proc.stdout.read(65536):
                    pass
            except OSError:
                pass

        t_log = threading.Thread(target=pump_log, daemon=True)
        t_out = threading.Thread(target=pump_out, daemon=True)
        t_feed = threading.Thread(target=feed, daemon=True) if not is_cas else None
        t_log.start()
        t_out.start()
        if t_feed is not None:
            t_feed.start()

        timed_out = False
        try:
            proc.wait(timeout=CFG["timeout"])
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                subprocess.run(["docker", "kill", job.container_name], capture_output=True, timeout=20)
            except (OSError, subprocess.SubprocessError):
                pass
            try:
                proc.wait(timeout=30)
            except subprocess.TimeoutExpired:
                try:
                    proc.kill()
                    proc.wait(timeout=10)
                except (OSError, subprocess.SubprocessError):
                    pass
        t_out.join(timeout=60)
        if t_out.is_alive():
            try:
                if proc.stdout:
                    proc.stdout.close()
            except OSError:
                pass
            t_out.join(timeout=10)
        t_log.join(timeout=10)
        if t_log.is_alive():
            try:
                if proc.stderr:
                    proc.stderr.close()
            except OSError:
                pass
            t_log.join(timeout=5)
        if t_feed is not None:
            t_feed.join(timeout=10)

        remove_queue_file(job.id)
        job.exit_code = proc.returncode
        files = extracted_files

        if job.cancel_requested:
            job.state = "cancelled"
            job.files = []
            shutil.rmtree(artifact_dir(job.id), ignore_errors=True)
            job.append_log("\n[3012] Build đã bị huỷ.\n".encode())
        elif timed_out:
            job.state = "failed"
            job.error = "timeout"
            job.files = []
            shutil.rmtree(artifact_dir(job.id), ignore_errors=True)
            job.append_log(f"\n[3012] Quá thời gian {CFG['timeout']} giây — build đã bị dừng.\n".encode())
        elif proc.returncode == 0 and files:
            job.state = "succeeded"
            job.files = files
            job.append_log(("\n[3012] Build thành công: " + ", ".join(f["name"] for f in files) + "\n").encode())
        else:
            job.state = "failed"
            job.error = "build_failed" if proc.returncode not in (125, 126, 127) else "runner_error"
            job.files = []
            shutil.rmtree(artifact_dir(job.id), ignore_errors=True)
            if proc.returncode == 137:
                job.append_log(f"\n[3012] Build bị dừng do vượt giới hạn RAM ({CFG['memory']}).\n".encode())
            job.append_log(f"\n[3012] Build thất bại (exit code {proc.returncode}).\n".encode())
    finally:
        with QUEUE.cond:
            job.proc = None
        if ws_lock is not None:
            if ws_root:
                try:
                    _purge_symlinks_in_tree(ws_root)
                except OSError:
                    pass
            ws_lock.release()
        if stg_root:
            shutil.rmtree(stg_root, ignore_errors=True)
        job.finished = time.time()
        log(
            f"job={job.id[:8]} device={short_hash(job.device)} mode={'cas' if is_cas else 'zip'} "
            f"state={job.state} exit={job.exit_code} secs={(job.finished - job.started):.1f}"
        )


def worker_loop() -> None:
    while True:
        job = QUEUE.next_job()
        try:
            if job.cancel_requested:
                job.state = "cancelled"
                job.finished = time.time()
                remove_queue_file(job.id)
                continue
            run_job(job)
        except Exception as exc:  # never let a worker die
            job.state = "failed"
            job.error = "internal_error"
            job.finished = time.time()
            remove_queue_file(job.id)
            job.append_log(f"\n[3012] Lỗi nội bộ máy chủ: {type(exc).__name__}\n".encode())
            log(f"job={job.id[:8]} internal error: {exc!r}")
        finally:
            QUEUE.done(job)


def janitor_loop() -> None:
    while True:
        time.sleep(60)
        try:
            QUEUE.cleanup()
            prune_storage(force=False)
        except Exception as exc:
            log(f"janitor error: {exc!r}")


# --------------------------------------------------------------------------- Companion /sync.mjs Script Template

SYNC_MJS_TEMPLATE = r"""#!/usr/bin/env node
// 3012 PC Sync Companion v5.13 (Zero npm dependencies! Requires Node.js 18+; supports v5.9+ guarded review protocol)
// Chay trong thu muc code tren PC: node sync.mjs [--key=<KEY>] [--pin=<6SO>] [--dir=<PATH>]
import http from "node:http";
import net from "node:net";
import tls from "node:tls";
import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import crypto from "node:crypto";
import { spawn } from "node:child_process";

function makeSyncReview(fsMod, pathMod, cryptoMod, root, canWrite = () => true) {
  const base = fsMod.realpathSync(root);
  const basePrefix = base.endsWith(pathMod.sep) ? base : base + pathMod.sep;
  const isWin = typeof process !== "undefined" && process.platform === "win32";
  const LIMIT = 8 * 1024 * 1024;
  function isUnsafeSegment(x) {
    if (!x || x === "." || x === ".." || x.includes(":")) return true;
    const norm = x.toLowerCase().replace(/[. ]+$/, "");
    return !norm || norm === ".git" || norm === ".3012" || norm === ".3012meta";
  }
  function resolve(rel) {
    if (typeof rel !== "string" || !rel || rel.includes("\\") || rel.includes("\0") ||
        rel.startsWith("/") || rel.split("/").some(isUnsafeSegment)) throw new Error("Unsafe sync path");
    const target = pathMod.resolve(base, rel);
    const inside = isWin
      ? target.toLowerCase().startsWith(basePrefix.toLowerCase())
      : target.startsWith(basePrefix);
    if (!inside) throw new Error("Outside workspace");
    let current = base;
    for (const part of rel.split("/")) {
      current = pathMod.join(current, part);
      try { if (fsMod.lstatSync(current).isSymbolicLink()) throw new Error("Symlinks require manual review"); }
      catch (error) { if (error.code !== "ENOENT") throw error; }
    }
    return target;
  }
  function capture(rel) {
    const target = resolve(rel);
    let bytes = 0, count = 0, text = null, type = "missing";
    const hash = cryptoMod.createHash("sha256");
    function visit(file, name) {
      if (++count > 1000) throw new Error("Review exceeds 1000 entries");
      let stat;
      try { stat = fsMod.lstatSync(file); }
      catch (error) {
        if (error.code === "ENOENT" && name === "") { hash.update("missing"); return; }
        throw error;
      }
      if (stat.isSymbolicLink()) throw new Error("Symlinks require manual review");
      if (stat.isDirectory()) {
        if (name === "") type = "directory";
        hash.update(JSON.stringify(["directory", name]));
        for (const child of fsMod.readdirSync(file).sort()) visit(pathMod.join(file, child), name ? name + "/" + child : child);
      } else if (stat.isFile()) {
        if (stat.size > 1048576) throw new Error("File exceeds 1 MiB review limit");
        const fd = fsMod.openSync(file, "r");
        let body;
        try {
          const buffer = Buffer.alloc(1048577);
          let used = 0, n;
          while (used < buffer.length && (n = fsMod.readSync(fd, buffer, used, buffer.length - used, null)) > 0) used += n;
          body = buffer.subarray(0, used);
        } finally { fsMod.closeSync(fd); }
        bytes += body.length;
        if (body.length > 1048576 || bytes > LIMIT) throw new Error("Review exceeds 8 MiB");
        hash.update(JSON.stringify(["file", name, body.length]));
        hash.update(body);
        if (name === "") {
          type = "file";
          const decoded = body.toString("utf8");
          if (!body.includes(0) && Buffer.from(decoded, "utf8").equals(body)) text = decoded;
        }
      } else throw new Error("Unsupported filesystem entry");
    }
    visit(target, "");
    return { path: rel, type, content: text, bytes, revision: hash.digest("hex") };
  }
  function read(paths) {
    if (!Array.isArray(paths) || paths.length < 1 || paths.length > 2) throw new Error("Review one change at a time");
    return paths.map(capture);
  }
  function backup(paths, id) {
    const assertSafeDir = p => {
      try {
        const s = fsMod.lstatSync(p);
        if (!s.isDirectory() || s.isSymbolicLink()) throw new Error("Unsafe backup directory");
      } catch (e) {
        if (e.code !== "ENOENT") throw e;
      }
    };
    const meta = pathMod.join(base, ".3012");
    assertSafeDir(meta);
    const parent = pathMod.join(meta, "sync-backups");
    assertSafeDir(parent);
    fsMod.mkdirSync(parent, { recursive: true });
    const folder = pathMod.join(parent, id);
    fsMod.mkdirSync(folder);
    for (let i = 0; i < paths.length; i++) {
      const source = resolve(paths[i]);
      if (fsMod.existsSync(source)) fsMod.cpSync(source, pathMod.join(folder, String(i)), { recursive: true, errorOnExist: true, force: false });
    }
    fsMod.writeFileSync(pathMod.join(folder, "manifest.json"), JSON.stringify({ paths }), { flag: "wx" });
    const histories = fsMod.readdirSync(parent).filter(name => /^[a-f0-9-]{36}$/i.test(name))
      .map(name => ({ name, time: fsMod.lstatSync(pathMod.join(parent, name)).mtimeMs }))
      .sort((a, b) => b.time - a.time);
    for (const old of histories.slice(20)) {
      try { fsMod.rmSync(pathMod.join(parent, old.name), { recursive: true, force: true }); } catch {}
    }
  }
  function apply(message) {
    if (message.root !== base) throw new Error("PC workspace changed; preview again");
    const change = message.change || {};
    const paths = change.kind === "rename" ? [change.oldPath, change.path] : [change.path];
    const states = read(paths);
    if (!message.expected || states.some(s => message.expected[s.path] !== s.revision)) throw new Error("PC file changed since preview; refresh and review again");
    const targets = paths.map(resolve);
    if (!canWrite(targets)) throw new Error("Unsaved VS Code buffer; save or resolve it on PC first");
    if (!["upsert", "delete", "rename", "mkdir"].includes(change.kind)) throw new Error("Unsupported change");
    if (change.kind === "upsert" && (typeof change.content !== "string" || Buffer.byteLength(change.content) > 1048576)) throw new Error("Invalid content");
    if (change.kind === "upsert" && states[0].type === "directory") throw new Error("Cannot replace a folder with text");
    if (change.kind === "rename" && (states[0].type === "missing" || states[1].type !== "missing")) throw new Error("Rename source missing or destination exists");
    if (change.kind === "mkdir" && !["missing", "directory"].includes(states[0].type)) throw new Error("Destination is not a directory");
    backup(paths, cryptoMod.randomUUID());
    if (change.kind === "upsert") {
      fsMod.mkdirSync(pathMod.dirname(targets[0]), { recursive: true });
      const temporary = pathMod.join(pathMod.dirname(targets[0]), ".3012-write-" + cryptoMod.randomUUID());
      try {
        fsMod.writeFileSync(temporary, change.content, { flag: "wx", encoding: "utf8" });
        fsMod.renameSync(temporary, targets[0]);
      } finally { if (fsMod.existsSync(temporary)) fsMod.unlinkSync(temporary); }
    } else if (change.kind === "delete") {
      if (states[0].type !== "missing") fsMod.rmSync(targets[0], { recursive: true });
    } else if (change.kind === "rename") {
      fsMod.mkdirSync(pathMod.dirname(targets[1]), { recursive: true });
      fsMod.renameSync(targets[0], targets[1]);
    } else fsMod.mkdirSync(targets[0], { recursive: true });
    return { success: true };
  }
  return { read, apply, root: base };
}

const args = process.argv.slice(2);
function getArg(name) {
  const eq = args.find((a) => a.startsWith(`--${name}=`));
  if (eq) return eq.slice(name.length + 3);
  const idx = args.indexOf(`--${name}`);
  if (idx >= 0 && idx + 1 < args.length) return args[idx + 1];
  return "";
}

const DEFAULT_RELAY = "__DEFAULT_RELAY__";
const RELAY_URL = (getArg("relay") || process.env.SYNC_RELAY || DEFAULT_RELAY).trim();
const PORT = Number(getArg("port") || args.find((a) => /^\d+$/.test(a)) || process.env.SYNC_PORT || 30120);
const LAN_ONLY = args.includes("--lan-only");
const ROOT = path.resolve(getArg("dir") || process.cwd());
const syncReview = makeSyncReview(fs, path, crypto, ROOT);
const CONFIG_FILE = path.join(os.homedir(), ".3012-sync.json");
const CLIENT_ID = "pc-" + crypto.randomBytes(6).toString("hex");
const IGNORED = new Set([".git", "node_modules", ".next", "dist", "build", ".DS_Store", "__pycache__", ".venv", ".build"]);
const MAX_WS_MESSAGE = 16 * 1024 * 1024;
const MAX_WS_HEADER_BYTES = 16384;
const WS_GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11";
const MAX_LAN_CLIENTS = 8;
const MAX_PIN_FAILURES = 5;
const IP_AUTH_WINDOW_MS = 60000;
const IP_AUTH_MAX_FAILS = 5;
const IP_AUTH_BLOCK_MS = 60000;

function constantTimeTokenMatch(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || !a || !b) return false;
  const ha = crypto.createHash("sha256").update(a, "utf8").digest();
  const hb = crypto.createHash("sha256").update(b, "utf8").digest();
  return crypto.timingSafeEqual(ha, hb);
}

function decodeCappedUtf8(chunks, truncated) {
  let buf = chunks.length > 0 ? Buffer.concat(chunks) : Buffer.alloc(0);
  if (truncated && buf.length > 0) {
    let trim = 0;
    const maxBack = Math.min(3, buf.length);
    for (let k = 1; k <= maxBack; k++) {
      const b = buf[buf.length - k];
      if ((b & 0x80) === 0) break;
      if ((b & 0xC0) === 0xC0) {
        const expected = (b & 0xE0) === 0xC0 ? 2 : (b & 0xF0) === 0xE0 ? 3 : (b & 0xF8) === 0xF0 ? 4 : 0;
        if (expected > 0 && k < expected) trim = k;
        break;
      }
    }
    if (trim > 0) buf = buf.subarray(0, buf.length - trim);
  }
  return buf.toString("utf8");
}

function loadStoredKey() {
  try {
    const raw = fs.readFileSync(CONFIG_FILE, "utf8");
    const j = JSON.parse(raw);
    return typeof j.permanentKey === "string" ? j.permanentKey.trim() : "";
  } catch {
    return "";
  }
}

function saveStoredKey(k) {
  try {
    fs.writeFileSync(CONFIG_FILE, JSON.stringify({ permanentKey: k, updatedAt: new Date().toISOString() }, null, 2), { encoding: "utf8", mode: 0o600 });
  } catch {}
}

function randomPermanentKey() {
  return "k3012_" + crypto.randomBytes(12).toString("base64url");
}

function randomPin6() {
  return String(crypto.randomInt(100000, 1000000));
}

let PERMANENT_KEY = (getArg("key") || getArg("token") || process.env.SYNC_KEY || process.env.SYNC_TOKEN || "").trim();
let QUICK_PIN = (getArg("pin") || "").trim();
if (!PERMANENT_KEY && !QUICK_PIN) {
  PERMANENT_KEY = loadStoredKey();
  if (!PERMANENT_KEY) {
    PERMANENT_KEY = randomPermanentKey();
    saveStoredKey(PERMANENT_KEY);
    QUICK_PIN = randomPin6();
  }
} else if (PERMANENT_KEY) {
  saveStoredKey(PERMANENT_KEY);
} else if (QUICK_PIN) {
  PERMANENT_KEY = loadStoredKey() || randomPermanentKey();
  saveStoredKey(PERMANENT_KEY);
}

function deriveRoomID(secret) {
  return crypto.createHash("sha256").update("3012-room-v1:" + String(secret || "").trim(), "utf8").digest("hex");
}

function deriveAESKey(secret) {
  return crypto.createHash("sha256").update("3012-e2ee-v1:" + String(secret || "").trim(), "utf8").digest();
}

function encryptE2EE(obj, key32) {
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv("aes-256-gcm", key32, iv);
  const pt = Buffer.from(JSON.stringify(obj), "utf8");
  const ct = Buffer.concat([cipher.update(pt), cipher.final()]);
  const tag = cipher.getAuthTag();
  return Buffer.concat([iv, ct, tag]).toString("base64");
}

function decryptE2EE(b64, key32) {
  const buf = Buffer.from(String(b64 || ""), "base64");
  if (buf.length < 28) return null;
  const iv = buf.subarray(0, 12);
  const tag = buf.subarray(buf.length - 16);
  const ct = buf.subarray(12, buf.length - 16);
  const decipher = crypto.createDecipheriv("aes-256-gcm", key32, iv);
  decipher.setAuthTag(tag);
  const pt = Buffer.concat([decipher.update(ct), decipher.final()]);
  return JSON.parse(pt.toString("utf8"));
}

function getLanIP() {
  const nets = os.networkInterfaces();
  for (const list of Object.values(nets)) {
    for (const info of list || []) {
      if (info.family === "IPv4" && !info.internal) return info.address;
    }
  }
  return "127.0.0.1";
}

function safeResolve(relPath) {
  if (typeof relPath !== "string" || relPath.includes("\0")) return null;
  const clean = relPath.replace(/\\/g, "/").replace(/^\/+/, "");
  if (!clean) return null;
  const parts = clean.split("/");
  if (parts.some((s) => {
    if (!s || s === "." || s === ".." || s.includes(":")) return true;
    const norm = s.toLowerCase().replace(/[. ]+$/, "");
    return !norm || norm === ".git" || norm === ".3012" || norm === ".3012meta";
  })) {
    return null;
  }
  let realRoot;
  try {
    realRoot = fs.realpathSync(ROOT);
  } catch {
    return null;
  }
  const rootPrefix = realRoot.endsWith(path.sep) ? realRoot : realRoot + path.sep;
  const abs = path.resolve(realRoot, ...parts);
  const inside = process.platform === "win32"
    ? abs.toLowerCase().startsWith(rootPrefix.toLowerCase())
    : abs.startsWith(rootPrefix);
  if (!inside) return null;
  let current = realRoot;
  for (const part of parts) {
    current = path.join(current, part);
    try {
      if (fs.lstatSync(current).isSymbolicLink()) return null;
    } catch (err) {
      if (err && err.code !== "ENOENT") return null;
    }
  }
  return abs;
}

function isTextBuffer(buf) {
  const sample = buf.subarray(0, Math.min(buf.length, 4096));
  for (let i = 0; i < sample.length; i++) {
    if (sample[i] === 0) return false;
  }
  return true;
}

function collectSnapshot(dir = ROOT, base = "", out = {}) {
  let entries = [];
  try { entries = fs.readdirSync(dir, { withFileTypes: true }); } catch { return out; }
  for (const entry of entries) {
    if (IGNORED.has(entry.name) || entry.name.startsWith(".3012")) continue;
    if (entry.isSymbolicLink()) continue;
    const rel = base ? `${base}/${entry.name}` : entry.name;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      collectSnapshot(full, rel, out);
    } else if (entry.isFile()) {
      try {
        const st = fs.lstatSync(full);
        if (st.isSymbolicLink() || !st.isFile() || st.size > 512 * 1024) continue;
        const buf = fs.readFileSync(full);
        if (isTextBuffer(buf)) out[rel] = buf.toString("utf8");
      } catch {}
    }
  }
  return out;
}

const suppressedPaths = new Map();
function suppressEcho(rel) { suppressedPaths.set(rel, Date.now() + 900); }
function isSuppressed(rel) {
  const exp = suppressedPaths.get(rel);
  if (!exp) return false;
  if (Date.now() > exp) { suppressedPaths.delete(rel); return false; }
  return true;
}

function encodeWsFrame(opcode, payloadBuf, masked) {
  const len = payloadBuf.length;
  const maskBit = masked ? 0x80 : 0x00;
  let header;
  if (len < 126) {
    header = Buffer.from([0x80 | opcode, maskBit | len]);
  } else if (len < 65536) {
    header = Buffer.alloc(4);
    header[0] = 0x80 | opcode; header[1] = maskBit | 126; header.writeUInt16BE(len, 2);
  } else {
    header = Buffer.alloc(10);
    header[0] = 0x80 | opcode; header[1] = maskBit | 127; header.writeBigUInt64BE(BigInt(len), 2);
  }
  if (!masked) return Buffer.concat([header, payloadBuf]);
  const mask = crypto.randomBytes(4);
  const body = Buffer.allocUnsafe(len);
  for (let i = 0; i < len; i++) body[i] = payloadBuf[i] ^ mask[i & 3];
  return Buffer.concat([header, mask, body]);
}

function attachWsDecoder(socket, onMessage, onClose, isClient = false, requireMasked = false) {
  let buf = Buffer.alloc(0);
  let collecting = false;
  let frags = [];
  let fragLen = 0;
  let ended = false;

  function fireClose() {
    if (ended) return;
    ended = true;
    onClose();
  }

  function dispatchMessage(data) {
    try {
      Promise.resolve(onMessage(data)).catch(() => {});
    } catch {}
  }

  socket.on("data", (chunk) => {
    buf = Buffer.concat([buf, chunk]);
    while (buf.length >= 2) {
      const b1 = buf[0], b2 = buf[1];
      const fin = (b1 & 0x80) !== 0;
      const opcode = b1 & 0x0f;
      const masked = (b2 & 0x80) !== 0;
      if (requireMasked && !masked) {
        try { socket.write(encodeWsFrame(0x8, Buffer.from([0x03, 0xea]), isClient)); } catch {}
        try { socket.destroy(); } catch {}
        fireClose();
        return;
      }
      let payloadLen = b2 & 0x7f;
      let offset = 2;
      if (payloadLen === 126) {
        if (buf.length < 4) return;
        payloadLen = buf.readUInt16BE(2); offset = 4;
      } else if (payloadLen === 127) {
        if (buf.length < 10) return;
        payloadLen = Number(buf.readBigUInt64BE(2)); offset = 10;
      }
      if (payloadLen > MAX_WS_MESSAGE) { socket.destroy(); fireClose(); return; }
      const maskSize = masked ? 4 : 0;
      if (buf.length < offset + maskSize + payloadLen) return;
      const mask = masked ? buf.subarray(offset, offset + 4) : null;
      let payload = buf.subarray(offset + maskSize, offset + maskSize + payloadLen);
      buf = buf.subarray(offset + maskSize + payloadLen);
      if (mask) {
        const dec = Buffer.allocUnsafe(payload.length);
        for (let i = 0; i < payload.length; i++) dec[i] = payload[i] ^ mask[i & 3];
        payload = dec;
      }
      if (opcode === 0x8) { try { socket.destroy(); } catch {} fireClose(); return; }
      if (opcode === 0x9) {
        try { socket.write(encodeWsFrame(0x0a, payload.subarray(0, 125), isClient)); } catch {}
        continue;
      }
      if (opcode === 0xA) continue;
      if (opcode === 0x1 || opcode === 0x2) {
        frags = [payload];
        fragLen = payload.length;
        collecting = !fin;
        if (fin) dispatchMessage(Buffer.concat(frags));
      } else if (opcode === 0x0 && collecting) {
        fragLen += payload.length;
        if (fragLen > MAX_WS_MESSAGE) { socket.destroy(); fireClose(); return; }
        frags.push(payload);
        if (fin) { collecting = false; dispatchMessage(Buffer.concat(frags)); }
      }
    }
  });
  socket.on("end", () => { try { socket.destroy(); } catch {} });
  socket.on("close", fireClose);
  socket.on("error", fireClose);
}

const lanClients = new Set();
let pinFailedAttempts = 0;
const lanAuthFailures = new Map();
let relayConns = [];

function invalidateQuickPin(reason = "") {
  QUICK_PIN = "";
  pinFailedAttempts = 0;
  for (const rc of relayConns) {
    if (rc.isPinRoom) rc.close();
  }
  if (reason) console.warn(reason);
}

function isIpAuthThrottled(ip) {
  const now = Date.now();
  const rec = lanAuthFailures.get(ip);
  if (!rec) return false;
  if (rec.blockedUntil > now) return true;
  if (now - rec.firstAt > IP_AUTH_WINDOW_MS) lanAuthFailures.delete(ip);
  return false;
}

function recordLanAuthFailure(ip) {
  const now = Date.now();
  let rec = lanAuthFailures.get(ip);
  if (!rec || now - rec.firstAt > IP_AUTH_WINDOW_MS) {
    rec = { count: 0, firstAt: now, blockedUntil: 0 };
  }
  rec.count += 1;
  if (rec.count >= IP_AUTH_MAX_FAILS) {
    rec.blockedUntil = now + IP_AUTH_BLOCK_MS;
  }
  lanAuthFailures.set(ip, rec);
  if (lanAuthFailures.size > 256) {
    for (const [k, v] of lanAuthFailures) {
      if (v.blockedUntil <= now && now - v.firstAt > IP_AUTH_WINDOW_MS) lanAuthFailures.delete(k);
    }
  }
  if (QUICK_PIN) {
    pinFailedAttempts += 1;
    if (pinFailedAttempts >= MAX_PIN_FAILURES) {
      invalidateQuickPin("[3012] Da vo hieu hoa ma PIN 6 so sau 5 lan xac thuc that bai.");
    }
  }
}

function handleProtocolMessage(msg, replyFn, broadcastFn) {
  if (!msg || typeof msg !== "object") return;
  if (msg.type === "hello") {
    replyFn({
      type: "welcome",
      reviewProtocol: 1,
      reviewPeerID: CLIENT_ID,
      projectName: path.basename(ROOT),
      rootDir: syncReview.root,
      lanUrl: `ws://${getLanIP()}:${PORT}`,
      lanToken: PERMANENT_KEY
    });
  } else if (msg.type === "ping") {
    replyFn({ type: "pong", ts: msg.ts });
  } else if (msg.type === "request_snapshot") {
    replyFn({ type: "snapshot", files: collectSnapshot() });
  } else if (msg.type === "review_read" || msg.type === "review_apply") {
    try {
      if (msg.peerID !== CLIENT_ID) throw new Error("PC instance changed; reconnect and preview again");
      if (msg.type === "review_read") {
        replyFn({ type: "review_state", id: msg.id, peerID: CLIENT_ID, root: syncReview.root, entries: syncReview.read(msg.paths) });
      } else {
        for (const rel of [msg.change?.path, msg.change?.oldPath].filter(Boolean)) suppressEcho(rel);
        replyFn({ type: "review_result", id: msg.id, peerID: CLIENT_ID, root: syncReview.root, ...syncReview.apply(msg) });
      }
    } catch (error) {
      replyFn({ type: msg.type === "review_read" ? "review_state" : "review_result", id: msg.id, success: false, error: String(error.message || error) });
    }
  } else if (msg.type === "push_snapshot" && msg.files && typeof msg.files === "object") {
    for (const [rel, body] of Object.entries(msg.files)) {
      const abs = safeResolve(rel);
      if (!abs || typeof body !== "string") continue;
      suppressEcho(rel);
      try {
        fs.mkdirSync(path.dirname(abs), { recursive: true });
        fs.writeFileSync(abs, body, "utf8");
      } catch (err) {
        console.warn("[3012] push_snapshot write failed:", rel, err && err.message ? err.message : err);
      }
    }
  } else if (msg.type === "upsert" && typeof msg.path === "string" && typeof msg.content === "string") {
    const abs = safeResolve(msg.path);
    if (abs) {
      suppressEcho(msg.path);
      try {
        fs.mkdirSync(path.dirname(abs), { recursive: true });
        fs.writeFileSync(abs, msg.content, "utf8");
        broadcastFn(msg);
        console.log("[<- Mobile]", msg.path);
      } catch (err) {
        console.warn("[3012] upsert failed:", msg.path, err && err.message ? err.message : err);
      }
    }
  } else if (msg.type === "delete" && typeof msg.path === "string") {
    const abs = safeResolve(msg.path);
    if (abs) {
      try {
        if (fs.existsSync(abs)) {
          suppressEcho(msg.path);
          fs.rmSync(abs, { recursive: true, force: true });
          broadcastFn(msg);
          console.log("[<- Mobile DELETE]", msg.path);
        }
      } catch (err) {
        console.warn("[3012] delete failed:", msg.path, err && err.message ? err.message : err);
      }
    }
  } else if (msg.type === "rename" && msg.oldPath && msg.path) {
    const src = safeResolve(msg.oldPath);
    const dst = safeResolve(msg.path);
    if (src && dst) {
      try {
        if (fs.existsSync(src)) {
          suppressEcho(msg.oldPath);
          suppressEcho(msg.path);
          fs.mkdirSync(path.dirname(dst), { recursive: true });
          fs.renameSync(src, dst);
          broadcastFn(msg);
        }
      } catch (err) {
        console.warn("[3012] rename failed:", msg.oldPath, "->", msg.path, err && err.message ? err.message : err);
      }
    }
  } else if (msg.type === "mkdir" && msg.path) {
    const abs = safeResolve(msg.path);
    if (abs) {
      try {
        fs.mkdirSync(abs, { recursive: true });
        broadcastFn(msg);
      } catch (err) {
        console.warn("[3012] mkdir failed:", msg.path, err && err.message ? err.message : err);
      }
    }
  } else if (msg.type === "exec_cmd" && msg.command) {
    const isPosix = process.platform !== "win32";
    let child;
    try {
      child = spawn(msg.command, { cwd: ROOT, shell: true, detached: isPosix });
    } catch (err) {
      replyFn({ type: "cmd_result", id: msg.id || "", exitCode: -1, stdout: "", stderr: String(err && err.message ? err.message : err) });
      return;
    }
    const outChunks = [];
    const errChunks = [];
    let outBytes = 0;
    let errBytes = 0;
    let outCapped = false;
    let errCapped = false;
    let replied = false;
    const MAX_OUT = 1024 * 1024;
    const appendCapped = (chunks, chunk, curBytes) => {
      const buf = Buffer.isBuffer(chunk) ? chunk : Buffer.from(String(chunk), "utf8");
      const remaining = MAX_OUT - curBytes;
      if (remaining <= 0) return { bytes: curBytes, capped: true };
      if (buf.length <= remaining) {
        chunks.push(buf);
        return { bytes: curBytes + buf.length, capped: false };
      }
      chunks.push(Buffer.from(buf.subarray(0, remaining)));
      return { bytes: MAX_OUT, capped: true };
    };
    const killProcessTree = () => {
      const pid = child.pid;
      if (!pid) {
        try { child.kill("SIGTERM"); } catch {}
        return;
      }
      if (isPosix) {
        try { process.kill(-pid, "SIGTERM"); } catch { try { child.kill("SIGTERM"); } catch {} }
        const forceKill = setTimeout(() => {
          try { process.kill(-pid, "SIGKILL"); } catch { try { child.kill("SIGKILL"); } catch {} }
        }, 1500);
        if (forceKill && typeof forceKill.unref === "function") forceKill.unref();
      } else {
        try {
          const killer = spawn("taskkill", ["/pid", String(pid), "/t", "/f"], { stdio: "ignore", windowsHide: true });
          killer.on("error", () => { try { child.kill(); } catch {} });
          if (typeof killer.unref === "function") killer.unref();
        } catch {
          try { child.kill(); } catch {}
        }
      }
    };
    let timer = null;
    const finish = (exitCode, extraErr = "") => {
      if (replied) return;
      replied = true;
      if (timer) {
        clearTimeout(timer);
        timer = null;
      }
      const stdout = decodeCappedUtf8(outChunks, outCapped);
      const stderr = decodeCappedUtf8(errChunks, errCapped);
      const errOut = extraErr ? (stderr ? `${stderr}\n${extraErr}` : extraErr) : stderr;
      replyFn({ type: "cmd_result", id: msg.id || "", exitCode, stdout, stderr: errOut });
    };
    timer = setTimeout(() => {
      killProcessTree();
      finish(124, "Command timed out after 30s");
    }, 30000);
    if (child.stdout) {
      child.stdout.on("data", (d) => {
        if (replied) return;
        if (outBytes < MAX_OUT) {
          const r = appendCapped(outChunks, d, outBytes);
          outBytes = r.bytes;
          if (r.capped) outCapped = true;
        } else {
          outCapped = true;
        }
      });
    }
    if (child.stderr) {
      child.stderr.on("data", (d) => {
        if (replied) return;
        if (errBytes < MAX_OUT) {
          const r = appendCapped(errChunks, d, errBytes);
          errBytes = r.bytes;
          if (r.capped) errCapped = true;
        } else {
          errCapped = true;
        }
      });
    }
    child.on("error", (err) => {
      finish(-1, String(err && err.message ? err.message : err));
    });
    child.on("close", (code) => {
      finish(code ?? 0);
    });
  }
}

function broadcastEverywhere(obj, exceptLan = null) {
  const lanFrame = encodeWsFrame(0x1, Buffer.from(JSON.stringify(obj), "utf8"), false);
  for (const c of lanClients) {
    if (c !== exceptLan && c.authenticated && !c.socket.destroyed) {
      try { c.socket.write(lanFrame); } catch {}
    }
  }
  for (const rc of relayConns) {
    if (rc.ready && !rc.socket.destroyed) {
      rc.sendApp(obj);
    }
  }
}

// Local Wi-Fi LAN Server (30120)
const lanServer = http.createServer((_req, res) => {
  res.writeHead(200, { "Content-Type": "text/plain; charset=utf-8" });
  res.end(`3012 PC Sync Companion running in ${ROOT}\n`);
});

lanServer.on("upgrade", (req, socket) => {
  const remoteIp = String(socket.remoteAddress || "unknown");
  if (lanClients.size >= MAX_LAN_CLIENTS) {
    try { socket.write("HTTP/1.1 503 Service Unavailable\r\nConnection: close\r\n\r\n"); } catch {}
    socket.destroy();
    return;
  }
  if (isIpAuthThrottled(remoteIp)) {
    try { socket.write("HTTP/1.1 429 Too Many Requests\r\nConnection: close\r\n\r\n"); } catch {}
    socket.destroy();
    return;
  }
  const key = req.headers["sec-websocket-key"];
  if (!key) { socket.destroy(); return; }
  const accept = crypto.createHash("sha1").update(key + WS_GUID).digest("base64");
  socket.write([
    "HTTP/1.1 101 Switching Protocols",
    "Upgrade: websocket",
    "Connection: Upgrade",
    `Sec-WebSocket-Accept: ${accept}`,
    "\r\n"
  ].join("\r\n"));

  const client = { socket, authenticated: false, authTimer: null };
  lanClients.add(client);
  const clearAuthTimer = () => {
    if (client.authTimer) {
      clearTimeout(client.authTimer);
      client.authTimer = null;
    }
  };
  client.authTimer = setTimeout(() => {
    client.authTimer = null;
    if (!client.authenticated) {
      try { socket.destroy(); } catch {}
    }
  }, 10000);
  const replyFn = (o, cb) => {
    if (!socket.destroyed) socket.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(o), "utf8"), false), cb);
    else if (cb) cb();
  };
  const rejectAndClose = (message) => {
    clearAuthTimer();
    const killTimer = setTimeout(() => { try { socket.destroy(); } catch {} }, 250);
    replyFn({ type: "error", message }, () => {
      clearTimeout(killTimer);
      try { socket.destroy(); } catch {}
    });
  };

  attachWsDecoder(socket, (rawBuf) => {
    let msg;
    try { msg = JSON.parse(rawBuf.toString("utf8")); } catch { return; }
    if (!client.authenticated) {
      if (isIpAuthThrottled(remoteIp)) {
        rejectAndClose("Qua nhieu lan thu sai, vui long doi");
        return;
      }
      if (!msg || typeof msg !== "object") {
        recordLanAuthFailure(remoteIp);
        rejectAndClose("Sai Khoa Dong Bo");
        return;
      }
      const matchedPerm = constantTimeTokenMatch(msg.token, PERMANENT_KEY);
      const matchedPinRaw = Boolean(QUICK_PIN) && constantTimeTokenMatch(msg.token, QUICK_PIN);
      const matchedPin = !matchedPerm && matchedPinRaw;
      if (msg.type === "hello" && (matchedPerm || matchedPin)) {
        client.authenticated = true;
        clearAuthTimer();
        lanAuthFailures.delete(remoteIp);
        replyFn({
          type: "welcome",
          reviewProtocol: 1,
          reviewPeerID: CLIENT_ID,
          projectName: path.basename(ROOT),
          rootDir: syncReview.root,
          lanUrl: `ws://${getLanIP()}:${PORT}`,
          lanToken: PERMANENT_KEY,
          issuedPermanentKey: matchedPin ? PERMANENT_KEY : undefined
        });
        if (matchedPin) invalidateQuickPin();
      } else {
        recordLanAuthFailure(remoteIp);
        rejectAndClose("Sai Khoa Dong Bo");
      }
      return;
    }
    handleProtocolMessage(msg, replyFn, (o) => broadcastEverywhere(o, client));
  }, () => {
    clearAuthTimer();
    lanClients.delete(client);
  }, false, true);
});

// Outbound Relay Connector (Zero-Knowledge AES-256-GCM via build.kaydus.xyz)
function connectRelayRoom(secret, isPinRoom = false) {
  if (LAN_ONLY || !RELAY_URL) return null;
  const u = new URL(RELAY_URL);
  const isTLS = u.protocol === "wss:" || u.protocol === "https:";
  const port = Number(u.port || (isTLS ? 443 : 80));
  const wsPath = !u.pathname || u.pathname === "/" ? "/v1/sync" : u.pathname;
  const pathWithQuery = wsPath + (u.search || "");
  const room = deriveRoomID(secret);
  const aesKey = deriveAESKey(secret);
  const rc = { socket: null, ready: false, closed: false, isPinRoom: Boolean(isPinRoom), sendApp: () => {}, close: () => { rc.closed = true; rc.ready = false; try { rc.socket && rc.socket.destroy(); } catch {} } };

  function connectOnce() {
    if (rc.closed) return;
    const sock = isTLS
      ? tls.connect({ host: u.hostname, port, servername: u.hostname })
      : net.connect({ host: u.hostname, port });
    rc.socket = sock;
    rc.ready = false;

    const wsKey = crypto.randomBytes(16).toString("base64");
    const expectedAccept = crypto.createHash("sha1").update(wsKey + WS_GUID).digest("base64");
    let upgraded = false;
    let headerBuf = Buffer.alloc(0);

    function sendRawJSON(obj) {
      if (sock.destroyed) return;
      sock.write(encodeWsFrame(0x1, Buffer.from(JSON.stringify(obj), "utf8"), true));
    }
    rc.sendApp = (obj) => {
      sendRawJSON({ type: "relay_packet", p: encryptE2EE(obj, aesKey) });
    };

    const pingInterval = setInterval(() => {
      if (!sock.destroyed && upgraded) {
        try { sock.write(encodeWsFrame(0x9, Buffer.from("3012"), true)); } catch {}
      }
    }, 25000);

    sock.on("connect", () => {
      const req = [
        `GET ${pathWithQuery} HTTP/1.1`,
        `Host: ${u.host}`,
        "Upgrade: websocket",
        "Connection: Upgrade",
        `Sec-WebSocket-Key: ${wsKey}`,
        "Sec-WebSocket-Version: 13",
        "User-Agent: 3012-Sync-Companion/5.13",
        "\r\n"
      ].join("\r\n");
      sock.write(req);
    });

    function onRelayData(chunk) {
      if (upgraded) return;
      headerBuf = Buffer.concat([headerBuf, chunk]);
      const idx = headerBuf.indexOf("\r\n\r\n");
      if (idx < 0) {
        if (headerBuf.length > MAX_WS_HEADER_BYTES) {
          sock.removeListener("data", onRelayData);
          sock.destroy();
        }
        return;
      }
      if (idx > MAX_WS_HEADER_BYTES) {
        sock.removeListener("data", onRelayData);
        sock.destroy();
        return;
      }
      const head = headerBuf.subarray(0, idx).toString("latin1");
      const leftover = headerBuf.subarray(idx + 4);
      sock.removeListener("data", onRelayData);
      if (!/^HTTP\/1\.[01]\s+101\b/i.test(head)) {
        sock.destroy();
        return;
      }
      const acceptLines = head.split("\r\n").slice(1).filter((l) => /^sec-websocket-accept\s*:/i.test(l));
      const receivedAccept = acceptLines.length === 1 ? acceptLines[0].slice(acceptLines[0].indexOf(":") + 1).trim() : "";
      if (receivedAccept !== expectedAccept) {
        sock.destroy();
        return;
      }
      upgraded = true;
      rc.ready = true;
      sendRawJSON({ type: "relay_join", room, role: "pc", clientId: CLIENT_ID });

      attachWsDecoder(sock, (buf) => {
        let env;
        try { env = JSON.parse(buf.toString("utf8")); } catch { return; }
        if (!env || typeof env !== "object") return;
        if (env.type === "relay_packet" && typeof env.p === "string") {
          let msg = null;
          try { msg = decryptE2EE(env.p, aesKey); } catch { return; }
          if (!msg || typeof msg !== "object") return;
          if (msg.type === "hello") {
            rc.sendApp({
              type: "welcome",
              reviewProtocol: 1,
              reviewPeerID: CLIENT_ID,
              projectName: path.basename(ROOT),
              rootDir: syncReview.root,
              lanUrl: `ws://${getLanIP()}:${PORT}`,
              lanToken: PERMANENT_KEY,
              issuedPermanentKey: isPinRoom ? PERMANENT_KEY : undefined
            });
            console.log("[3012 Relay] Dien thoai da ghep noi E2EE thanh cong!");
            if (isPinRoom) {
              QUICK_PIN = "";
              setTimeout(() => rc.close(), 1500);
            }
            return;
          }
          handleProtocolMessage(msg, rc.sendApp, (o) => broadcastEverywhere(o));
        } else if (env.type === "relay_peer_joined") {
          console.log(`[3012 Relay] Thiet bi '${env.role || "mobile"}' da vao phong dong bo.`);
        }
      }, () => {
        clearInterval(pingInterval);
        rc.ready = false;
      }, true);
      if (leftover.length > 0) sock.emit("data", leftover);
    }

    sock.on("data", onRelayData);
    sock.on("close", () => {
      clearInterval(pingInterval);
      rc.ready = false;
      if (!rc.closed) setTimeout(connectOnce, 3500);
    });
    sock.on("error", () => {});
  }

  connectOnce();
  return rc;
}

try {
  const watcher = fs.watch(ROOT, { recursive: true }, (_event, filename) => {
    if (!filename) return;
    const rel = String(filename).split(path.sep).join("/");
    if (rel.split("/").some((p) => IGNORED.has(p) || p.startsWith(".3012"))) return;
    if (isSuppressed(rel)) return;
    const abs = safeResolve(rel);
    if (!abs) return;
    setTimeout(() => {
      try {
        if (!fs.existsSync(abs)) {
          broadcastEverywhere({ type: "delete", path: rel, isDir: false });
        } else {
          const st = fs.lstatSync(abs);
          if (!st.isSymbolicLink() && st.isFile() && st.size <= 512 * 1024) {
            const buf = fs.readFileSync(abs);
            if (isTextBuffer(buf)) broadcastEverywhere({ type: "upsert", path: rel, content: buf.toString("utf8") });
          }
        }
      } catch {}
    }, 90);
  });
  if (watcher && typeof watcher.on === "function") {
    watcher.on("error", (err) => {
      console.warn("[3012] Recursive fs.watch error:", err && err.message ? err.message : err);
    });
  }
} catch (err) {
  console.warn("[3012] Recursive fs.watch khong kha dung:", err.message);
}

lanServer.listen(PORT, "0.0.0.0", () => {
  const lanUrl = `ws://${getLanIP()}:${PORT}`;
  console.log("\n====================================================");
  console.log("  3012 PC SYNC v5.1 (E2EE AES-256-GCM + 4G/Wi-Fi)  ");
  console.log("====================================================");
  console.log("Project      :", ROOT);
  console.log("Relay Server :", RELAY_URL);
  console.log("Wi-Fi LAN    :", lanUrl);
  if (QUICK_PIN) console.log("PIN 6 So     :", QUICK_PIN);
  console.log("Khoa Vinh Vien:", PERMANENT_KEY);
  console.log("====================================================\n");

  const r1 = connectRelayRoom(PERMANENT_KEY, false);
  if (r1) relayConns.push(r1);
  if (QUICK_PIN && QUICK_PIN !== PERMANENT_KEY) {
    const rPin = connectRelayRoom(QUICK_PIN, true);
    if (rPin) relayConns.push(rPin);
    setTimeout(() => {
      QUICK_PIN = "";
      if (rPin) rPin.close();
    }, 180000);
  }
});
"""


# --------------------------------------------------------------------------- HTTP & WebSocket API


def disk_usage_percent() -> int:
    usage = shutil.disk_usage(CFG["data_dir"])
    return int(usage.used * 100 / usage.total)


class Handler(BaseHTTPRequestHandler):
    server_version = "3012-build/" + VERSION
    sys_version = ""
    protocol_version = "HTTP/1.1"
    timeout = 65

    def log_message(self, fmt, *args):  # quiet: no IPs or payloads in logs
        pass

    def client_ip(self) -> str:
        if CFG["trust_cf_header"]:
            cf = self.headers.get("CF-Connecting-IP", "").strip()
            if cf:
                return cf
        return self.client_address[0]

    def send_json(self, status: int, body: dict) -> None:
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        if self.close_connection:
            self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)

    def send_text(self, status: int, body: str, content_type: str) -> None:
        data = body.encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def error(self, status: int, code: str, message: str) -> None:
        self.send_json(status, {"error": code, "message": message})

    def find_job(self, job_id: str):
        if not JOB_ID_RE.match(job_id):
            return None
        return QUEUE.jobs.get(job_id)

    def job_view(self, job: Job, since: int):
        text, next_offset = job.log_since(since)
        return {
            "id": job.id,
            "state": job.state,
            "priorityBuild": job.priority,
            "position": QUEUE.position(job) if job.state == "queued" else 0,
            "log": text,
            "logOffset": next_offset,
            "logTruncated": job.log_truncated,
            "exitCode": job.exit_code,
            "error": job.error,
            "files": job.files,
            "elapsed": 0.0 if not job.started else round(max(0.0, (job.finished or time.time()) - job.started), 1),
        }

    def handle_sync_websocket(self) -> None:
        upgrade = self.headers.get("Upgrade", "").lower()
        ws_key = self.headers.get("Sec-WebSocket-Key", "").strip()
        if "websocket" not in upgrade or not ws_key:
            self.close_connection = True
            return self.error(426, "upgrade_required", "Yêu cầu nâng cấp WebSocket cho /v1/sync.")

        ip = self.client_ip()
        if not SYNC_HUB.reserve_connection(ip):
            self.close_connection = True
            return self.error(429, "too_many_connections", "Quá nhiều kết nối đồng bộ đang hoạt động.")

        # Perform blocking WebSocket relay loop inside this handler thread until closed.
        client = None
        slot_owned_by_handler = True
        try:
            accept = base64.b64encode(hashlib.sha1((ws_key + WS_GUID).encode("utf-8")).digest()).decode("ascii")
            self.close_connection = True
            self.send_response(101, "Switching Protocols")
            self.send_header("Upgrade", "websocket")
            self.send_header("Connection", "Upgrade")
            self.send_header("Sec-WebSocket-Accept", accept)
            self.end_headers()
            self.wfile.flush()

            self.connection.settimeout(12.0)
            tmp_client = SyncClient(self, ip, "pending", "unknown", "")
            first = _ws_read_message(self, tmp_client)
            if first is None:
                return
            _, raw_bytes = first
            try:
                hello = json.loads(raw_bytes.decode("utf-8"))
            except (UnicodeDecodeError, json.JSONDecodeError):
                _ws_send_frame(tmp_client, 0x8, struct.pack("!H", 1003))
                return

            if not isinstance(hello, dict) or hello.get("type") != "relay_join":
                _ws_send_json(tmp_client, {"type": "relay_error", "message": "First message must be relay_join"})
                _ws_send_frame(tmp_client, 0x8, struct.pack("!H", 1002))
                return

            room = str(hello.get("room", "")).strip().lower()
            if not ROOM_RE.match(room):
                raw_key = str(hello.get("key", "")).strip()
                if len(raw_key) >= 4:
                    room = hashlib.sha256(("3012-room-v1:" + raw_key).encode("utf-8")).hexdigest()
                else:
                    _ws_send_json(tmp_client, {"type": "relay_error", "message": "Invalid room hash"})
                    _ws_send_frame(tmp_client, 0x8, struct.pack("!H", 1008))
                    return

            role = str(hello.get("role", "mobile")).strip().lower()
            if role not in ("pc", "mobile", "viewer"):
                role = "mobile"
            cid = str(hello.get("clientId", "")).strip()
            if not CLIENT_ID_RE.match(cid):
                cid = uuid.uuid4().hex[:12]

            candidate = SyncClient(self, ip, cid, role, room)
            existing = SYNC_HUB.join(candidate, reserved=True)
            if existing is None:
                _ws_send_json(tmp_client, {"type": "relay_error", "message": "Sync room full"})
                _ws_send_frame(tmp_client, 0x8, struct.pack("!H", 1013))
                return
            client = candidate
            slot_owned_by_handler = False

            self.connection.settimeout(75.0)
            _ws_send_json(
                client,
                {
                    "type": "relay_joined",
                    "clientId": client.client_id,
                    "peers": [{"clientId": p.client_id, "role": p.role} for p in existing],
                },
            )
            for peer in existing:
                _ws_send_json(peer, {"type": "relay_peer_joined", "clientId": client.client_id, "role": client.role})

            while not client.closed:
                frame = _ws_read_message(self, client)
                if frame is None:
                    break
                _, msg_bytes = frame
                try:
                    pkt = json.loads(msg_bytes.decode("utf-8"))
                except (UnicodeDecodeError, json.JSONDecodeError):
                    continue
                if not isinstance(pkt, dict):
                    continue
                ptype = pkt.get("type")
                if ptype == "relay_ping":
                    _ws_send_json(client, {"type": "relay_pong", "ts": pkt.get("ts", 0)})
                elif ptype == "relay_packet":
                    encrypted = pkt.get("p")
                    if not isinstance(encrypted, str) or not encrypted:
                        continue
                    forward = {"type": "relay_packet", "from": client.client_id, "role": client.role, "p": encrypted}
                    for peer in SYNC_HUB.peers_for(client):
                        _ws_send_json(peer, forward)
        except (EOFError, TimeoutError, socket.timeout, OSError):
            pass
        finally:
            if client is not None:
                remaining = SYNC_HUB.leave(client)
                for peer in remaining:
                    _ws_send_json(peer, {"type": "relay_peer_left", "clientId": client.client_id, "role": client.role})
            elif slot_owned_by_handler:
                SYNC_HUB.release_connection(ip)

    def do_GET(self):
        url = urlparse(self.path)
        parts = [p for p in url.path.split("/") if p]
        if parts == ["v1", "sync"]:
            return self.handle_sync_websocket()
        if parts == ["sync.mjs"]:
            env_host = os.environ.get("BUILD_PUBLIC_HOST", "").strip()
            if env_host:
                host = env_host
            else:
                host = (self.headers.get("X-Forwarded-Host") or self.headers.get("Host") or "").split(",")[0].strip()
            valid_host = False
            if host and PUBLIC_HOST_RE.match(host):
                host_only, _, port_str = host.partition(":")
                host_only_lower = host_only.lower()
                port_ok = (not port_str) or (1 <= int(port_str) <= 65535)
                if (
                    port_ok
                    and host_only_lower not in ("localhost", "127.0.0.1")
                    and not host_only_lower.startswith("127.")
                    and not host_only.startswith((".", "-"))
                    and not host_only.endswith((".", "-"))
                    and ".." not in host_only
                ):
                    valid_host = True
            relay_default = f"wss://{host}/v1/sync" if valid_host else "wss://build.kaydus.xyz/v1/sync"
            script = SYNC_MJS_TEMPLATE.replace('"__DEFAULT_RELAY__"', json.dumps(relay_default))
            return self.send_text(200, script, "text/javascript; charset=utf-8")

        sync_stats = SYNC_HUB.stats()
        build_stats = QUEUE.stats()
        if parts == []:
            if "text/html" in self.headers.get("Accept", "").lower():
                html_doc = f"""<!doctype html>
<html lang="vi">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1" />
<title>3012 Theos Build &amp; Sync Relay Server</title>
<style>
  body{{margin:0;background:#0A0D12;color:#F1F5F9;font-family:ui-monospace,SFMono-Regular,Menlo,monospace;display:grid;place-items:center;min-height:100vh;padding:24px}}
  .card{{max-width:560px;width:100%;background:#141A22;border:1px solid #263040;border-radius:12px;padding:24px;box-sizing:border-box}}
  .badge{{display:inline-block;padding:4px 10px;border-radius:6px;background:rgba(16,185,129,.16);color:#10B981;font-size:12px;font-weight:700;letter-spacing:.04em}}
  h1{{margin:14px 0 8px;font-size:20px}}
  p{{color:#94A3B8;font-size:13px;line-height:1.55}}
  .grid{{display:grid;grid-template-columns:repeat(4,1fr);gap:10px;margin:18px 0}}
  .stat{{background:#0D1117;border:1px solid #1E293B;border-radius:8px;padding:10px}}
  .stat b{{display:block;font-size:18px;color:#F8FAFC;margin-top:4px}}
  .stat span{{font-size:11px;color:#64748B;text-transform:uppercase}}
  code{{background:#0D1117;padding:2px 6px;border-radius:4px;color:#E2E8F0}}
</style>
</head>
<body>
  <div class="card">
    <span class="badge">3012 BUILD &amp; SYNC SERVER v{VERSION} — ONLINE</span>
    <h1>Theos Sandbox + Zero-Knowledge E2EE Sync</h1>
    <p>Máy chủ biên dịch <code>.deb</code> / <code>.dylib</code> cách ly bằng Docker và trạm tiếp vận WebSocket mã hóa đầu cuối <code>AES-256-GCM</code> cho <strong>3012</strong>.</p>
    <div class="grid">
      <div class="stat"><span>Đang build</span><b>{build_stats["running"]}/{build_stats["capacity"]}</b></div>
      <div class="stat"><span>Hàng đợi</span><b>{build_stats["queued"]}</b></div>
      <div class="stat"><span>Sync Rooms</span><b>{sync_stats["syncRooms"]}</b></div>
      <div class="stat"><span>Clients</span><b>{sync_stats["syncClients"]}</b></div>
    </div>
    <p>Endpoints: <code>/v1/health</code> • <code>POST /v1/builds/cas</code> • <code>POST /v1/builds</code> • <code>WS /v1/sync</code></p>
  </div>
</body>
</html>"""
                return self.send_text(200, html_doc, "text/html; charset=utf-8")
            body = {
                "ok": True,
                "version": VERSION,
                "syncRelay": True,
                "casDelta": True,
                **build_stats,
                **sync_stats,
                "limits": {
                    "maxUploadMB": CFG["max_upload"] // (1024 * 1024),
                    "maxProjectMB": CFG["max_project_mb"],
                    "casBatchMB": CFG["cas_batch_bytes"] // (1024 * 1024),
                    "timeoutSec": CFG["timeout"],
                    "perDeviceBurstMin": CFG["burst_device"],
                    "perDeviceHour": CFG["rate_device"],
                    "memoryPerBuild": CFG["memory"],
                    "cpusPerBuild": CFG["cpus"],
                    "makeJobs": CFG["make_jobs"],
                    "minFreeRAMMB": CFG["min_free_ram_mb"],
                    "casCacheMB": CFG["cas_max_bytes"] // (1024 * 1024),
                    "workspaceCacheMB": CFG["workspaces_max_bytes"] // (1024 * 1024),
                },
            }
            return self.send_json(200, body)
        if parts == ["v1", "health"]:
            body = {
                "ok": True,
                "version": VERSION,
                "syncRelay": True,
                "casDelta": True,
                **build_stats,
                **sync_stats,
                "limits": {
                    "maxUploadMB": CFG["max_upload"] // (1024 * 1024),
                    "maxProjectMB": CFG["max_project_mb"],
                    "casBatchMB": CFG["cas_batch_bytes"] // (1024 * 1024),
                    "timeoutSec": CFG["timeout"],
                    "perDeviceBurstMin": CFG["burst_device"],
                    "perDeviceHour": CFG["rate_device"],
                    "memoryPerBuild": CFG["memory"],
                    "cpusPerBuild": CFG["cpus"],
                    "makeJobs": CFG["make_jobs"],
                    "minFreeRAMMB": CFG["min_free_ram_mb"],
                    "casCacheMB": CFG["cas_max_bytes"] // (1024 * 1024),
                    "workspaceCacheMB": CFG["workspaces_max_bytes"] // (1024 * 1024),
                },
            }
            return self.send_json(200, body)
        if len(parts) == 3 and parts[:2] == ["v1", "builds"]:
            job = self.find_job(parts[2])
            if not job:
                return self.error(404, "not_found", "Không tìm thấy build (có thể đã hết hạn).")
            req_dev = self.headers.get("X-Device-ID", "").strip()
            if req_dev != job.device:
                return self.error(403, "forbidden", "Không có quyền xem build này.")
            since = 0
            try:
                since = int(parse_qs(url.query).get("since", ["0"])[0])
            except ValueError:
                pass
            return self.send_json(200, self.job_view(job, since))
        if len(parts) == 5 and parts[:2] == ["v1", "builds"] and parts[3] == "files":
            job = self.find_job(parts[2])
            name = parts[4]
            if not job:
                return self.error(404, "not_found", "Không tìm thấy file.")
            if self.headers.get("X-Device-ID", "").strip() != job.device:
                return self.error(403, "forbidden", "Không có quyền tải file này.")
            if not FILE_RE.match(name) or name not in {f["name"] for f in job.files}:
                return self.error(404, "not_found", "Không tìm thấy file.")
            path = os.path.join(artifact_dir(job.id), name)
            try:
                fh = open(path, "rb")
            except OSError:
                return self.error(410, "gone", "File đã hết hạn.")
            try:
                size = os.fstat(fh.fileno()).st_size
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(size))
                self.send_header("Content-Disposition", f'attachment; filename="{name}"')
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                shutil.copyfileobj(fh, self.wfile)
            except (BrokenPipeError, ConnectionResetError):
                self.close_connection = True
            except OSError:
                self.close_connection = True
            finally:
                fh.close()
            return None
        return self.error(404, "not_found", "Endpoint không tồn tại.")

    def read_limited_body(self, max_bytes: int):
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0:
            self.close_connection = True
            self.error(411, "length_required", "Thiếu Content-Length.")
            return None
        if length > max_bytes:
            self.close_connection = True
            self.error(413, "too_large", f"Payload vượt quá giới hạn {max(1, max_bytes // (1024 * 1024))} MB.")
            return None
        buf = bytearray()
        remaining = length
        while remaining > 0:
            chunk = self.rfile.read(min(65536, remaining))
            if not chunk:
                break
            buf.extend(chunk)
            remaining -= len(chunk)
        if remaining != 0:
            self.close_connection = True
            self.error(400, "bad_stream", "Dữ liệu tải lên bị ngắt quãng.")
            return None
        return bytes(buf)

    def _read_exact_from_payload(self, n: int, state: dict):
        if n < 0 or n > state["remaining"]:
            return None
        buf = bytearray()
        left = n
        while left > 0:
            chunk = self.rfile.read(min(65536, left))
            if not chunk:
                return None
            buf.extend(chunk)
            left -= len(chunk)
            state["remaining"] -= len(chunk)
        return bytes(buf)

    def handle_cas_check(self, device: str):
        raw = self.read_limited_body(2 * 1024 * 1024)
        if raw is None:
            return None
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return self.error(400, "bad_json", "JSON không hợp lệ.")
        hashes = payload.get("hashes") if isinstance(payload, dict) else None
        if not isinstance(hashes, list) or len(hashes) > 20000:
            return self.error(400, "bad_hashes", "Danh sách hashes không hợp lệ (tối đa 20000).")
        missing = CAS_STORE.missing_hashes(hashes)
        return self.send_json(
            200,
            {
                "ok": True,
                "missing": missing,
                "chunkMaxBytes": CAS_CHUNK_MAX,
                "batchMaxBytes": CFG["cas_batch_bytes"],
                "maxProjectMB": CFG["max_project_mb"],
            },
        )

    def handle_cas_upload(self, device: str):
        if not QUEUE.allow_upload_batch(self.client_ip()):
            self.close_connection = True
            return self.error(429, "rate_limited", "Tốc độ upload chunk tạm thời vượt giới hạn. Vui lòng thử lại sau.")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        max_body = CFG["cas_batch_bytes"] + 262144
        if length <= 12:
            self.close_connection = True
            return self.error(400, "bad_stream", "Payload CAS quá ngắn.")
        if length > max_body:
            self.close_connection = True
            return self.error(413, "too_large", f"Batch vượt quá giới hạn {CFG['cas_batch_bytes'] // (1024 * 1024)} MB.")
        if disk_usage_percent() >= CFG["disk_max_percent"]:
            prune_storage(force=True)
            if disk_usage_percent() >= CFG["disk_max_percent"]:
                self.close_connection = True
                return self.error(503, "disk_full", "Máy chủ tạm ngừng nhận dữ liệu (ổ đĩa gần đầy).")

        os.makedirs(CAS_STORE.tmp_dir(), exist_ok=True)
        state = {"remaining": length}
        header = self._read_exact_from_payload(12, state)
        if header is None or header[:8] != CAS_MAGIC:
            self.close_connection = True
            return self.error(400, "bad_magic", "Sai định dạng luồng CAS.")
        (count,) = struct.unpack("!I", header[8:12])
        if count < 1 or count > 2500:
            self.close_connection = True
            return self.error(400, "bad_count", "Số lượng chunk trong batch không hợp lệ.")

        total_bytes = 0
        for _ in range(count):
            meta = self._read_exact_from_payload(36, state)
            if meta is None:
                self.close_connection = True
                return self.error(400, "bad_stream", "Thiếu header chunk trong luồng CAS.")
            digest_raw = meta[:32]
            (blob_len,) = struct.unpack("!I", meta[32:36])
            if blob_len > CAS_CHUNK_MAX or blob_len > state["remaining"]:
                self.close_connection = True
                return self.error(400, "bad_chunk_size", "Kích thước chunk vượt giới hạn.")
            sha_hex = digest_raw.hex()
            tmp_path = os.path.join(CAS_STORE.tmp_dir(), f"{uuid.uuid4().hex}.part")
            hasher = hashlib.sha256()
            left = blob_len
            aborted = False
            try:
                with open(tmp_path, "wb") as dst:
                    while left > 0:
                        part = self.rfile.read(min(65536, left))
                        if not part:
                            aborted = True
                            break
                        state["remaining"] -= len(part)
                        hasher.update(part)
                        dst.write(part)
                        left -= len(part)
                if aborted or hasher.digest() != digest_raw:
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                    self.close_connection = True
                    return self.error(400, "bad_hash" if not aborted else "bad_stream", "Mã băm SHA-256 của chunk không khớp.")
                if sha_hex != EMPTY_SHA256:
                    CAS_STORE.commit_temp_blob(sha_hex, tmp_path)
                else:
                    try:
                        os.unlink(tmp_path)
                    except OSError:
                        pass
                total_bytes += blob_len
            except OSError:
                try:
                    os.unlink(tmp_path)
                except OSError:
                    pass
                self.close_connection = True
                return self.error(500, "io_error", "Không thể ghi chunk lên ổ đĩa máy chủ.")

        if state["remaining"] != 0:
            self.close_connection = True
            return self.error(400, "bad_stream", "Dữ liệu thừa cuối luồng CAS.")

        _, protected_blobs = QUEUE.protected_state()
        CAS_STORE.prune(protected_hashes=protected_blobs)
        return self.send_json(200, {"ok": True, "stored": count, "bytes": total_bytes})

    def handle_cas_build(self, device: str):
        raw = self.read_limited_body(4 * 1024 * 1024)
        if raw is None:
            return None
        try:
            payload = json.loads(raw.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return self.error(400, "bad_json", "Manifest JSON không hợp lệ.")
        if not isinstance(payload, dict):
            return self.error(400, "bad_manifest", "Manifest phải là JSON object.")

        scheme = str(payload.get("scheme") or self.headers.get("X-Package-Scheme", "rootless")).strip().lower()
        if scheme not in SCHEMES:
            return self.error(400, "bad_scheme", "X-Package-Scheme phải là rootless, rootful hoặc roothide.")

        clean_hdr = self.headers.get("X-Clean-Build", "").strip() == "1"
        clean_build = bool(payload.get("clean", clean_hdr))
        project_slug = sanitize_slug(str(payload.get("projectName") or "project"))
        files_raw = payload.get("files")
        if not isinstance(files_raw, list) or not files_raw or len(files_raw) > CFG["max_project_files"]:
            return self.error(400, "bad_files", f"Dự án phải có từ 1 đến {CFG['max_project_files']} file.")

        max_proj_bytes = CFG["max_project_mb"] * 1024 * 1024
        seen_paths = set()
        seen_dir_prefixes = set()
        normalized_files = []
        total_size = 0
        referenced_hashes = []

        for item in files_raw:
            if not isinstance(item, dict):
                return self.error(400, "bad_manifest", "Mục file không hợp lệ.")
            rel = validate_rel_path(item.get("path"))
            if not rel or rel in seen_paths or rel in seen_dir_prefixes:
                return self.error(400, "bad_path", "Đường dẫn file không hợp lệ hoặc bị trùng.")
            parts = rel.split("/")
            prefix = ""
            for p in parts[:-1]:
                prefix = f"{prefix}/{p}" if prefix else p
                if prefix in seen_paths:
                    return self.error(400, "bad_path", f"Xung đột đường dẫn file/thư mục tại {prefix}.")
                seen_dir_prefixes.add(prefix)
            seen_paths.add(rel)

            fsize = item.get("size")
            if not isinstance(fsize, int) or isinstance(fsize, bool) or fsize < 0 or fsize > max_proj_bytes:
                return self.error(400, "bad_size", f"Kích thước file {rel} không hợp lệ.")
            chunks_raw = item.get("chunks")
            if not isinstance(chunks_raw, list) or len(chunks_raw) > 64:
                return self.error(400, "bad_chunks", f"Danh sách chunks của {rel} không hợp lệ.")

            if fsize == 0:
                if chunks_raw and not (len(chunks_raw) == 1 and str(chunks_raw[0]).lower() == EMPTY_SHA256):
                    return self.error(400, "bad_chunks", f"File rỗng {rel} không khớp chunks.")
                norm_chunks = []
            else:
                if not chunks_raw:
                    return self.error(400, "bad_chunks", f"File {rel} thiếu chunk hash.")
                norm_chunks = []
                for c in chunks_raw:
                    if not isinstance(c, str):
                        return self.error(400, "bad_chunks", f"Hash chunk không hợp lệ trong {rel}.")
                    low = c.strip().lower()
                    if not SHA256_RE.match(low):
                        return self.error(400, "bad_chunks", f"Hash chunk không hợp lệ trong {rel}.")
                    if low != EMPTY_SHA256:
                        norm_chunks.append(low)
                        referenced_hashes.append(low)

            total_size += fsize
            if total_size > max_proj_bytes:
                self.close_connection = True
                return self.error(413, "too_large", f"Tổng dung lượng dự án vượt quá {CFG['max_project_mb']} MB.")

            normalized_files.append(
                {
                    "path": rel,
                    "size": fsize,
                    "chunks": norm_chunks,
                    "exec": bool(item.get("exec", False)),
                }
            )

        ref_blob_set = set(referenced_hashes)
        CAS_STORE.pin(ref_blob_set)
        pin_id = QUEUE.pin_blobs(ref_blob_set)
        try:
            missing = CAS_STORE.missing_hashes(referenced_hashes)
            if missing:
                return self.send_json(
                    409,
                    {
                        "error": "missing_blobs",
                        "missing": missing,
                        "message": f"Thiếu {len(missing)} khối dữ liệu trên máy chủ, cần tải lên bổ sung.",
                    },
                )

            # Verify assembled blob sizes match declared file sizes
            for entry in normalized_files:
                if entry["size"] > 0:
                    actual = 0
                    for sha in entry["chunks"]:
                        if sha == EMPTY_SHA256:
                            continue
                        try:
                            actual += os.path.getsize(CAS_STORE.blob_path(sha))
                        except OSError:
                            return self.send_json(
                                409,
                                {"error": "missing_blobs", "missing": [sha], "message": "Khối dữ liệu vừa bị dọn, hãy tải lại."},
                            )
                    if actual != entry["size"]:
                        return self.error(400, "size_mismatch", f"Kích thước thực tế của {entry['path']} không khớp manifest.")

            if disk_usage_percent() >= CFG["disk_max_percent"]:
                prune_storage(force=True, extra_protected_blobs=ref_blob_set)
                if disk_usage_percent() >= CFG["disk_max_percent"]:
                    self.close_connection = True
                    return self.error(503, "disk_full", "Máy chủ tạm ngừng nhận build (ổ đĩa gần đầy).")

            job_id = uuid.uuid4().hex
            manifest_obj = {"projectName": project_slug, "files": normalized_files}
            job, err = QUEUE.submit(
                job_id,
                device,
                self.client_ip(),
                scheme,
                payload_path="",
                manifest=manifest_obj,
                clean_build=clean_build,
                project_slug=project_slug,
                pro_token=self.headers.get("X-3012-Pro-Token"),
            )
            if err:
                code, message = err
                return self.error(503 if code == "queue_full" else 429, code, message)
        finally:
            QUEUE.unpin_blobs(pin_id)
            CAS_STORE.unpin(ref_blob_set)
        log(f"job={job.id[:8]} device={short_hash(device)} queued_cas files={len(normalized_files)} size={total_size}")
        return self.send_json(202, self.job_view(job, 0))

    def do_POST(self):
        parts = [p for p in urlparse(self.path).path.split("/") if p]
        if parts not in (["v1", "builds"], ["v1", "builds", "cas"], ["v1", "cas", "check"], ["v1", "cas", "upload"]):
            self.close_connection = True
            return self.error(404, "not_found", "Endpoint không tồn tại.")

        device = self.headers.get("X-Device-ID", "").strip()
        if not DEVICE_RE.match(device):
            self.close_connection = True
            return self.error(400, "bad_device", "Thiếu hoặc sai X-Device-ID.")

        if parts == ["v1", "cas", "check"]:
            return self.handle_cas_check(device)
        if parts == ["v1", "cas", "upload"]:
            return self.handle_cas_upload(device)
        if parts == ["v1", "builds", "cas"]:
            return self.handle_cas_build(device)

        scheme = self.headers.get("X-Package-Scheme", "rootless").strip().lower()
        if scheme not in SCHEMES:
            self.close_connection = True
            return self.error(400, "bad_scheme", "X-Package-Scheme phải là rootless, rootful hoặc roothide.")
        try:
            length = int(self.headers.get("Content-Length", "0"))
        except ValueError:
            length = 0
        if length <= 0:
            self.close_connection = True
            return self.error(411, "length_required", "Thiếu Content-Length.")
        if length > CFG["max_upload"]:
            self.close_connection = True
            return self.error(413, "too_large", f"Project vượt quá {CFG['max_upload'] // (1024 * 1024)} MB.")
        pre_err = QUEUE.can_accept(device, self.client_ip())
        if pre_err:
            self.close_connection = True
            code, message = pre_err
            return self.error(503 if code == "queue_full" else 429, code, message)
        if disk_usage_percent() >= CFG["disk_max_percent"]:
            prune_storage(force=True)
            if disk_usage_percent() >= CFG["disk_max_percent"]:
                self.close_connection = True
                return self.error(503, "disk_full", "Máy chủ tạm ngừng nhận build (ổ đĩa gần đầy).")

        job_id = uuid.uuid4().hex
        qpath = queue_file(job_id)
        remaining = length
        header_buf = bytearray()
        try:
            os.makedirs(os.path.dirname(qpath), exist_ok=True)
            with open(qpath, "wb") as dst:
                while remaining > 0:
                    chunk = self.rfile.read(min(65536, remaining))
                    if not chunk:
                        break
                    if len(header_buf) < 4:
                        header_buf.extend(chunk[: 4 - len(header_buf)])
                    dst.write(chunk)
                    remaining -= len(chunk)
        except OSError:
            remove_queue_file(job_id)
            self.close_connection = True
            return self.error(500, "io_error", "Không lưu được dữ liệu build.")

        if remaining != 0 or not bytes(header_buf).startswith(b"PK\x03\x04"):
            remove_queue_file(job_id)
            return self.error(400, "bad_zip", "Dữ liệu tải lên không phải file .zip hợp lệ.")

        job, err = QUEUE.submit(job_id, device, self.client_ip(), scheme, qpath,
                                pro_token=self.headers.get("X-3012-Pro-Token"))
        if err:
            remove_queue_file(job_id)
            code, message = err
            return self.error(503 if code == "queue_full" else 429, code, message)
        log(f"job={job.id[:8]} device={short_hash(device)} queued size={length}")
        return self.send_json(202, self.job_view(job, 0))

    def do_DELETE(self):
        parts = [p for p in urlparse(self.path).path.split("/") if p]
        if len(parts) != 3 or parts[:2] != ["v1", "builds"]:
            return self.error(404, "not_found", "Endpoint không tồn tại.")
        job = self.find_job(parts[2])
        if not job:
            return self.error(404, "not_found", "Không tìm thấy build.")
        if self.headers.get("X-Device-ID", "").strip() != job.device:
            return self.error(403, "forbidden", "Không có quyền huỷ build này.")
        QUEUE.cancel(job)
        return self.send_json(200, {"id": job.id, "state": job.state})


def main() -> None:
    for sub in ("artifacts", "queue", "cas", os.path.join("cas", "tmp"), "workspaces", "stages"):
        os.makedirs(os.path.join(CFG["data_dir"], sub), exist_ok=True)
    for entry in os.listdir(os.path.join(CFG["data_dir"], "artifacts")):
        shutil.rmtree(artifact_dir(entry), ignore_errors=True)
    for entry in os.listdir(os.path.join(CFG["data_dir"], "stages")):
        shutil.rmtree(stage_dir(entry), ignore_errors=True)
    for entry in os.listdir(os.path.join(CFG["data_dir"], "cas", "tmp")):
        try:
            os.unlink(os.path.join(CFG["data_dir"], "cas", "tmp", entry))
        except OSError:
            pass
    for entry in os.listdir(os.path.join(CFG["data_dir"], "queue")):
        try:
            os.unlink(os.path.join(CFG["data_dir"], "queue", entry))
        except OSError:
            pass

    prune_storage(force=False)

    try:
        stray = subprocess.run(["docker", "ps", "-q", "--filter", "name=b3012-"], capture_output=True, text=True, timeout=5)
        for cid in stray.stdout.split():
            subprocess.run(["docker", "kill", cid], capture_output=True, timeout=5)
    except (OSError, subprocess.SubprocessError) as exc:
        log(f"docker cleanup skipped: {exc}")

    for _ in range(CFG["concurrency"]):
        threading.Thread(target=worker_loop, daemon=True).start()
    threading.Thread(target=janitor_loop, daemon=True).start()

    server = ThreadingHTTPServer((CFG["bind"], CFG["port"]), Handler)
    server.daemon_threads = True
    log(
        f"3012 build & sync relay server {VERSION} listening on {CFG['bind']}:{CFG['port']} "
        f"(concurrency={CFG['concurrency']}, image={CFG['image']})"
    )
    server.serve_forever()


if __name__ == "__main__":
    main()
