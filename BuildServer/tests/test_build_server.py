"""Unit tests for BuildServer CAS manifest, artifact stream, and workspace pruning hardening.

Run with: python3 -m unittest discover -s BuildServer/tests -v
"""

import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import tarfile
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock
import uuid


SERVER_PATH = Path(__file__).resolve().parents[1] / "server" / "build_server.py"


def load_server():
    spec = importlib.util.spec_from_file_location("test_build_server_mod", SERVER_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


server = load_server()


class BuildServerPass6HardeningTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.cfg = mock.patch.dict(server.CFG, {
            "data_dir": self.temp_dir.name,
            "concurrency": 2,
            "min_free_ram_mb": 0,
            "make_jobs": 2,
            "burst_device": 0,
            "burst_ip": 0,
            "rate_device": 0,
            "rate_ip": 0,
            "timeout": 5,
            "disk_max_percent": 99,
            "workspace_ttl": 60,
            "workspaces_max_bytes": 1024 * 1024,
            "cas_max_bytes": 1024 * 1024,
            "max_artifact_bytes": 16 * 1024 * 1024,
        })
        self.cfg.start()
        self.addCleanup(self.cfg.stop)
        self.queue = server.BuildQueue()
        self.cas = server.CASStore()

    def _store_blob(self, content: bytes) -> str:
        sha = hashlib.sha256(content).hexdigest()
        tmp = Path(self.cas.tmp_dir()) / f"{uuid.uuid4().hex}.part"
        tmp.parent.mkdir(parents=True, exist_ok=True)
        tmp.write_bytes(content)
        self.cas.commit_temp_blob(sha, str(tmp))
        return sha

    def _make_mock_handler(self, path: str, headers=None, body: bytes = b""):
        h = server.Handler.__new__(server.Handler)
        h.path = path
        h.headers = headers or {}
        h.rfile = io.BytesIO(body)
        h.wfile = io.BytesIO()
        h.client_address = ("127.0.0.1", 12345)
        h.close_connection = False
        responses = []

        def fake_send_json(status, payload):
            responses.append((status, payload))

        h.send_json = fake_send_json
        return h, responses

    def test_empty_sha256_in_non_empty_cas_manifest_succeeds(self):
        payload = b"hello-cas-empty-sha-hardening\n"
        sha = self._store_blob(payload)
        self.assertFalse(os.path.exists(self.cas.blob_path(server.EMPTY_SHA256)))

        # 1) End-to-end via handle_cas_build: EMPTY_SHA256 stripped from norm_chunks & workspace assembles cleanly
        body = json.dumps({
            "projectName": "EmptyShaDemo",
            "scheme": "rootless",
            "files": [
                {
                    "path": "src/Tweak.x",
                    "size": len(payload),
                    "chunks": [server.EMPTY_SHA256, sha, server.EMPTY_SHA256],
                    "exec": False,
                },
            ],
        }).encode("utf-8")
        h, resps = self._make_mock_handler(
            "/v1/builds/cas",
            headers={"Content-Length": str(len(body)), "X-Device-ID": "device-cas-1234"},
            body=body,
        )
        with mock.patch.object(server, "CAS_STORE", self.cas), \
             mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "disk_usage_percent", return_value=10), \
             mock.patch.object(server, "log"):
            h.handle_cas_build("device-cas-1234")

        self.assertEqual(resps[-1][0], 202)
        job_id = resps[-1][1]["id"]
        queued_job = self.queue.jobs.get(job_id)
        self.assertIsNotNone(queued_job)
        self.assertEqual(queued_job.manifest["files"][0]["chunks"], [sha])
        self.assertNotIn(server.EMPTY_SHA256, queued_job.manifest["files"][0]["chunks"])

        with mock.patch.object(server, "CAS_STORE", self.cas):
            ws_root, _, _, _, _, updated_cnt, total_cnt = server.prepare_incremental_workspace(queued_job)
        self.assertEqual((updated_cnt, total_cnt), (1, 1))
        self.assertEqual((Path(ws_root) / "src" / "src" / "Tweak.x").read_bytes(), payload)

        # 2) Direct defense-in-depth in prepare_incremental_workspace if EMPTY_SHA256 is present in chunks
        direct_job = server.Job(
            uuid.uuid4().hex,
            "device-cas-direct-1234",
            "127.0.0.1",
            "rootless",
            manifest={
                "projectName": "EmptyShaDirect",
                "files": [
                    {
                        "path": "Direct.x",
                        "size": len(payload),
                        "chunks": [server.EMPTY_SHA256, sha],
                        "exec": False,
                    },
                ],
            },
            project_slug="EmptyShaDirect",
        )
        with mock.patch.object(server, "CAS_STORE", self.cas):
            ws_root2, _, _, _, _, _, _ = server.prepare_incremental_workspace(direct_job)
        self.assertEqual((Path(ws_root2) / "src" / "Direct.x").read_bytes(), payload)

    def test_extract_artifacts_stream_enforces_max_files_and_skips_duplicates(self):
        self.assertEqual(server.MAX_ARTIFACT_FILES, 64)
        job = server.Job(uuid.uuid4().hex, "device-art-1234", "127.0.0.1", "rootless")
        archive = io.BytesIO()
        with tarfile.open(fileobj=archive, mode="w") as tar:
            entries = [
                ("Dup.dylib", b"FIRST_COPY"),
                ("Dup.dylib", b"SECOND_OVERWRITE_MUST_SKIP"),
                ("nested/Dup.dylib", b"THIRD_BASENAME_DUP_MUST_SKIP"),
            ]
            for i in range(70):
                entries.append((f"Mod{i:03d}.dylib", f"payload-{i}".encode("utf-8")))
            for name, content in entries:
                info = tarfile.TarInfo(name)
                info.size = len(content)
                tar.addfile(info, io.BytesIO(content))

        files = server.extract_artifacts_stream(job, io.BytesIO(archive.getvalue()))
        self.assertEqual(len(files), 64)
        names = [f["name"] for f in files]
        self.assertEqual(len(set(names)), 64)
        self.assertEqual(names[0], "Dup.dylib")
        self.assertEqual(files[0]["size"], len(b"FIRST_COPY"))

        art_dir = Path(server.artifact_dir(job.id))
        self.assertEqual((art_dir / "Dup.dylib").read_bytes(), b"FIRST_COPY")
        self.assertEqual(len(list(art_dir.iterdir())), 64)
        self.assertNotIn("Mod069.dylib", names)

    def test_prune_storage_removes_chmod_000_dirs_and_run_job_restores_permissions(self):
        # 1) prune_storage cleans expired workspace containing chmod 000 directories
        ws_dir = Path(self.temp_dir.name) / "workspaces" / "ws_chmod000"
        locked_outer = ws_dir / "src" / "locked_outer"
        locked_inner = locked_outer / "locked_inner"
        locked_inner.mkdir(parents=True, exist_ok=True)
        (locked_inner / "payload.o").write_bytes(b"object-bytes")
        marker = ws_dir / ".last_used"
        marker.write_bytes(b"")
        expired_ts = time.time() - (server.CFG["workspace_ttl"] + 3600)
        os.utime(marker, (expired_ts, expired_ts))

        def restore_if_needed():
            if os.name == "posix":
                for p in (locked_outer, locked_inner):
                    if p.exists():
                        try:
                            os.chmod(p, 0o700)
                        except OSError:
                            pass

        self.addCleanup(restore_if_needed)
        if os.name == "posix":
            os.chmod(locked_inner, 0o000)
            os.chmod(locked_outer, 0o000)

        with mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "CAS_STORE", self.cas):
            server.prune_storage(force=False)

        self.assertFalse(ws_dir.exists())

        # 2) run_job finally block runs _purge_symlinks_in_tree(ws_root) after CAS container exits
        cas_job = server.Job(
            uuid.uuid4().hex,
            "device-post-1234",
            "127.0.0.1",
            "rootless",
            manifest={"projectName": "ChmodPost", "files": []},
            project_slug="ChmodPost",
        )
        ws_root = Path(server.workspace_dir(cas_job.workspace_key))
        created_locked = ws_root / "src" / "container_locked"
        created_link = ws_root / "src" / "container_link"

        def container_wait(timeout=None):
            created_locked.mkdir(parents=True, exist_ok=True)
            (created_locked / "a.o").write_bytes(b"x")
            created_link.symlink_to("/etc/passwd")
            if os.name == "posix":
                os.chmod(created_locked, 0o000)
            return 0

        fake_proc = SimpleNamespace(
            stdin=None,
            stdout=io.BytesIO(b""),
            stderr=io.BytesIO(b""),
            returncode=0,
            wait=container_wait,
        )
        with mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "CAS_STORE", self.cas), \
             mock.patch.object(server, "host_available_ram_mb", return_value=4096), \
             mock.patch.object(server.subprocess, "Popen", return_value=fake_proc), \
             mock.patch.object(server, "log"):
            server.run_job(cas_job)

        self.assertFalse(created_link.is_symlink())
        if os.name == "posix":
            self.assertEqual(os.stat(created_locked).st_mode & 0o700, 0o700)

    def test_try_acquire_workspace_lock_rejects_protected_and_prevents_prune_race(self):
        # 1) Rejects workspace present in active_ws_keys
        self.queue.active_ws_keys.add("ws_active_only")
        self.assertIsNone(self.queue.try_acquire_workspace_lock("ws_active_only"))
        self.queue.active_ws_keys.discard("ws_active_only")

        # 2) Rejects workspace referenced by a pending job
        pending_job, err = self.queue.submit(
            uuid.uuid4().hex,
            "device-lock-pending",
            "127.0.0.1",
            "rootless",
            manifest={"projectName": "PendingWS", "files": []},
            project_slug="PendingWS",
        )
        self.assertIsNone(err)
        self.assertIsNone(self.queue.try_acquire_workspace_lock(pending_job.workspace_key))

        # 3) Rejects workspace referenced by a running job (even independently of active_ws_keys)
        running_job = server.Job(
            uuid.uuid4().hex,
            "device-lock-running",
            "127.0.0.1",
            "rootless",
            manifest={"projectName": "RunningWS", "files": []},
            project_slug="RunningWS",
        )
        self.queue.jobs[running_job.id] = running_job
        self.queue.running.add(running_job.id)
        self.assertIsNone(self.queue.try_acquire_workspace_lock(running_job.workspace_key))
        self.queue.running.discard(running_job.id)

        # 4) Acquires idle workspace lock atomically and prevents prune_workspace_locks() TOCTOU eviction while held
        lk = self.queue.try_acquire_workspace_lock("ws_idle_atomic")
        self.assertIsNotNone(lk)
        try:
            self.assertTrue(lk.locked())
            self.assertIsNone(self.queue.try_acquire_workspace_lock("ws_idle_atomic"))
            removed_while_held = self.queue.prune_workspace_locks(keys=["ws_idle_atomic"])
            self.assertEqual(removed_while_held, 0)
            self.assertIs(self.queue.ws_locks.get("ws_idle_atomic"), lk)
            self.assertIs(self.queue.workspace_lock("ws_idle_atomic"), lk)
        finally:
            lk.release()

        removed_after_release = self.queue.prune_workspace_locks(keys=["ws_idle_atomic"])
        self.assertEqual(removed_after_release, 1)
        self.assertNotIn("ws_idle_atomic", self.queue.ws_locks)

    def test_sync_mjs_template_attaches_fs_watch_error_handler(self):
        template = server.SYNC_MJS_TEMPLATE
        watch_idx = template.find("const watcher = fs.watch(ROOT")
        self.assertNotEqual(watch_idx, -1, "SYNC_MJS_TEMPLATE must assign fs.watch(ROOT, ...) to watcher")
        err_idx = template.find('watcher.on("error",', watch_idx)
        self.assertNotEqual(err_idx, -1, "SYNC_MJS_TEMPLATE must attach watcher.on(\"error\", ...)")
        self.assertIn("typeof watcher.on === \"function\"", template[watch_idx:err_idx])

    def test_done_discards_active_ws_key_when_pending_job_cancelled_or_replaced(self):
        with mock.patch.object(server, "CAS_STORE", self.cas):
            # (a) job1 running on W, job2 queued on W, done(job1) -> cancel(job2) -> W released
            job1, err = self.queue.submit(
                uuid.uuid4().hex,
                "device-ws-leak-cancel",
                "127.0.0.1",
                "rootless",
                manifest={"projectName": "WsCancel", "files": []},
                project_slug="WsCancel",
            )
            self.assertIsNone(err)
            running1 = self.queue.next_job()
            self.assertIs(running1, job1)
            ws_cancel = job1.workspace_key
            self.assertIn(ws_cancel, self.queue.active_ws_keys)

            job2, err = self.queue.submit(
                uuid.uuid4().hex,
                "device-ws-leak-cancel",
                "127.0.0.1",
                "rootless",
                manifest={"projectName": "WsCancel", "files": []},
                project_slug="WsCancel",
            )
            self.assertIsNone(err)
            self.assertEqual(job2.workspace_key, ws_cancel)

            self.queue.done(job1)
            self.assertNotIn(ws_cancel, self.queue.active_ws_keys)
            # While job2 is still queued, try_acquire_workspace_lock still protects ws_cancel via self.pending
            self.assertIsNone(self.queue.try_acquire_workspace_lock(ws_cancel))

            self.queue.cancel(job2)
            self.assertEqual(job2.state, "cancelled")
            self.assertNotIn(ws_cancel, self.queue.active_ws_keys)
            lk1 = self.queue.try_acquire_workspace_lock(ws_cancel)
            self.assertIsNotNone(lk1)
            lk1.release()

            # (b) job1 running on W, job2 queued on W, done(job1) -> submit(job3 on W2) replacing job2 -> W released
            job_r1, err = self.queue.submit(
                uuid.uuid4().hex,
                "device-ws-leak-replace",
                "127.0.0.1",
                "rootless",
                manifest={"projectName": "WsOld", "files": []},
                project_slug="WsOld",
            )
            self.assertIsNone(err)
            running_r1 = self.queue.next_job()
            self.assertIs(running_r1, job_r1)
            ws_old = job_r1.workspace_key
            self.assertIn(ws_old, self.queue.active_ws_keys)

            job_r2, err = self.queue.submit(
                uuid.uuid4().hex,
                "device-ws-leak-replace",
                "127.0.0.1",
                "rootless",
                manifest={"projectName": "WsOld", "files": []},
                project_slug="WsOld",
            )
            self.assertIsNone(err)
            self.assertEqual(job_r2.workspace_key, ws_old)

            self.queue.done(job_r1)
            self.assertNotIn(ws_old, self.queue.active_ws_keys)
            self.assertIsNone(self.queue.try_acquire_workspace_lock(ws_old))

            job_r3, err = self.queue.submit(
                uuid.uuid4().hex,
                "device-ws-leak-replace",
                "127.0.0.1",
                "rootless",
                manifest={"projectName": "WsNew", "files": []},
                project_slug="WsNew",
            )
            self.assertIsNone(err)
            self.assertNotEqual(job_r3.workspace_key, ws_old)
            self.assertEqual(job_r2.state, "cancelled")
            self.assertNotIn(ws_old, self.queue.active_ws_keys)
            lk2 = self.queue.try_acquire_workspace_lock(ws_old)
            self.assertIsNotNone(lk2)
            lk2.release()


if __name__ == "__main__":
    unittest.main()
