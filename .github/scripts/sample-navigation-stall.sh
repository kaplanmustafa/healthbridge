#!/usr/bin/env bash
# Diagnostic watcher for the existing isolated, synthetic GitHub-hosted test.
# It never reads app files, process environment, HTTP traffic or health data.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == macOS ]] || exit 2
[[ $# -eq 3 ]] || exit 2
device="$1"
log="$2"
out="$3"
[[ "$device" =~ ^[0-9A-Fa-f-]{36}$ && -f "$log" ]] || exit 2
# Never inspect a process outside the exact freshly erased simulator.
prefix="$HOME/Library/Developer/CoreSimulator/Devices/$device/data/Containers/Bundle/Application/"

# CI has a 50-minute cap; stop this watcher even if it outlives xcodebuild.
# Capture once at the first idle-notification timeout, before XCTest kills the app.
for ((poll=0; poll<600; poll++)); do
    if grep -Fq 'App event loop idle notification not received' "$log"; then
        mkdir -p "$out"
        for ((attempt=0; attempt<6; attempt++)); do
            while IFS= read -r pid; do
                [[ "$pid" =~ ^[0-9]+$ ]] || continue
                command_line="$(/bin/ps -p "$pid" -o command= 2>/dev/null || true)"
                case "$command_line" in
                    "$prefix"*/HealthBridge.app/HealthBridge|"$prefix"*/HealthBridge.app/HealthBridge' '*)
                        # Stack symbols only. Do not print the process command line.
                        if /usr/bin/sample "$pid" 3 10 -file "$out/HealthBridge-stack.txt" >"$out/sampler-status.txt" 2>&1; then
                            exit 0
                        fi
                        echo 'Sampling failed on the matched simulator process.' >> "$out/sampler-status.txt"
                        exit 0
                        ;;
                esac
            done < <(/usr/bin/pgrep -x HealthBridge || true)
            sleep 2
        done
        printf '%s\n' 'Idle timeout observed, but no matching app process in the isolated simulator remained.' > "$out/sampler-status.txt"
        exit 0
    fi
    sleep 5
done
