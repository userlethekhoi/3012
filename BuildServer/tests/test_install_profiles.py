"""Exercise installer profile/preflight helpers without installing or calling Docker.

Run on Linux/WSL: python3 -m unittest discover -s BuildServer/tests -p test_install_profiles.py -v
"""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


BUILD_SERVER = Path(__file__).resolve().parents[1]
INSTALLER = BUILD_SERVER / "install.sh"
SMALL_PROFILE = BUILD_SERVER / "config" / "3012-build.small-vps.env"
DEFAULT_CONFIG = BUILD_SERVER / "config" / "3012-build.env.example"


@unittest.skipUnless(os.name != "nt" and shutil.which("bash"), "Requires Linux/WSL Bash")
class InstallerProfileTests(unittest.TestCase):
    def bash(self, command, *args):
        return subprocess.run(
            [
                "bash", "-euo", "pipefail", "-c",
                'source "$1"; shift; ' + command,
                "installer-test", str(INSTALLER), *map(str, args),
            ],
            text=True, capture_output=True, check=False,
        )

    def test_bash_syntax_and_sourcing_have_no_install_side_effects(self):
        for path in (INSTALLER, SMALL_PROFILE, DEFAULT_CONFIG):
            self.assertNotIn(b"\r", path.read_bytes(), f"Linux file must use LF: {path}")
        result = subprocess.run(["bash", "-n", str(INSTALLER)], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        result = self.bash('printf "sourced"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "sourced")

    def test_source_dir_resolves_checkout_or_buildserver_and_rejects_incomplete_source(self):
        for path in (BUILD_SERVER, BUILD_SERVER.parent):
            result = self.bash('resolve_local_build_source "$1"', path)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(Path(result.stdout.strip()), BUILD_SERVER)
        with tempfile.TemporaryDirectory() as directory:
            result = self.bash('resolve_local_build_source "$1"', directory)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("server/build_server.py", result.stderr)

    def test_local_copy_keeps_unpublished_source_and_never_copies_into_itself(self):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "local source"
            source.mkdir()
            (source / "build_server.py").write_text("unpublished source\n", encoding="utf-8")
            destination = Path(directory) / "installed" / "BuildServer"
            result = self.bash('copy_local_build_source "$1" "$2"', source, destination)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((destination / "build_server.py").read_bytes(), (source / "build_server.py").read_bytes())
            result = self.bash('copy_local_build_source "$1" "$2"', source, source)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((source / "build_server.py").read_text(), "unpublished source\n")
            result = self.bash('copy_local_build_source "$1" "$2"', source, source / "nested")
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse((source / "nested").exists())

    def test_automatic_selection_only_for_new_small_hosts(self):
        for requested, existing, ram, selected in (
            (0, 0, 2048, True),
            (0, 0, 3072, True),
            (0, 0, 3073, False),
            (0, 0, 0, False),
            (0, 0, "unknown", False),
            (0, 1, 2048, False),
            (1, 1, 2048, True),
            (1, 1, 16384, True),
        ):
            with self.subTest(requested=requested, existing=existing, ram=ram):
                result = self.bash('use_small_vps_profile "$1" "$2" "$3"', requested, existing, ram)
                self.assertEqual(result.returncode == 0, selected, result.stderr)

    def test_profile_is_idempotent_and_preserves_unrelated_existing_settings(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "build.env"
            config.write_text(
                "# Keep my custom installation\n"
                "BUILD_BIND=127.0.0.1\nBUILD_PORT=9876\n"
                "BUILD_IMAGE=my-existing-toolchain:custom\n"
                "BUILD_CONCURRENCY=6\nBUILD_MEMORY=2g\n"
                "BUILD_CPUS=4\nBUILD_TIMEOUT_SEC=180\n"
                "BUILD_MAX_PROJECT_MB=300\n"
                "BUILD_RATE_PER_DEVICE_HOUR=7\nBUILD_RATE_PER_IP_HOUR=19\n"
                "BUILD_BURST_PER_DEVICE_MIN=15\nCUSTOM_SETTING=hello=world\n",
                encoding="utf-8",
            )
            config.chmod(0o640)
            before_stat = config.stat()
            result = self.bash('apply_env_profile "$1" "$2"', config, SMALL_PROFILE)
            self.assertEqual(result.returncode, 0, result.stderr)
            once = config.read_bytes()
            result = self.bash('apply_env_profile "$1" "$2"', config, SMALL_PROFILE)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(config.read_bytes(), once)
            text = once.decode("utf-8")
            for preserved in (
                "# Keep my custom installation", "BUILD_PORT=9876",
                "BUILD_IMAGE=my-existing-toolchain:custom", "BUILD_MAX_PROJECT_MB=300",
                "BUILD_RATE_PER_DEVICE_HOUR=7", "BUILD_RATE_PER_IP_HOUR=19",
                "BUILD_BURST_PER_DEVICE_MIN=15", "CUSTOM_SETTING=hello=world",
            ):
                self.assertIn(preserved + "\n", text)
            values = dict(line.split("=", 1) for line in text.splitlines() if line and not line.startswith("#"))
            self.assertEqual(values["BUILD_CONCURRENCY"], "1")
            self.assertEqual(values["BUILD_MEMORY"], "1g")
            self.assertEqual(values["BUILD_CPUS"], "1.5")
            self.assertEqual(values["BUILD_MAKE_JOBS"], "1")
            self.assertEqual(values["BUILD_TIMEOUT_SEC"], "300")
            self.assertEqual(values["BUILD_MAX_QUEUE"], "10")
            self.assertEqual(values["BUILD_CAS_MAX_MB"], "1024")
            self.assertEqual(values["BUILD_WORKSPACES_MAX_MB"], "1024")
            self.assertEqual(values["BUILD_MIN_FREE_RAM_MB"], "350")
            self.assertEqual(config.stat().st_mode & 0o777, before_stat.st_mode & 0o777)
            self.assertEqual(config.stat().st_uid, before_stat.st_uid)
            self.assertEqual(config.stat().st_gid, before_stat.st_gid)
            self.assertEqual(list(Path(directory).glob("*.tmp.*")), [])

    def test_new_default_profile_retains_300mb_and_unlimited_hourly_builds(self):
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "build.env"
            shutil.copyfile(DEFAULT_CONFIG, config)
            result = self.bash('apply_env_profile "$1" "$2"', config, SMALL_PROFILE)
            self.assertEqual(result.returncode, 0, result.stderr)
            text = config.read_text(encoding="utf-8")
            self.assertIn("BUILD_MAX_PROJECT_MB=300\n", text)
            self.assertIn("BUILD_RATE_PER_DEVICE_HOUR=0\n", text)
            self.assertIn("BUILD_RATE_PER_IP_HOUR=0\n", text)

    def preflight(self, rebuilding, docker_free, data_free):
        return self.bash(
            'disk_available_mb() { if [ "$1" = /docker ]; then printf "%s\\n" "$DOCKER_FREE"; '
            'else printf "%s\\n" "$DATA_FREE"; fi; }; '
            'DOCKER_FREE="$2"; DATA_FREE="$3"; '
            'preflight_build_resources "$1" /docker /data 2048 2',
            rebuilding, docker_free, data_free,
        )

    def test_first_image_build_stops_before_docker_when_disk_headroom_is_low(self):
        result = self.preflight(1, 8191, 20000)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("8192 MiB", result.stderr)
        self.assertIn("CPU 2", result.stdout)
        self.assertIn("RAM 2048 MiB", result.stdout)
        result = self.preflight(1, 8192, 20000)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_existing_image_update_does_not_require_full_rebuild_space(self):
        result = self.preflight(0, 1500, 1500)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("chỉ cập nhật entrypoint", result.stdout)
        result = self.preflight(0, 20000, 1023)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("1024 MiB", result.stderr)

    def test_masked_tunnel_token_does_not_call_cloudflared(self):
        result = self.bash(
            'cloudflared() { printf "UNEXPECTED_SERVICE_CHANGE\\n"; return 0; }; '
            'install_tunnel_service "eyJmasked***"'
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bị che", result.stderr)
        self.assertNotIn("UNEXPECTED_SERVICE_CHANGE", result.stdout + result.stderr)
        self.assertNotIn("eyJmasked", result.stdout + result.stderr)

    def test_tunnel_install_failure_preserves_exit_code_and_redacts_diagnostics(self):
        result = self.bash(
            'cloudflared() { '
            '[ "$1" = service ] && [ "$2" = install ] || { printf "UNEXPECTED_UNINSTALL\\n"; return 99; }; '
            'printf "service already installed; token=%s; other=eyJotherMock+Payload/123==\\n" "$3" >&2; '
            'return 17; }; '
            'install_tunnel_service "opaque-mock-token"'
        )
        self.assertEqual(result.returncode, 17)
        output = result.stdout + result.stderr
        self.assertIn("service already installed", output)
        self.assertIn("17", output)
        self.assertIn("[REDACTED]", output)
        self.assertNotIn("opaque-mock-token", output)
        self.assertNotIn("eyJotherMock", output)
        self.assertNotIn("Payload/123", output)
        self.assertNotIn("UNEXPECTED_UNINSTALL", output)
        self.assertNotIn("kiểm tra lại token", output)

    def test_full_tunnel_install_command_extracts_token_and_does_not_print_it(self):
        result = self.bash(
            'cloudflared() { '
            '[ "$#" = 3 ] && [ "$1" = service ] && [ "$2" = install ] '
            '&& [ "$3" = eyJmock+Payload/123=- ] || return 91; '
            'printf "installed with %s\\n" "$3"; }; '
            'install_tunnel_service "sudo cloudflared service install eyJmock+Payload/123=-"'
        )
        self.assertEqual(result.returncode, 0)
        self.assertIn("Đã cài dịch vụ", result.stdout)
        self.assertNotIn("eyJmock", result.stdout + result.stderr)

    def test_raw_tunnel_token_trims_pasted_whitespace(self):
        result = self.bash(
            'cloudflared() { [ "$3" = opaque-mock-token ] || return 91; }; '
            'install_tunnel_service $\' \\r\\nopaque-mock-token \\r\\n\''
        )
        self.assertEqual(result.returncode, 0)
        self.assertNotIn("opaque-mock-token", result.stdout + result.stderr)

    def test_tunnel_install_error_from_full_command_redacts_extracted_token(self):
        result = self.bash(
            'cloudflared() { printf "permission denied: %s\\n" "$3" >&2; return 5; }; '
            'install_tunnel_service "sudo cloudflared service install eyJmockFailure+Payload/123=="'
        )
        self.assertEqual(result.returncode, 5)
        self.assertIn("permission denied: [REDACTED]", result.stderr)
        self.assertNotIn("eyJmockFailure", result.stdout + result.stderr)
        self.assertNotIn("Payload/123", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
