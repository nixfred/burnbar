#!/usr/bin/env bash
# Install the ollama-meter proxy on the box that runs Ollama, from here.
#
#   ./nano/install.sh [--jetson] [ssh-host]      (default: nano)
#
# Needs passwordless sudo on the target. Idempotent; re-run to update.
# Jetson-specific tuning (1 GiB vm.min_free_kbytes sysctl and
# OLLAMA_NUM_PARALLEL=1) is applied only when /etc/nv_tegra_release exists on
# the target or --jetson is passed.
#
# Rollback on the target:
#   sudo systemctl disable --now ollama-meter
#   sudo rm -f /etc/systemd/system/ollama-meter.service /etc/systemd/system/ollama.service.d/zz-burnbar.conf \
#              /etc/sysctl.d/90-burnbar-ollama.conf
#   sudo systemctl daemon-reload && sudo systemctl restart ollama

set -euo pipefail

jetson=0
host=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --jetson)
      jetson=1
      shift
      ;;
    -h|--help)
      echo "usage: $0 [--jetson] [ssh-host]" >&2
      exit 0
      ;;
    --)
      shift
      if [ "$#" -gt 0 ]; then
        host="$1"
        shift
      fi
      break
      ;;
    -*)
      echo "error: invalid option or ssh host starting with '-': $1" >&2
      exit 2
      ;;
    *)
      if [ -n "$host" ]; then
        echo "error: unexpected extra argument: $1" >&2
        exit 2
      fi
      host="$1"
      shift
      ;;
  esac
done

host="${host:-nano}"
case "$host" in
  -*|"")
    echo "error: ssh host must not be empty or start with '-': $host" >&2
    exit 2
    ;;
esac
if printf '%s' "$host" | LC_ALL=C grep -q '[[:space:][:cntrl:]]'; then
  echo "error: ssh host must be one printable word" >&2
  exit 2
fi

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

tar -C "$here" -cf - \
  ollama-meter.py \
  ollama-meter.service \
  ollama.service.d-burnbar.conf \
  sysctl-burnbar-ollama.conf \
| ssh -- "$host" 'jetson='"$jetson"'; set -eu
  tmp=$(mktemp -d)
  trap '\''rm -rf "$tmp"'\'' EXIT
  chmod 700 "$tmp"
  tar -C "$tmp" -xf -
  sudo -n install -d -m 755 /usr/local/lib/burnbar /etc/systemd/system/ollama.service.d
  sudo -n install -m 644 "$tmp/ollama-meter.py" /usr/local/lib/burnbar/ollama-meter.py
  sudo -n install -m 644 "$tmp/ollama-meter.service" /etc/systemd/system/ollama-meter.service
  if [ "$jetson" = 1 ] || [ -f /etc/nv_tegra_release ]; then
    sudo -n install -m 644 "$tmp/ollama.service.d-burnbar.conf" /etc/systemd/system/ollama.service.d/zz-burnbar.conf
    sudo -n install -D -m 644 "$tmp/sysctl-burnbar-ollama.conf" /etc/sysctl.d/90-burnbar-ollama.conf
    sudo -n sysctl -q -p /etc/sysctl.d/90-burnbar-ollama.conf
  else
    grep -v "OLLAMA_NUM_PARALLEL" "$tmp/ollama.service.d-burnbar.conf" > "$tmp/ollama.dropin"
    sudo -n install -m 644 "$tmp/ollama.dropin" /etc/systemd/system/ollama.service.d/zz-burnbar.conf
  fi
  sudo -n systemctl daemon-reload
  sudo -n systemctl restart ollama
  sudo -n systemctl enable --now ollama-meter
  sudo -n systemctl restart ollama-meter
  sleep 2
  systemctl is-active ollama ollama-meter
  ss -tln | grep -E ":1143[45] " || true'
echo "meter journal: ssh -- $host journalctl -u ollama-meter -f"
