#!/usr/bin/env bash
# Usage: ./build.sh [filter] [-p]    e.g. ./build.sh, ./build.sh left, ./build.sh all -p
# Set MATRIX=build-debug.yaml for USB-logging builds.
set -euo pipefail
cd "$(dirname "$0")"

# zmk-build-arm:stable (Zephyr 4.1.0, SDK 0.16.9); must match Zephyr in config/west.yml
image=zmkfirmware/zmk-build-arm@sha256:edb1c953438c6f720ddb79c3762f3972013b7fbbaf4fff3592fc869983e7afc5
matrix=${MATRIX:-build.yaml}
mkdir -p firmware

if ! docker info >/dev/null 2>&1; then
    trap 'colima stop' EXIT
    colima start
fi

docker run --rm -i \
    -v zmk-workspace:/work \
    -v "$PWD/config:/work/config:ro" \
    -v "$PWD/$matrix:/matrix.yaml:ro" \
    -v "$PWD/firmware:/firmware" \
    -w /work "$image" bash -s -- "${1:-all}" "${2:-}" <<'CONTAINER'
set -euo pipefail
filter=${1/#all/} pristine=${2:-}

[[ -d .west ]] || west init -l config
if ! cmp -s config/west.yml .west/built.yml; then
    west update -n -o=--depth=1
    cp config/west.yml .west/built.yml
fi
west zephyr-export >/dev/null

python3 - "$filter" >/tmp/targets <<'PY'
import sys, yaml
for t in yaml.safe_load(open("/matrix.yaml"))["include"]:
    shield = t.get("shield", "")
    name = t.get("artifact-name") or "-".join(filter(None, [shield.replace(" ", "+"), t["board"].replace("/", "_")]))
    if sys.argv[1] in name:
        print(t["board"], shield, t.get("snippet", ""), name, t.get("cmake-args", ""), sep="|")
PY
[[ -s /tmp/targets ]] || { echo "No matching targets" >&2; exit 1; }

build() {
    local dir=/work/.build/$4
    mkdir -p "$dir"
    # shellcheck disable=SC2086
    if west build -s zmk/app -d "$dir" -b "$1" $pristine -o=-j3 ${3:+-S "$3"} -- \
        -DZMK_CONFIG=/work/config ${2:+-DSHIELD="$2"} $5 >"/tmp/$4.log" 2>&1; then
        cp "$dir/zephyr/zmk.uf2" "/firmware/$4.uf2"
        echo "ok     firmware/$4.uf2"
    else
        cat "/tmp/$4.log" >&2
        echo "FAILED $4" >&2
        return 1
    fi
}

pids=()
while IFS='|' read -r board shield snippet name args; do
    build "$board" "$shield" "$snippet" "$name" "$args" </dev/null &
    pids+=($!)
done </tmp/targets
status=0
for pid in "${pids[@]}"; do wait "$pid" || status=1; done
exit $status
CONTAINER
