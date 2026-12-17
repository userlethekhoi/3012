"""Regression tests for host admission limits; no Docker or server is started.

Run with: python -m unittest discover -s BuildServer/tests -v
"""

import base64
import hmac
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import uuid


SERVER_PATH = Path(__file__).resolve().parents[1] / "server" / "build_server.py"


def load_server():
    spec = importlib.util.spec_from_file_location("resource_limits_server", SERVER_PATH)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


server = load_server()


class StopWaiting(Exception):
    """End a deterministic queue wait without starting a worker thread."""


class ResourceLimitTests(unittest.TestCase):
    def setUp(self):
        self.temp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp_dir.cleanup)
        self.cfg = mock.patch.dict(server.CFG, {
            "data_dir": self.temp_dir.name,
            "concurrency": 2,
            "min_free_ram_mb": 600,
            "make_jobs": 2,
            "burst_device": 0,
            "burst_ip": 0,
            "rate_device": 0,
            "rate_ip": 0,
        })
        self.cfg.start()
        self.addCleanup(self.cfg.stop)
        self.queue = server.BuildQueue()

    def submit(self, device="device-a", **kwargs):
        job, error = self.queue.submit(
            uuid.uuid4().hex, device, "127.0.0.1", "rootless", **kwargs
        )
        self.assertIsNone(error)
        return job

    def test_cloud_priority_is_signed_bounded_and_fair(self):
        secret = "local-fixture-only-" * 2
        def encode(raw):
            return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()
        def token(**changes):
            claims = dict(purpose="build_token", aud="3012-build-server", sub="user",
                          priority_build=True, iat=100, exp=1000)
            claims.update(changes)
            data = encode(b'{"alg":"HS256","typ":"JWT"}') + "." + encode(json.dumps(claims).encode())
            return data + "." + encode(hmac.digest(secret.encode(), data.encode(), "sha256"))
        with mock.patch.dict(os.environ, BUILD_SERVER_JWT_SECRET=secret), mock.patch.object(
                server.time, "time", return_value=101), mock.patch.dict(server.CFG, min_free_ram_mb=0):
            for invalid in [token() + "x", token(exp=101), token(aud="other"), token(iat=150),
                            token(exp=1001), token(priority_build=1), token(purpose="login"), "a.b.c"]:
                self.assertFalse(server.verified_priority(invalid))
            normal = self.submit(pro_token="invalid")
            pros = [self.submit(f"pro-{i}", pro_token=token()) for i in range(4)]
            self.assertEqual(self.queue.position(normal), 4)
            for job in pros[:3] + [normal, pros[3]]:
                self.assertIs(self.queue.next_job(), job)
                self.queue.done(job)

    def test_first_job_stays_queued_through_prolonged_low_memory(self):
        job = self.submit()
        checks = 0

        def wait_for_ram(timeout=None):
            nonlocal checks
            checks += 1
            self.assertEqual(timeout, 2)
            self.assertEqual(list(self.queue.pending), [job])
            self.assertEqual(self.queue.position(job), 1)
            self.assertEqual(job.state, "queued")
            self.assertIsNone(job.started)
            self.assertEqual(self.queue.running, set())
            if checks == 25:  # More than the former 40-second/20-wait bypass.
                raise StopWaiting

        with mock.patch.object(server, "host_available_ram_mb", return_value=100) as ram:
            with mock.patch.object(self.queue.cond, "wait", side_effect=wait_for_ram):
                with self.assertRaises(StopWaiting):
                    self.queue.next_job()

        self.assertEqual(checks, 25)
        self.assertEqual(ram.call_count, 25)
        self.assertEqual(list(self.queue.pending), [job])

    def test_memory_recovery_admits_the_queued_job(self):
        job = self.submit(manifest={"files": []})
        with mock.patch.object(server, "host_available_ram_mb", side_effect=[100, 599, 600]):
            with mock.patch.object(self.queue.cond, "wait") as wait:
                selected = self.queue.next_job()

        self.assertIs(selected, job)
        self.assertEqual(wait.call_args_list, [mock.call(timeout=2), mock.call(timeout=2)])
        self.assertEqual(self.queue.running, {job.id})
        self.assertIn(job.workspace_key, self.queue.active_ws_keys)
        self.assertEqual(list(self.queue.pending), [])

    def test_zero_threshold_disables_the_host_memory_guard(self):
        server.CFG["min_free_ram_mb"] = 0
        job = self.submit()
        with mock.patch.object(server, "host_available_ram_mb", return_value=0) as ram:
            with mock.patch.object(self.queue.cond, "wait") as wait:
                self.assertIs(self.queue.next_job(), job)
        ram.assert_not_called()
        wait.assert_not_called()

    def test_capacity_is_released_only_when_a_running_job_finishes(self):
        server.CFG["concurrency"] = 1
        first = self.submit("device-a")
        with mock.patch.object(server, "host_available_ram_mb", return_value=4096):
            self.assertIs(self.queue.next_job(), first)
            second = self.submit("device-b")

            def finish_first(timeout=None):
                self.assertIsNone(timeout)
                self.assertEqual(self.queue.running, {first.id})
                self.assertEqual(list(self.queue.pending), [second])
                self.queue.done(first)

            with mock.patch.object(self.queue.cond, "wait", side_effect=finish_first) as wait:
                with mock.patch.object(self.queue.cond, "notify_all", wraps=self.queue.cond.notify_all) as notify:
                    self.assertIs(self.queue.next_job(), second)
        wait.assert_called_once_with()
        notify.assert_called_once_with()
        self.assertEqual(self.queue.running, {second.id})

    def test_memory_recovery_preserves_fairness_between_devices(self):
        first = self.submit("device-a")
        with mock.patch.object(server, "host_available_ram_mb", return_value=4096):
            self.assertIs(self.queue.next_job(), first)
        same_device = self.submit("device-a")
        other_device = self.submit("device-b")

        def still_queued(timeout=None):
            self.assertEqual(list(self.queue.pending), [same_device, other_device])
            self.assertEqual(self.queue.running, {first.id})

        with mock.patch.object(server, "host_available_ram_mb", side_effect=[100, 4096]):
            with mock.patch.object(self.queue.cond, "wait", side_effect=still_queued):
                self.assertIs(self.queue.next_job(), other_device)
        self.assertEqual(list(self.queue.pending), [same_device])
        self.assertEqual(self.queue.running, {first.id, other_device.id})

    def test_cancelled_job_is_removed_during_memory_wait(self):
        cancelled = self.submit("device-a")
        remaining = self.submit("device-b")

        def cancel_while_waiting(timeout=None):
            self.queue.cancel(cancelled)
            self.assertEqual(cancelled.state, "cancelled")
            self.assertTrue(cancelled.cancel_requested)
            self.assertEqual(self.queue.position(cancelled), 0)
            self.assertEqual(list(self.queue.pending), [remaining])

        with mock.patch.object(server, "host_available_ram_mb", side_effect=[100, 4096]):
            with mock.patch.object(self.queue.cond, "wait", side_effect=cancel_while_waiting):
                self.assertIs(self.queue.next_job(), remaining)
        self.assertEqual(self.queue.running, {remaining.id})
        self.assertNotIn(cancelled.workspace_key, self.queue.active_ws_keys)

    def test_run_job_passes_configured_make_limit_to_docker_for_zip_and_cas(self):
        cases = [(1, 4096, 1), (4, 4096, 4), (4, 449, 1), (4, 450, 4)]
        for is_cas in (False, True):
            for configured, available_ram, expected in cases:
                with self.subTest(cas=is_cas, configured=configured, ram=available_ram):
                    server.CFG["make_jobs"] = configured
                    payload = Path(self.temp_dir.name) / "source.zip"
                    payload.write_bytes(b"test upload")
                    job = server.Job(
                        uuid.uuid4().hex, "device-a", "127.0.0.1", "rootless",
                        payload_path=str(payload),
                        manifest={"files": []} if is_cas else None,
                    )
                    archive = io.BytesIO()
                    content = b"test build artifact"
                    with tarfile.open(fileobj=archive, mode="w") as tar:
                        member = tarfile.TarInfo("Sample.deb")
                        member.size = len(content)
                        tar.addfile(member, io.BytesIO(content))
                    process = SimpleNamespace(
                        stdin=io.BytesIO(),
                        stdout=io.BytesIO(archive.getvalue()),
                        stderr=io.BytesIO(b"build log\n"),
                        returncode=0,
                        wait=mock.Mock(return_value=0),
                    )
                    prepared = (self.temp_dir.name, None, 1000, 1000, None, 0, 0)
                    with mock.patch.object(server, "QUEUE", self.queue), \
                         mock.patch.object(server, "host_available_ram_mb", return_value=available_ram), \
                         mock.patch.object(server, "prepare_incremental_workspace", return_value=prepared), \
                         mock.patch.object(server.subprocess, "Popen", return_value=process) as popen, \
                         mock.patch.object(server.subprocess, "run") as subprocess_run, \
                         mock.patch.object(server, "log"):
                        server.run_job(job)

                    command = popen.call_args.args[0]
                    env_values = [command[i + 1] for i, value in enumerate(command[:-1]) if value == "-e"]
                    self.assertEqual(
                        [value for value in env_values if value.startswith("MAKE_JOBS=")],
                        [f"MAKE_JOBS={expected}"],
                    )
                    self.assertIn("BUILD_MODE=incremental" if is_cas else "BUILD_MODE=zip", env_values)
                    self.assertEqual(job.state, "succeeded")
                    self.assertIsNotNone(job.finished)
                    self.assertEqual(job.files, [{"name": "Sample.deb", "size": len(content)}])
                    subprocess_run.assert_not_called()


class MakeJobsConfigurationTests(unittest.TestCase):
    def test_make_jobs_environment_defaults_and_minimum(self):
        for value, expected in [(None, 2), ("1", 1), ("4", 4), ("0", 1), ("-5", 1), ("invalid", 2)]:
            with self.subTest(value=value):
                with mock.patch.dict(os.environ):
                    if value is None:
                        os.environ.pop("BUILD_MAKE_JOBS", None)
                    else:
                        os.environ["BUILD_MAKE_JOBS"] = value
                    self.assertEqual(load_server().CFG["make_jobs"], expected)

    def test_sync_mjs_template_supports_guarded_review_protocol(self):
        script = server.SYNC_MJS_TEMPLATE.replace("__DEFAULT_RELAY__", "wss://build.kaydus.xyz/v1/sync")
        self.assertIn("reviewProtocol: 1", script)
        self.assertIn("reviewPeerID: CLIENT_ID", script)
        self.assertIn('msg.type === "review_read"', script)
        self.assertIn('type: "review_state"', script)
        self.assertIn('type: "review_result"', script)
        self.assertIn("makeSyncReview(", script)


class SecurityAndHardeningTests(unittest.TestCase):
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

    def test_prepare_incremental_workspace_blocks_symlink_escape_on_write_and_delete(self):
        outside_dir = Path(self.temp_dir.name) / "victim_artifacts"
        outside_dir.mkdir(parents=True, exist_ok=True)
        victim_file = outside_dir / "Target.dylib"
        victim_file.write_bytes(b"ORIGINAL_VICTIM_DYLIB")

        payload = b"ATTACKER_OVERWRITE"
        sha = self._store_blob(payload)

        job = server.Job(
            uuid.uuid4().hex,
            "device-attacker-1234",
            "127.0.0.1",
            "rootless",
            manifest={
                "projectName": "SymlinkTest",
                "files": [
                    {"path": "escape/Target.dylib", "size": len(payload), "chunks": [sha], "exec": False},
                ],
            },
            project_slug="SymlinkTest",
        )
        ws_root = Path(server.workspace_dir(job.workspace_key))
        src_root = ws_root / "src"
        src_root.mkdir(parents=True, exist_ok=True)
        # Simulate a prior untrusted container creating a directory symlink pointing outside /work/src
        (src_root / "escape").symlink_to(outside_dir, target_is_directory=True)
        # Also simulate a prior manifest tracking a path under a symlinked dir to test deletion safety
        (src_root / "del_escape").symlink_to(outside_dir, target_is_directory=True)
        (ws_root / ".3012-manifest.json").write_text(
            json.dumps({"del_escape/Target.dylib": {"size": 1, "chunks": [sha], "exec": False}}),
            encoding="utf-8",
        )

        with mock.patch.object(server, "CAS_STORE", self.cas):
            server.prepare_incremental_workspace(job)

        # Outside victim file must remain completely untouched
        self.assertTrue(victim_file.exists())
        self.assertEqual(victim_file.read_bytes(), b"ORIGINAL_VICTIM_DYLIB")
        # Both symlinks must have been purged; new file written strictly inside src_root
        self.assertFalse((src_root / "escape").is_symlink())
        self.assertFalse((src_root / "del_escape").exists())
        self.assertEqual((src_root / "escape" / "Target.dylib").read_bytes(), payload)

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

    def test_get_build_requires_matching_device_id(self):
        job, err = self.queue.submit(uuid.uuid4().hex, "device-owner-1234", "127.0.0.1", "rootless")
        self.assertIsNone(err)
        with mock.patch.object(server, "QUEUE", self.queue):
            # Missing X-Device-ID must return 403
            h1, r1 = self._make_mock_handler(f"/v1/builds/{job.id}", headers={})
            h1.do_GET()
            self.assertEqual(r1[-1][0], 403)

            # Wrong X-Device-ID must return 403
            h2, r2 = self._make_mock_handler(f"/v1/builds/{job.id}", headers={"X-Device-ID": "device-other-9999"})
            h2.do_GET()
            self.assertEqual(r2[-1][0], 403)

            # Owner X-Device-ID succeeds
            h3, r3 = self._make_mock_handler(f"/v1/builds/{job.id}", headers={"X-Device-ID": "device-owner-1234"})
            h3.do_GET()
            self.assertEqual(r3[-1][0], 200)
            self.assertEqual(r3[-1][1]["id"], job.id)

    def test_cas_build_rejects_file_vs_directory_prefix_collision(self):
        sha = self._store_blob(b"abc")
        for files in (
            [
                {"path": "src", "size": 3, "chunks": [sha], "exec": False},
                {"path": "src/Tweak.x", "size": 3, "chunks": [sha], "exec": False},
            ],
            [
                {"path": "src/Tweak.x", "size": 3, "chunks": [sha], "exec": False},
                {"path": "src", "size": 3, "chunks": [sha], "exec": False},
            ],
        ):
            body = json.dumps({"projectName": "Collide", "scheme": "rootless", "files": files}).encode("utf-8")
            h, resps = self._make_mock_handler(
                "/v1/builds/cas",
                headers={"Content-Length": str(len(body)), "X-Device-ID": "device-test-1234"},
                body=body,
            )
            with mock.patch.object(server, "CAS_STORE", self.cas), mock.patch.object(server, "QUEUE", self.queue):
                h.handle_cas_build("device-test-1234")
            self.assertEqual(resps[-1][0], 400)
            self.assertEqual(resps[-1][1]["error"], "bad_path")

    def test_cancel_and_timeout_handle_docker_kill_timeout_gracefully(self):
        job = server.Job(uuid.uuid4().hex, "device-a-1234", "127.0.0.1", "rootless", payload_path="")
        job.state = "running"
        with mock.patch.object(server.subprocess, "run", side_effect=subprocess.TimeoutExpired(["docker", "kill"], 20)):
            # Must not raise unhandled TimeoutExpired
            self.queue.cancel(job)
        self.assertTrue(job.cancel_requested)

        # Verify run_job timeout path survives docker kill TimeoutExpired and second wait TimeoutExpired
        job2 = server.Job(uuid.uuid4().hex, "device-a-1234", "127.0.0.1", "rootless", manifest={"files": []})
        fake_proc = SimpleNamespace(
            stdin=None,
            stdout=io.BytesIO(b""),
            stderr=io.BytesIO(b"compiling...\n"),
            returncode=137,
            wait=mock.Mock(side_effect=[subprocess.TimeoutExpired(["docker"], 5), subprocess.TimeoutExpired(["docker"], 30), 137]),
            kill=mock.Mock(),
        )
        prepared = (self.temp_dir.name, None, 1000, 1000, None, 0, 0)
        with mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "host_available_ram_mb", return_value=4096), \
             mock.patch.object(server, "prepare_incremental_workspace", return_value=prepared), \
             mock.patch.object(server.subprocess, "Popen", return_value=fake_proc), \
             mock.patch.object(server.subprocess, "run", side_effect=subprocess.TimeoutExpired(["docker", "kill"], 20)), \
             mock.patch.object(server, "log"):
            server.run_job(job2)
        self.assertEqual(job2.state, "failed")
        self.assertEqual(job2.error, "timeout")
        fake_proc.kill.assert_called_once()

    def test_prepare_incremental_workspace_blocks_host_metadata_and_readonly_dir_symlinks(self):
        victim_dir = Path(self.temp_dir.name) / "host_victims"
        victim_dir.mkdir(parents=True, exist_ok=True)
        victims = {}
        for name in ("last_used", "manifest", "sync_tmp", "manifest_tmp", "out_target", "readonly_target"):
            vf = victim_dir / f"{name}.txt"
            vf.write_bytes(f"ORIGINAL_{name}".encode("utf-8"))
            victims[name] = vf

        payload = b"NEW_BUILD_SRC"
        sha = self._store_blob(payload)
        job_id = uuid.uuid4().hex
        job = server.Job(
            job_id,
            "device-sec-1234",
            "127.0.0.1",
            "rootless",
            manifest={
                "projectName": "MetaTrap",
                "files": [
                    {"path": "locked/Tweak.x", "size": len(payload), "chunks": [sha], "exec": False},
                ],
            },
            project_slug="MetaTrap",
        )
        ws_root = Path(server.workspace_dir(job.workspace_key))
        src_root = ws_root / "src"
        locked_dir = src_root / "locked"
        locked_dir.mkdir(parents=True, exist_ok=True)

        # Plant symlinks at host metadata files and workspace subdirs
        (ws_root / ".last_used").symlink_to(victims["last_used"])
        (ws_root / ".3012-manifest.json").symlink_to(victims["manifest"])
        (ws_root / f".sync_tmp.{job_id[:12]}").symlink_to(victims["sync_tmp"])
        (ws_root / f".3012-manifest.json.tmp.{job_id[:12]}").symlink_to(victims["manifest_tmp"])
        (ws_root / "out").symlink_to(victims["out_target"])
        # Plant a regular file where home dir is expected
        (ws_root / "home").write_bytes(b"not-a-dir")
        # Plant a symlink inside a 0o500 (read-only) directory inside src
        (locked_dir / "Tweak.x").symlink_to(victims["readonly_target"])
        if os.name == "posix":
            os.chmod(locked_dir, 0o500)
            self.addCleanup(lambda: os.chmod(locked_dir, 0o700) if locked_dir.exists() else None)

        with mock.patch.object(server, "CAS_STORE", self.cas):
            server.prepare_incremental_workspace(job)

        for name, vf in victims.items():
            self.assertEqual(
                vf.read_bytes(),
                f"ORIGINAL_{name}".encode("utf-8"),
                f"Host victim file {name} was modified!",
            )
        self.assertTrue((ws_root / "out").is_dir() and not (ws_root / "out").is_symlink())
        self.assertTrue((ws_root / "home").is_dir() and not (ws_root / "home").is_symlink())
        self.assertFalse((ws_root / ".last_used").is_symlink())
        self.assertFalse((ws_root / ".3012-manifest.json").is_symlink())
        self.assertFalse((locked_dir / "Tweak.x").is_symlink())
        self.assertEqual((locked_dir / "Tweak.x").read_bytes(), payload)

    def test_chown_tree_skips_symlinks_and_uses_no_follow(self):
        outside = Path(self.temp_dir.name) / "outside_secret"
        outside.write_bytes(b"secret")
        root = Path(self.temp_dir.name) / "tree"
        (root / "sub").mkdir(parents=True, exist_ok=True)
        real_file = root / "sub" / "real.txt"
        real_file.write_bytes(b"ok")
        file_link = root / "sub" / "link_to_secret"
        file_link.symlink_to(outside)
        dir_link = root / "dir_link"
        dir_link.symlink_to(outside.parent, target_is_directory=True)

        chowned = []

        def fake_lchown(path, uid, gid):
            chowned.append((os.path.abspath(path), uid, gid))

        with mock.patch.object(server.os, "lchown", side_effect=fake_lchown, create=True):
            server._chown_tree(str(root), 1000, 1000)

        chowned_paths = {p for p, _, _ in chowned}
        self.assertIn(os.path.abspath(str(root)), chowned_paths)
        self.assertIn(os.path.abspath(str(real_file)), chowned_paths)
        self.assertNotIn(os.path.abspath(str(file_link)), chowned_paths)
        self.assertNotIn(os.path.abspath(str(dir_link)), chowned_paths)
        self.assertNotIn(os.path.abspath(str(outside)), chowned_paths)

    def test_docker_command_cas_isolates_host_metadata_from_container(self):
        job = server.Job(uuid.uuid4().hex, "device-iso-1234", "127.0.0.1", "rootless", manifest={"files": []})
        ws_root = os.path.join(self.temp_dir.name, "ws_iso")
        cmd = server.docker_command(job, ws_root=ws_root, uid=1000, gid=1000, make_jobs=2)
        mounts = [cmd[i + 1] for i, tok in enumerate(cmd[:-1]) if tok == "-v"]
        tmpfs = [cmd[i + 1] for i, tok in enumerate(cmd[:-1]) if tok == "--tmpfs"]
        self.assertNotIn(f"{ws_root}:/work:rw", mounts)
        self.assertIn(f"{os.path.join(ws_root, 'src')}:/work/src:rw", mounts)
        self.assertIn(f"{os.path.join(ws_root, 'out')}:/work/out:rw", mounts)
        self.assertIn(f"{os.path.join(ws_root, 'home')}:/work/home:rw", mounts)
        self.assertTrue(any(t.startswith("/work:rw,nosuid,nodev,") for t in tmpfs))

    def test_run_job_pre_popen_cancel_and_failed_build_artifact_cleanup(self):
        # Case 1: cancel_requested flips during prepare_incremental_workspace -> Popen never called
        job_cancel = server.Job(uuid.uuid4().hex, "device-c-1234", "127.0.0.1", "rootless", manifest={"files": []})

        def prep_then_cancel(job):
            job.cancel_requested = True
            return (self.temp_dir.name, None, 1000, 1000, None, 0, 0)

        with mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "host_available_ram_mb", return_value=4096), \
             mock.patch.object(server, "prepare_incremental_workspace", side_effect=prep_then_cancel), \
             mock.patch.object(server.subprocess, "Popen") as popen, \
             mock.patch.object(server, "log"):
            server.run_job(job_cancel)

        popen.assert_not_called()
        self.assertEqual(job_cancel.state, "cancelled")
        self.assertEqual(job_cancel.files, [])

        # Case 2: container exits non-zero despite writing a tar to stdout -> job.files empty & artifact dir deleted
        job_fail = server.Job(uuid.uuid4().hex, "device-f-1234", "127.0.0.1", "rootless", manifest={"files": []})
        archive = io.BytesIO()
        content = b"spoofed artifact"
        with tarfile.open(fileobj=archive, mode="w") as tar:
            member = tarfile.TarInfo("Spoofed.dylib")
            member.size = len(content)
            tar.addfile(member, io.BytesIO(content))
        fake_proc = SimpleNamespace(
            stdin=None,
            stdout=io.BytesIO(archive.getvalue()),
            stderr=io.BytesIO(b"make: *** error\n"),
            returncode=2,
            wait=mock.Mock(return_value=2),
            kill=mock.Mock(),
        )
        prepared = (self.temp_dir.name, None, 1000, 1000, None, 0, 0)
        with mock.patch.object(server, "QUEUE", self.queue), \
             mock.patch.object(server, "host_available_ram_mb", return_value=4096), \
             mock.patch.object(server, "prepare_incremental_workspace", return_value=prepared), \
             mock.patch.object(server.subprocess, "Popen", return_value=fake_proc), \
             mock.patch.object(server, "log"):
            server.run_job(job_fail)

        self.assertEqual(job_fail.state, "failed")
        self.assertEqual(job_fail.files, [])
        self.assertFalse(os.path.exists(server.artifact_dir(job_fail.id)))

    def test_download_artifact_checks_device_before_filename_existence(self):
        job, err = self.queue.submit(uuid.uuid4().hex, "device-owner-1234", "127.0.0.1", "rootless")
        self.assertIsNone(err)
        job.files = [{"name": "Real.dylib", "size": 10}]
        with mock.patch.object(server, "QUEUE", self.queue):
            # Wrong device asking for a nonexistent filename must get 403 (no 404 oracle)
            h1, r1 = self._make_mock_handler(
                f"/v1/builds/{job.id}/files/NonExistent.dylib",
                headers={"X-Device-ID": "device-attacker-9999"},
            )
            h1.do_GET()
            self.assertEqual(r1[-1][0], 403)

            # Owner asking for nonexistent filename gets 404
            h2, r2 = self._make_mock_handler(
                f"/v1/builds/{job.id}/files/NonExistent.dylib",
                headers={"X-Device-ID": "device-owner-1234"},
            )
            h2.do_GET()
            self.assertEqual(r2[-1][0], 404)


if __name__ == "__main__":
    unittest.main()
