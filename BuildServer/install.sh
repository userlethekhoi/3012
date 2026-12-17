#!/usr/bin/env bash
# 3012 Theos Build & Sync Relay Server — one-command installer / fast updater for Ubuntu 22.04 / 24.04 (x86_64).
#
#   curl -fsSL https://raw.githubusercontent.com/userlethekhoi/3012/main/BuildServer/install.sh | sudo bash
#
# Flags / Env:
#   --rebuild-image / FORCE_REBUILD=1 : rebuild 3012-theos-builder Docker image from scratch
#   --small-vps : apply the 2 GB RAM resource profile, including existing installations
#   --source-dir <checkout-or-BuildServer> : install local source without fetching GitHub

say()  { printf '\033[1;32m[3012]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[3012]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[3012] %s\033[0m\n' "$*" >&2; exit 1; }

redact_tunnel_output() {
    # Use stdin so neither the token nor raw diagnostics enter Python's argv or a file.
    printf '%s\0%s' "$1" "$2" | python3 -c '
import re
import sys

token, _, output = sys.stdin.read().partition("\0")
if token:
    output = output.replace(token, "[REDACTED]")
output = re.sub(r"eyJ[A-Za-z0-9_./+=-]+", "[REDACTED]", output)
sys.stdout.write(output)
if output and not output.endswith("\n"):
    sys.stdout.write("\n")
'
}

install_tunnel_service() {
    local token_input="$1" tunnel_token install_output install_status
    # The dashboard's hidden text is not a usable token. Reject before changing services.
    if [[ "$token_input" == *'*'* ]]; then
        printf '[3012] Token đang bị che bằng dấu *. Hãy dùng nút Copy của Cloudflare để lấy token/câu lệnh đầy đủ; chưa thay đổi dịch vụ tunnel.\n' >&2
        return 1
    fi
    token_input="${token_input#"${token_input%%[![:space:]]*}"}"
    token_input="${token_input%"${token_input##*[![:space:]]}"}"
    # Accept either the raw token or the dashboard's full service-install command.
    if [[ "$token_input" =~ (eyJ[A-Za-z0-9_./+=-]+) ]]; then
        tunnel_token="${BASH_REMATCH[1]}"
    else
        tunnel_token="$token_input"
    fi
    if [ -z "$tunnel_token" ]; then
        printf '[3012] Chưa nhập token; chưa thay đổi dịch vụ tunnel.\n' >&2
        return 1
    fi
    # Do not uninstall an existing service just to attempt installation. On conflict,
    # retain its configuration and show cloudflared's original error below.
    if install_output=$(cloudflared service install "$tunnel_token" 2>&1); then
        say "Đã cài dịch vụ Cloudflare Tunnel."
        return 0
    else
        install_status=$?
        printf '[3012] cloudflared service install thất bại (mã thoát %s). Chi tiết đã ẩn token:\n' "$install_status" >&2
        redact_tunnel_output "$tunnel_token" "$install_output" >&2
        return "$install_status"
    fi
}

resolve_local_build_source() {
    local candidate="$1" required
    [ -d "$candidate" ] || die "Thư mục --source-dir không tồn tại: $candidate"
    candidate=$(cd "$candidate" && pwd -P)
    if [ -d "$candidate/BuildServer" ]; then
        candidate="$candidate/BuildServer"
    fi
    for required in server/build_server.py image/Dockerfile image/entrypoint.sh \
                    config/3012-build.env.example config/3012-build.small-vps.env \
                    systemd/3012-build.service; do
        [ -f "$candidate/$required" ] || die "Source local thiếu BuildServer/$required: $candidate"
    done
    printf '%s\n' "$candidate"
}

copy_local_build_source() {
    python3 - "$1" "$2" <<'PY'
import os
import shutil
import sys
import tempfile
from pathlib import Path

source = Path(sys.argv[1]).resolve()
destination = Path(sys.argv[2]).resolve()
if source == destination:
    sys.exit(0)
if source in destination.parents or destination in source.parents:
    sys.exit("[3012] Không thể chép source vào thư mục con của chính source.")
destination.parent.mkdir(parents=True, exist_ok=True)
stage = Path(tempfile.mkdtemp(prefix=".buildserver-stage-", dir=str(destination.parent)))
backup = None
try:
    staged_copy = stage / "copy"
    shutil.copytree(source, staged_copy, symlinks=True)
    if destination.exists() or destination.is_symlink():
        backup = stage / "old"
        os.replace(destination, backup)
    os.replace(staged_copy, destination)
except BaseException:
    if backup is not None and (backup.exists() or backup.is_symlink()) and not (destination.exists() or destination.is_symlink()):
        try:
            os.replace(backup, destination)
        except OSError:
            pass
    raise
finally:
    shutil.rmtree(stage, ignore_errors=True)
PY
}

use_small_vps_profile() {
    local requested="$1" existing_config="$2" total_ram_mb="$3"
    [ "$requested" = "1" ] && return 0
    [ "$existing_config" = "0" ] || return 1
    [[ "$total_ram_mb" =~ ^[0-9]+$ ]] || return 1
    [ "$total_ram_mb" -gt 0 ] && [ "$total_ram_mb" -le 3072 ]
}

apply_env_profile() {
    local env_path="$1" profile_path="$2" temporary_path
    [ -s "$profile_path" ] || die "Không tìm thấy resource profile: $profile_path"
    temporary_path=$(mktemp "${env_path}.tmp.XXXXXX")
    # Replace only keys declared by the selected profile, keeping other settings/comments.
    if ! awk -F= '
        FNR == NR {
            if ($0 ~ /^[A-Z0-9_]+=/) {
                keys[++count] = $1
                values[$1] = substr($0, index($0, "=") + 1)
            }
            next
        }
        $1 in values {
            if (!seen[$1]++) print $1 "=" values[$1]
            next
        }
        { print }
        END {
            for (i = 1; i <= count; i++)
                if (!seen[keys[i]]) print keys[i] "=" values[keys[i]]
        }
    ' "$profile_path" "$env_path" > "$temporary_path"; then
        rm -f "$temporary_path"
        die "Không thể áp resource profile vào $env_path"
    fi
    chmod --reference="$env_path" "$temporary_path"
    chown --reference="$env_path" "$temporary_path"
    mv -f "$temporary_path" "$env_path"
}

disk_available_mb() {
    df -Pm "$1" | awk 'NR == 2 { print $4 }'
}

preflight_build_resources() {
    local rebuilding="$1" docker_root="$2" data_parent="$3" total_ram_mb="$4" cpu_count="$5"
    local docker_free_mb data_free_mb
    docker_free_mb=$(disk_available_mb "$docker_root")
    data_free_mb=$(disk_available_mb "$data_parent")
    [[ "$docker_free_mb" =~ ^[0-9]+$ && "$data_free_mb" =~ ^[0-9]+$ ]] \
        || die "Không đọc được dung lượng trống của Docker/data directory."
    say "Preflight: CPU ${cpu_count} luồng • RAM ${total_ram_mb} MiB • Docker trống ${docker_free_mb} MiB ($docker_root) • Dữ liệu trống ${data_free_mb} MiB ($data_parent)."
    if [ "$rebuilding" = "1" ] && [ "$docker_free_mb" -lt 8192 ]; then
        # Dockerfile downloads LLVM and two iOS SDKs on top of Ubuntu/build tools.
        # Archives, extracted SDKs and intermediate layers coexist during the first build.
        # 8 GiB is an installer headroom floor, not a measured image size/guarantee.
        die "Không đủ đĩa để build image Theos: cần tối thiểu 8192 MiB trống tại $docker_root (hiện ${docker_free_mb} MiB). Ubuntu + compiler LLVM + hai iOS SDK và các layer/tệp tải tạm cùng chiếm đĩa; hãy giải phóng hoặc mở rộng đĩa rồi chạy lại."
    fi
    if [ "$data_free_mb" -lt 1024 ]; then
        die "Thư mục dữ liệu chỉ còn ${data_free_mb} MiB trống; cần ít nhất 1024 MiB dự phòng trước khi cài/cập nhật build server."
    fi
    if [ "$rebuilding" != "1" ] && [ "$docker_free_mb" -lt 2048 ]; then
        warn "Docker còn dưới 2048 MiB trống. Lần này chỉ cập nhật entrypoint; cần dọn đĩa trước khi rebuild toàn bộ toolchain."
    fi
}

main() {
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
export NEEDRESTART_MODE=a

REBUILD_IMAGE="${FORCE_REBUILD:-0}"
SMALL_VPS_REQUESTED=0
LOCAL_SOURCE_INPUT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --rebuild-image) REBUILD_IMAGE=1; shift ;;
        --small-vps) SMALL_VPS_REQUESTED=1; shift ;;
        --source-dir)
            [ "$#" -ge 2 ] && [ -n "$2" ] || die "--source-dir cần đường dẫn checkout hoặc thư mục BuildServer."
            LOCAL_SOURCE_INPUT="$2"
            shift 2
            ;;
        *) die "Tham số không hợp lệ: $1 (hỗ trợ: --rebuild-image, --small-vps, --source-dir <dir>)" ;;
    esac
done

REPO_URL="${REPO_URL:-https://github.com/userlethekhoi/3012.git}"
BRANCH="${BRANCH:-main}"
INSTALL_DIR=/opt/3012-build
DATA_DIR=/var/lib/3012-build
ENV_FILE=/etc/3012-build.env
SERVICE=3012-build
SVC_USER=b3012
IMAGE=3012-theos-builder:latest

[ "$(id -u)" -eq 0 ] || die "Hãy chạy bằng quyền root (sudo)."
[ "$(uname -m)" = "x86_64" ] || die "Hiện chỉ hỗ trợ VPS x86_64."
. /etc/os-release
[ "${ID:-}" = "ubuntu" ] || die "Hiện chỉ hỗ trợ Ubuntu 22.04 / 24.04."
LOCAL_BUILD_SOURCE=""
if [ -n "$LOCAL_SOURCE_INPUT" ]; then
    LOCAL_BUILD_SOURCE=$(resolve_local_build_source "$LOCAL_SOURCE_INPUT")
fi
HOST_RAM_MB=$(awk '/^MemTotal:/ { printf "%d\n", $2 / 1024; found=1; exit } END { if (!found) print 0 }' /proc/meminfo)
HOST_CPU_COUNT=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf '1')
EXISTING_CONFIG=0
[ ! -f "$ENV_FILE" ] || EXISTING_CONFIG=1
SMALL_VPS_ACTIVE=0
if use_small_vps_profile "$SMALL_VPS_REQUESTED" "$EXISTING_CONFIG" "$HOST_RAM_MB"; then
    SMALL_VPS_ACTIVE=1
fi

say "1/6 Kiểm tra gói cần thiết (git, python3, curl)..."
if ! command -v git >/dev/null 2>&1 || ! command -v python3 >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
    apt-get update -qq
    NEEDRESTART_MODE=a DEBIAN_FRONTEND=noninteractive apt-get install -y -qq -o Dpkg::Options::="--force-confold" git python3 curl ca-certificates </dev/null >/dev/null
fi

if ! command -v docker >/dev/null 2>&1; then
    say "Docker chưa có — đang cài Docker Engine..."
    curl -fsSL https://get.docker.com | sh
fi
systemctl is-active --quiet docker || systemctl start docker
DOCKER_ROOT=$(docker info --format '{{.DockerRootDir}}')
[ -n "$DOCKER_ROOT" ] && [ -d "$DOCKER_ROOT" ] || die "Không xác định được Docker Root Dir. Kiểm tra docker info."
NEEDS_IMAGE_BUILD="$REBUILD_IMAGE"
if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    NEEDS_IMAGE_BUILD=1
fi
preflight_build_resources "$NEEDS_IMAGE_BUILD" "$DOCKER_ROOT" "$(dirname "$DATA_DIR")" "$HOST_RAM_MB" "$HOST_CPU_COUNT"
if [ "$SMALL_VPS_ACTIVE" = "1" ]; then
    say "Sẽ áp profile VPS nhỏ: 1 build/lần, make -j1, tối đa 1 GiB RAM/build. Thời gian và mức RAM thực tế còn tùy dự án."
fi

say "2/6 Chuẩn bị mã nguồn build & sync server tại $INSTALL_DIR ..."
mkdir -p "$INSTALL_DIR"
if [ -n "$LOCAL_BUILD_SOURCE" ]; then
    say "Dùng source local: $LOCAL_BUILD_SOURCE"
    copy_local_build_source "$LOCAL_BUILD_SOURCE" "$INSTALL_DIR/src/BuildServer"
elif [ -d "$INSTALL_DIR/src/.git" ]; then
    git -C "$INSTALL_DIR/src" fetch -q --depth 1 origin "$BRANCH"
    git -C "$INSTALL_DIR/src" reset -q --hard FETCH_HEAD
else
    rm -rf "$INSTALL_DIR/src"
    git clone -q --depth 1 --branch "$BRANCH" --filter=blob:none --sparse "$REPO_URL" "$INSTALL_DIR/src"
    git -C "$INSTALL_DIR/src" sparse-checkout set BuildServer
fi
chmod -R a+rX "$INSTALL_DIR"

say "3/6 Kiểm tra user hệ thống '$SVC_USER'..."
if ! id "$SVC_USER" >/dev/null 2>&1; then
    useradd --system --home-dir "$DATA_DIR" --shell /usr/sbin/nologin "$SVC_USER"
fi
usermod -aG docker "$SVC_USER"
mkdir -p "$DATA_DIR/artifacts" "$DATA_DIR/queue" "$DATA_DIR/cas" "$DATA_DIR/cas/tmp" "$DATA_DIR/workspaces" "$DATA_DIR/stages" "$DATA_DIR/.docker"
chown -R "$SVC_USER:$SVC_USER" "$DATA_DIR"
chmod 700 "$DATA_DIR"

if [ "$NEEDS_IMAGE_BUILD" = "1" ]; then
    say "4/6 Build Docker image Theos (lần đầu khoảng 5-10 phút)..."
    docker build --pull -t "$IMAGE" "$INSTALL_DIR/src/BuildServer/image"
    docker tag "$IMAGE" "${IMAGE}-base"
    docker image prune -f >/dev/null 2>&1 || true
else
    say "4/6 Docker image $IMAGE đã có sẵn — cập nhật nhanh entrypoint.sh (<2 giây)..."
    if ! docker image inspect "${IMAGE}-base" >/dev/null 2>&1; then
        docker tag "$IMAGE" "${IMAGE}-base"
    fi
    (
        TMP_DF=$(mktemp)
        trap 'rm -f "$TMP_DF"' EXIT
        cat > "$TMP_DF" <<EOF
FROM ${IMAGE}-base
USER root
COPY entrypoint.sh /usr/local/bin/3012-build
RUN chmod 755 /usr/local/bin/3012-build
USER 1000:1000
EOF
        docker build -q -t "$IMAGE" -f "$TMP_DF" "$INSTALL_DIR/src/BuildServer/image" >/dev/null
    )
    docker image prune -f >/dev/null 2>&1 || true
fi

say "5/6 Cấu hình và khởi động lại dịch vụ systemd..."
if [ ! -f "$ENV_FILE" ]; then
    install -m 644 "$INSTALL_DIR/src/BuildServer/config/3012-build.env.example" "$ENV_FILE"
else
    sed -i -E \
        -e 's/^BUILD_RATE_PER_DEVICE_HOUR=(20|60)[[:space:]]*$/BUILD_RATE_PER_DEVICE_HOUR=0/' \
        -e 's/^BUILD_RATE_PER_IP_HOUR=(40|120)[[:space:]]*$/BUILD_RATE_PER_IP_HOUR=0/' \
        "$ENV_FILE"
    while IFS='=' read -r k v || [ -n "$k" ]; do
        [[ "$k" =~ ^[A-Z0-9_]+$ ]] || continue
        if ! grep -qE "^${k}=" "$ENV_FILE" 2>/dev/null; then
            if [ -s "$ENV_FILE" ] && [ "$(tail -c 1 "$ENV_FILE" | wc -l)" -eq 0 ]; then
                printf '\n' >> "$ENV_FILE"
            fi
            printf '%s=%s\n' "$k" "$v" >> "$ENV_FILE"
        fi
    done < "$INSTALL_DIR/src/BuildServer/config/3012-build.env.example"
fi
if [ "$SMALL_VPS_ACTIVE" = "1" ]; then
    apply_env_profile "$ENV_FILE" "$INSTALL_DIR/src/BuildServer/config/3012-build.small-vps.env"
    say "Đã áp resource profile VPS nhỏ vào $ENV_FILE; giữ nguyên URL/port, giới hạn dự án và các cấu hình ngoài profile."
fi
BUILD_PORT=$(grep -E '^BUILD_PORT=' "$ENV_FILE" | tail -n 1 | cut -d= -f2 | tr -dc '0-9' || true)
BUILD_PORT="${BUILD_PORT:-8787}"

install -m 644 "$INSTALL_DIR/src/BuildServer/systemd/3012-build.service" "/etc/systemd/system/$SERVICE.service"
install -m 644 "$INSTALL_DIR/src/BuildServer/systemd/3012-monitor.timer" /etc/systemd/system/3012-monitor.timer
sed "s/^Environment=BUILD_PORT=.*/Environment=BUILD_PORT=$BUILD_PORT/" \
    "$INSTALL_DIR/src/BuildServer/systemd/3012-monitor.service" > /etc/systemd/system/3012-monitor.service
systemctl daemon-reload
systemctl enable -q --now 3012-monitor.timer
systemctl enable -q "$SERVICE"
systemctl restart "$SERVICE"

for _ in $(seq 1 15); do
    if curl -fsS "http://127.0.0.1:${BUILD_PORT}/v1/health" >/dev/null 2>&1; then break; fi
    sleep 1
done
curl -fsS "http://127.0.0.1:${BUILD_PORT}/v1/health" >/dev/null 2>&1 \
    || die "Build server chưa chạy trên cổng ${BUILD_PORT}. Xem log: journalctl -u $SERVICE -n 50"
say "Build & Sync Relay Server đang chạy tại 127.0.0.1:${BUILD_PORT} (chỉ nội bộ)."

say "6/6 Cloudflare Tunnel..."
if ! command -v cloudflared >/dev/null 2>&1; then
    (
        TMP_DEB_DIR="$(mktemp -d)"
        trap 'rm -rf "$TMP_DEB_DIR"' EXIT
        chmod 700 "$TMP_DEB_DIR"
        curl -fsSL -o "$TMP_DEB_DIR/cloudflared.deb" \
            https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb
        dpkg -i "$TMP_DEB_DIR/cloudflared.deb" >/dev/null
    )
fi

if systemctl is-active --quiet cloudflared 2>/dev/null; then
    say "cloudflared đã chạy sẵn — giữ nguyên cấu hình hiện tại."
else
    TOKEN="${CF_TUNNEL_TOKEN:-}"
    if [ -z "$TOKEN" ] && [ -r /dev/tty ]; then
        printf '\033[1;36m[3012]\033[0m Dán Cloudflare Tunnel Token hoặc cả câu lệnh install (ký tự sẽ được ẩn, Enter để bỏ qua): ' > /dev/tty
        read -rs TOKEN < /dev/tty || true
        printf '\n' > /dev/tty
    fi
    if [ -n "$TOKEN" ]; then
        install_tunnel_service "$TOKEN" \
            || die "Chưa cài được tunnel. Xem nguyên nhân cloudflared ở trên; build server nội bộ vẫn chạy."
        unset TOKEN
    else
        warn "Bỏ qua tunnel. Chạy lại script này khi đã có token."
    fi
fi

cat <<EOF

────────────────────────────────────────────────────────────
 3012 Build & Sync Relay Server đã sẵn sàng!

 Cloudflare Public Hostname -> Service: HTTP localhost:${BUILD_PORT}

 Các Endpoint đang hoạt động:
   - Health check   : https://build.<domain>/v1/health
   - Theos Compiler : POST https://build.<domain>/v1/builds
   - PC Sync Relay  : wss://build.<domain>/v1/sync  (Zero-Knowledge AES-256-GCM)
   - PC Script 1-line: https://build.<domain>/sync.mjs

 Quản lý nhanh:
   - Trạng thái : systemctl status $SERVICE
   - Log        : journalctl -u $SERVICE -f
   - Rebuild Docker (khi cần cập nhật SDK mới):
       curl -fsSL https://raw.githubusercontent.com/userlethekhoi/3012/main/BuildServer/install.sh | sudo bash -s -- --rebuild-image
   - Áp profile VPS 2 GB RAM cho bản cài hiện có:
       curl -fsSL https://raw.githubusercontent.com/userlethekhoi/3012/main/BuildServer/install.sh | sudo bash -s -- --small-vps
────────────────────────────────────────────────────────────
EOF
}

# Sourcing exposes the pure profile/preflight helpers for tests without installing.
# bash via stdin (curl | bash) has no BASH_SOURCE entry and still runs main.
if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
    main "$@"
fi
