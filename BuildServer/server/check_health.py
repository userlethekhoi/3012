"""Read-only, local systemd health check. No tokens or project data required."""
import json
import shutil
import sys
from http.client import HTTPConnection
from pathlib import Path


def warnings(health, disk_percent, ram_mb):
    problems = []
    if health.get("ok") is not True:
        problems.append("API unhealthy")
    if disk_percent >= 85:
        problems.append("disk usage >= 85%")
    if ram_mb < health["limits"]["minFreeRAMMB"]:
        problems.append("below configured RAM admission threshold")
    if health["queued"] >= 10:
        problems.append("at least 10 builds waiting")
    return problems


def check(port):
    conn = HTTPConnection("127.0.0.1", port, timeout=5)
    try:
        conn.request("GET", "/v1/health")
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError("health response status")
        health = json.loads(response.read(32768))
    finally:
        conn.close()
    disk = shutil.disk_usage("/var/lib/3012-build")
    percent = 100 * disk.used / disk.total
    available = next(int(line.split()[1]) // 1024 for line in
                     Path("/proc/meminfo").read_text().splitlines() if line.startswith("MemAvailable:"))
    issues = warnings(health, percent, available)
    print(f"disk={percent:.1f}% available={available}MiB queued={health['queued']} running={health['running']}")
    for issue in issues:
        print("<4>3012 build warning: " + issue, file=sys.stderr)
    return 1 if issues else 0


if __name__ == "__main__":
    try:
        sys.exit(check(int(sys.argv[1]) if len(sys.argv) > 1 else 8787))
    except Exception as error:
        print("<3>3012 health check failed: " + type(error).__name__, file=sys.stderr)
        sys.exit(2)
