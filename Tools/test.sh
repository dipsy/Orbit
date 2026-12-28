#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
python3 Tools/setup.py
# Keep the disposable VNC and SSH password on one simulator keyboard layout.
ORBIT_FIXTURE_PASSWORD="$(python3 -c 'import secrets; print(10000000 + secrets.randbelow(90000000))')"
export ORBIT_FIXTURE_PASSWORD
export TEST_RUNNER_ORBIT_FIXTURE_PASSWORD="$ORBIT_FIXTURE_PASSWORD"
export TEST_RUNNER_ORBIT_FIXTURE_WIDE="${ORBIT_FIXTURE_WIDE:-0}"
if [ -z "${SIMULATOR_ID:-}" ]; then
    SIMULATOR_ID=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
phones = [d for group in json.load(sys.stdin)["devices"].values() for d in group if d["name"].startswith("iPhone")]
print(next((d for d in phones if d["state"] == "Booted"), phones[0])["udid"])')
fi
if [ -n "${ORBIT_DUO_POSE:-}" ]; then
    case "$ORBIT_DUO_POSE" in
        closed|open) ;;
        *) echo "Choose closed or open for ORBIT_DUO_POSE." >&2; exit 2 ;;
    esac
    export TEST_RUNNER_ORBIT_DUO_POSE="$ORBIT_DUO_POSE"
fi
fixture=.build/fixture
derived=.build/Derived
if [[ "${ORBIT_DUO_POSE:-}" == open ]]; then
    fixture=.build/open-fixture
    derived=.build/Validation
fi
xcrun swiftc Packages/rootshell-vnc/Sources/rootshellVNC/Views/RemoteViewportState.swift \
    Tools/ViewportChecks.swift -o "${fixture}-viewport"
"${fixture}-viewport"
uv venv --allow-existing "$fixture"
uv pip install --python "$fixture/bin/python" "asyncssh>=2.20,<3" "pycryptodome>=3.20,<4"
"$fixture/bin/python" Tools/loopback.py >"$fixture.log" 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
for i in {1..80}; do
    grep -q "listening on loopback" "$fixture.log" && break
    kill -0 "$server" 2>/dev/null || { cat "$fixture.log"; exit 1; }
    sleep 0.1
done
grep -q "listening on loopback" "$fixture.log" || { cat "$fixture.log"; exit 1; }
TEST_RUNNER_ORBIT_LOOPBACK=1 xcodebuild -project Orbit.xcodeproj -scheme Orbit \
    -destination "platform=iOS Simulator,id=$SIMULATOR_ID" \
    -derivedDataPath "$derived" -parallel-testing-enabled NO -jobs 8 test "$@"
