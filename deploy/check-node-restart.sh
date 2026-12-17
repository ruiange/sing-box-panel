#!/usr/bin/env bash
set -euo pipefail

service=sing-box-panel
uid=$(id -u "$service")
systemctl start polkit.service

# Polkit accepts action details only from a trusted caller. Check as root
# while binding the subject to a process that belongs to the panel account.
setpriv --reuid="$service" --regid="$service" --init-groups -- sleep 30 &
subject_pid=$!
trap 'kill "$subject_pid" 2>/dev/null || :; wait "$subject_pid" 2>/dev/null || :' EXIT

units=(
    sing-box-panel-node.service
    sing-box-panel-xray.service
    sing-box-panel-openvpn.service
    sing-box-panel-mieru.service
    sing-box-panel-juicity.service
    sing-box-panel-trusttunnel.service
    sing-box-panel-masque.service
)

for ((attempt = 0; attempt < 5; attempt++)); do
    if subject_uid=$(awk '/^Uid:/ {print $2}' "/proc/$subject_pid/status" 2>/dev/null) &&
        [[ $subject_uid == "$uid" ]] &&
        start_time=$(awk '{print $22}' "/proc/$subject_pid/stat" 2>/dev/null) &&
        [[ $start_time =~ ^[0-9]+$ ]]; then
        all_ok=true
        for unit in "${units[@]}"; do
            if ! timeout 3 /usr/bin/pkcheck --action-id org.freedesktop.systemd1.manage-units \
                --process "$subject_pid,$start_time,$uid" \
                --detail unit "$unit" --detail verb restart >/dev/null; then
                all_ok=false
                break
            fi
        done
        if [[ $all_ok == true ]]; then
            exit 0
        fi
    fi
    sleep 1
done
exit 1
