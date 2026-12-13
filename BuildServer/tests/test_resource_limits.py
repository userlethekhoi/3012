"""Regression tests for host admission limits; no Docker or server is started.

Run with: python -m unittest discover -s BuildServer/tests -v
"""

import importlib.util
import io
import os
from pathlib import Path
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


if __name__ == "__main__":
    unittest.main()
