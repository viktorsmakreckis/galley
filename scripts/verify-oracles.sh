#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

MODE="full"
TRIALS=5
REPORT_PATH="$REPO_ROOT/.build/oracle-report.json"
SCREENSHOTS_DIR="$REPO_ROOT/.build/oracle-screenshots"

usage() {
    cat <<'EOF'
Usage: scripts/verify-oracles.sh [options]

Build Release Galley.app, execute all six non-negotiable acceptance oracles,
run TSan and ASan gates, capture final review screenshots, and emit an
auditable JSON report at .build/oracle-report.json.

Options:
  --headless-ci            Headless CI mode for runners lacking TCC Accessibility/GUI or bare-metal perf isolation
  --trials <N>             Trial sweeps for xctrace-audit.sh in full mode (default: 5)
  --output <path>          Report JSON output path (default: .build/oracle-report.json)
  --screenshots-dir <dir>  Directory for PNG screenshots (default: .build/oracle-screenshots)
  -h, --help               Show this help
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --headless-ci)
            MODE="headless_ci"
            shift
            ;;
        --trials)
            TRIALS="${2:?Missing value for --trials}"
            shift 2
            ;;
        --trials=*)
            TRIALS="${1#*=}"
            shift
            ;;
        --output)
            REPORT_PATH="${2:?Missing value for --output}"
            shift 2
            ;;
        --screenshots-dir)
            SCREENSHOTS_DIR="${2:?Missing value for --screenshots-dir}"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if ! [[ "$TRIALS" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid --trials value '$TRIALS': expected positive integer" >&2
    exit 2
fi

cd "$REPO_ROOT"

RUN_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/galley-verify-oracles.XXXXXX")"
RESULTS_DIR="$RUN_TMP_DIR/results"
mkdir -p "$RESULTS_DIR" "$SCREENSHOTS_DIR"

AX_APP_PID=""
cleanup() {
    if [[ -n "$AX_APP_PID" ]] && kill -0 "$AX_APP_PID" 2>/dev/null; then
        kill -TERM "$AX_APP_PID" 2>/dev/null || true
        sleep 0.2
        kill -KILL "$AX_APP_PID" 2>/dev/null || true
        wait "$AX_APP_PID" 2>/dev/null || true
    fi
    rm -rf "$RUN_TMP_DIR"
}
trap cleanup EXIT INT TERM

APP_BIN="./.build/release/Galley.app/Contents/MacOS/GalleyApp"
XCTRACE_JSON="$REPO_ROOT/.build/xctrace-summary.json"
XCTRACE_MD="$REPO_ROOT/.build/xctrace-summary.md"

run_step() {
    local step_id="$1"
    shift
    local out_file="$RESULTS_DIR/${step_id}.log"
    local rc_file="$RESULTS_DIR/${step_id}.rc"
    echo "[verify-oracles] Running $step_id..."
    set +e
    "$@" > "$out_file" 2>&1
    local rc=$?
    set -e
    printf '%d\n' "$rc" > "$rc_file"
    if [[ "$rc" -ne 0 ]]; then
        echo "[verify-oracles] FAILED $step_id (exit=$rc)" >&2
        tail -n 40 "$out_file" >&2 || true
    else
        echo "[verify-oracles] OK $step_id"
    fi
}

check_galley_core_no_appkit() {
    if grep -rnE '^\s*import\s+(AppKit|Cocoa)\b' Sources/GalleyCore; then
        echo "GalleyCore must not import AppKit or Cocoa" >&2
        return 1
    fi
    local bin_dir
    bin_dir="$(swift build -c release --show-bin-path)"
    local found=0
    while IFS= read -r obj; do
        found=1
        if otool -L "$obj" | grep -iqE 'AppKit|Cocoa'; then
            echo "GalleyCore links AppKit or Cocoa: $obj" >&2
            return 1
        fi
        if otool -l "$obj" | grep -iqE 'AppKit|Cocoa'; then
            echo "GalleyCore references AppKit or Cocoa linker flags: $obj" >&2
            return 1
        fi
    done < <(find "$bin_dir" \( -path '*GalleyCore*.build/*.o' -o -name 'GalleyCore.o' -o -name 'libGalleyCore.a' \))
    if [[ "$found" -ne 1 ]]; then
        echo "No GalleyCore objects found under $bin_dir" >&2
        return 1
    fi
    echo "galley_core_zero_appkit=true"
}

run_live_ax_inspect() {
    local app_log="$RUN_TMP_DIR/ax-app.log"
    "$APP_BIN" \
        --open .build/test-corpus/markdown/showcase_sample.md \
        --mode mono \
        --hold-seconds 20 > "$app_log" 2>&1 &
    AX_APP_PID=$!

    local ready=0
    for _ in $(seq 1 150); do
        if ! kill -0 "$AX_APP_PID" 2>/dev/null; then
            echo "GalleyApp exited prematurely before AX inspection" >&2
            cat "$app_log" >&2 || true
            AX_APP_PID=""
            return 1
        fi
        if grep -q "ready pid=" "$app_log" 2>/dev/null; then
            ready=1
            break
        fi
        sleep 0.1
    done
    if [[ "$ready" -ne 1 ]]; then
        echo "Timed out waiting for GalleyApp ready pid=" >&2
        cat "$app_log" >&2 || true
        kill -TERM "$AX_APP_PID" 2>/dev/null || true
        wait "$AX_APP_PID" 2>/dev/null || true
        AX_APP_PID=""
        return 1
    fi

    local ax_rc=0
    swift "$REPO_ROOT/scripts/ax-inspect.swift" "$AX_APP_PID" --json --assert-clean-prose --timeout 5 || ax_rc=$?

    kill -TERM "$AX_APP_PID" 2>/dev/null || true
    for _ in $(seq 1 30); do
        if ! kill -0 "$AX_APP_PID" 2>/dev/null; then
            break
        fi
        sleep 0.1
    done
    if kill -0 "$AX_APP_PID" 2>/dev/null; then
        kill -KILL "$AX_APP_PID" 2>/dev/null || true
    fi
    wait "$AX_APP_PID" 2>/dev/null || true
    AX_APP_PID=""
    return "$ax_rc"
}

run_step "preflight_corpus" python3 "$REPO_ROOT/scripts/generate-corpus.py"
run_step "preflight_build_release_app" "$REPO_ROOT/scripts/build-app.sh" release
run_step "preflight_codesign" codesign --verify --strict "$REPO_ROOT/.build/release/Galley.app"
run_step "preflight_galleycore_no_appkit" check_galley_core_no_appkit
run_step "unit_oracles_tests" swift test --filter OraclesTests

run_step "oracle1_tests" swift test -c release --filter "CodecLiveTests|SlowSaveTests|FileLifecycleTests|VersionChoiceTests|OraclesTests/testOracle1LosslessGitEndToEndFlow"
run_step "oracle1_live_probe" "$APP_BIN" --open .build/test-corpus/markdown/showcase_sample.md --live-probe --smoke-exit
run_step "oracle1_chrome_probe" "$APP_BIN" --open .build/test-corpus/git_torture --chrome-live-probe --smoke-exit

run_step "oracle2_tests" swift test -c release --filter "SyntaxLiveTests|OraclesTests/testOracle2IncrementalCSTAndDocumentSymbolsParity"

BENCH_ENV=(GALLEY_BENCH=1)
if [[ "$MODE" == "headless_ci" ]]; then
    BENCH_ENV+=(GALLEY_BENCH_SKIP_LATENCY_GATES=1)
fi

run_step "oracle3_showcase_probe" "$APP_BIN" --open .build/test-corpus/markdown/showcase_sample.md --live-probe --smoke-exit
run_step "oracle3_unicode_probe" "$APP_BIN" --open .build/test-corpus/markdown/hostile_unicode.md --live-probe --smoke-exit
sleep 1
run_step "oracle3_perf_and_tests" env "${BENCH_ENV[@]}" swift test -c release --filter "EditorPerfTests|OraclesTests/testOracle3TextKit2ConcealmentScrollJumpAndScoping"

run_step "oracle4_tests" swift test -c release --filter "WorktreeLiveTests|FileSystemLiveTests|OraclesTests/testOracle4WorktreeGitIgnoreSymlinksAndConflictBannerFlow"
run_step "sanitizer_tsan" swift test --scratch-path .build/tsan --sanitize=thread --filter "FileSystemTests|WorktreeTests"
run_step "sanitizer_asan" swift test --scratch-path .build/asan --sanitize=address --filter "FileSystemTests|WorktreeTests"

run_step "oracle5_live_tests" swift test -c release --filter "SearchLiveTests|OraclesTests/testOracle5QuickSwitcherAndWorkspaceSwitchCrossSubsystemFlow"
run_step "oracle5_perf_tests" env "${BENCH_ENV[@]}" swift test -c release --filter "PanelsPerfTests|WorkspacePerfTests"

run_step "oracle6_input_probe" "$APP_BIN" --input-live-probe --smoke-exit
run_step "oracle6_tests" swift test -c release --filter "PanelsTests|OraclesTests/testOracle6NativeAppKitInputIMEAXAndCommandParity"

if [[ "$MODE" == "full" ]]; then
    run_step "xctrace_audit" "$REPO_ROOT/scripts/xctrace-audit.sh" \
        --trials "$TRIALS" \
        --output-json "$XCTRACE_JSON" \
        --output-md "$XCTRACE_MD"
    run_step "oracle6_ax_inspect" run_live_ax_inspect
fi

SHOT_IDE="$SCREENSHOTS_DIR/technical_ide.png"
SHOT_MONO="$SCREENSHOTS_DIR/monospace_writer.png"
SHOT_OUTLINE="$SCREENSHOTS_DIR/floating_outline.png"

run_step "screenshot_technical_ide" "$APP_BIN" \
    --open .build/test-corpus/markdown \
    --open-file showcase_sample.md \
    --mode ide \
    --screenshot "$SHOT_IDE" \
    --smoke-exit

run_step "screenshot_monospace_writer" "$APP_BIN" \
    --open .build/test-corpus/markdown/showcase_sample.md \
    --mode mono \
    --screenshot "$SHOT_MONO" \
    --smoke-exit

run_step "screenshot_floating_outline" "$APP_BIN" \
    --open .build/test-corpus/markdown/showcase_sample.md \
    --mode mono \
    --show-outline \
    --screenshot "$SHOT_OUTLINE" \
    --smoke-exit

python3 - \
    "$MODE" \
    "$TRIALS" \
    "$RESULTS_DIR" \
    "$XCTRACE_JSON" \
    "$REPORT_PATH" \
    "$SHOT_IDE" \
    "$SHOT_MONO" \
    "$SHOT_OUTLINE" <<'PY'
import datetime
import json
import os
import re
import sys

mode = sys.argv[1]
trials = int(sys.argv[2])
results_dir = sys.argv[3]
xctrace_json_path = sys.argv[4]
report_path = sys.argv[5]
shot_paths = {
    "technical_ide": sys.argv[6],
    "monospace_writer": sys.argv[7],
    "floating_outline": sys.argv[8],
}

def load_step(step_id):
    rc_path = os.path.join(results_dir, f"{step_id}.rc")
    log_path = os.path.join(results_dir, f"{step_id}.log")
    if not os.path.exists(rc_path):
        return {"ran": False, "exit_code": None, "log": ""}
    with open(rc_path, "r", encoding="utf-8") as f:
        rc = int(f.read().strip())
    with open(log_path, "r", encoding="utf-8", errors="replace") as f:
        log = f.read()
    return {"ran": True, "exit_code": rc, "log": log}

def parse_xctest_summary(log):
    executed = 0
    failures = 0
    skipped = 0
    for m in re.finditer(r"Test Case '-\[[^\]]+\]' (passed|failed|skipped)", log):
        status = m.group(1)
        executed += 1
        if status == "failed":
            failures += 1
        elif status == "skipped":
            skipped += 1
    return {
        "executed": executed,
        "failures": failures,
        "skipped": skipped,
    }

def parse_kv_line(log, prefix):
    result = {}
    for line in log.splitlines():
        if line.startswith(prefix):
            for token in line[len(prefix):].strip().split():
                if "=" in token:
                    k, v = token.split("=", 1)
                    result[k] = v
    return result

def all_matched(ratio):
    m = re.fullmatch(r"(\d+)/(\d+)", ratio or "")
    return m is not None and int(m.group(1)) == int(m.group(2)) > 0

def parse_bench_lines(log):
    benches = {}
    pattern = re.compile(
        r"^(.+?)\s+\|\s+warmup=(\d+)\s+trials=(\d+)\s+min=([0-9.]+)ms\s+median=([0-9.]+)ms\s+p95=([0-9.]+)ms\s+p99=([0-9.]+)ms\s+max=([0-9.]+)ms\s+errors=(\d+)\s+items=(\d+)"
    )
    for line in log.splitlines():
        m = pattern.match(line.strip())
        if m:
            benches[m.group(1)] = {
                "warmup": int(m.group(2)),
                "trials": int(m.group(3)),
                "min_ms": float(m.group(4)),
                "p50_ms": float(m.group(5)),
                "p95_ms": float(m.group(6)),
                "p99_ms": float(m.group(7)),
                "max_ms": float(m.group(8)),
                "errors": int(m.group(9)),
                "items": int(m.group(10)),
            }
    return benches

def check_png(path):
    if not os.path.isfile(path):
        return {"path": os.path.abspath(path), "exists": False, "bytes": 0, "valid_png": False}
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        sig = f.read(8)
    return {
        "path": os.path.abspath(path),
        "exists": True,
        "bytes": size,
        "valid_png": size > 0 and sig == b"\x89PNG\r\n\x1a\n",
    }

steps = {
    name: load_step(name)
    for name in [
        "preflight_corpus",
        "preflight_build_release_app",
        "preflight_codesign",
        "preflight_galleycore_no_appkit",
        "unit_oracles_tests",
        "oracle1_tests",
        "oracle1_live_probe",
        "oracle1_chrome_probe",
        "oracle2_tests",
        "oracle3_showcase_probe",
        "oracle3_unicode_probe",
        "oracle3_perf_and_tests",
        "oracle4_tests",
        "sanitizer_tsan",
        "sanitizer_asan",
        "oracle5_live_tests",
        "oracle5_perf_tests",
        "oracle6_input_probe",
        "oracle6_tests",
        "xctrace_audit",
        "oracle6_ax_inspect",
        "screenshot_technical_ide",
        "screenshot_monospace_writer",
        "screenshot_floating_outline",
    ]
}

xctrace_data = None
xctrace_pass = False
if mode == "full":
    if steps["xctrace_audit"]["exit_code"] == 0 and os.path.isfile(xctrace_json_path):
        with open(xctrace_json_path, "r", encoding="utf-8") as f:
            xctrace_data = json.load(f)
        xctrace_pass = xctrace_data.get("overall_status") == "PASS"

unit_stats = parse_xctest_summary(steps["unit_oracles_tests"]["log"])
preflight_ok = (
    steps["preflight_corpus"]["exit_code"] == 0
    and steps["preflight_build_release_app"]["exit_code"] == 0
    and steps["preflight_codesign"]["exit_code"] == 0
    and steps["preflight_galleycore_no_appkit"]["exit_code"] == 0
    and steps["unit_oracles_tests"]["exit_code"] == 0
    and unit_stats["executed"] == 6
    and unit_stats["failures"] == 0
    and unit_stats["skipped"] == 0
)

o1_tests = parse_xctest_summary(steps["oracle1_tests"]["log"])
o1_live = parse_kv_line(steps["oracle1_live_probe"]["log"], "live_probe_summary")
o1_chrome = parse_kv_line(steps["oracle1_chrome_probe"]["log"], "chrome_live_probe_summary")
o1_pass = (
    steps["oracle1_tests"]["exit_code"] == 0
    and o1_tests["executed"] >= 2
    and o1_tests["failures"] == 0
    and o1_tests["skipped"] == 0
    and steps["oracle1_live_probe"]["exit_code"] == 0
    and o1_live.get("byte_identical") == "true"
    and o1_live.get("ok") == "true"
    and steps["oracle1_chrome_probe"]["exit_code"] == 0
    and o1_chrome.get("ok") == "true"
)

o2_tests = parse_xctest_summary(steps["oracle2_tests"]["log"])
o2_pass = (
    steps["oracle2_tests"]["exit_code"] == 0
    and o2_tests["executed"] >= 4
    and o2_tests["failures"] == 0
    and o2_tests["skipped"] == 0
)

o3_showcase = parse_kv_line(steps["oracle3_showcase_probe"]["log"], "live_probe_summary")
o3_unicode = parse_kv_line(steps["oracle3_unicode_probe"]["log"], "live_probe_summary")
o3_tests = parse_xctest_summary(steps["oracle3_perf_and_tests"]["log"])
o3_benches = parse_bench_lines(steps["oracle3_perf_and_tests"]["log"])
o3_xctrace_ok = True
o3_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    o3_xctrace_ok = (
        xctrace_pass
        and xctrace_data is not None
        and xctrace_data["gates"].get("hostile_50k_edit_p99_le_16ms") is True
        and xctrace_data["gates"].get("hostile_50k_hitches_over_16_67ms_eq_0") is True
        and xctrace_data["gates"].get("same_wrap_scroll_jump_eq_0pt") is True
    )
    if xctrace_data:
        o3_xctrace_metrics = {
            "status": "PASS" if o3_xctrace_ok else "FAIL",
            "edit_to_frame": xctrace_data["signpost_intervals"].get("edit -> parse -> layout -> frame"),
            "hostile_50k_hitches_over_16_67_ms": xctrace_data["hitches"].get("hostile_50k_over_16_67_ms"),
            "scroll_jump_max_pt": xctrace_data.get("scroll_jump_max_pt"),
        }
    else:
        o3_xctrace_metrics = {"status": "FAIL"}

o3_pass = (
    steps["oracle3_showcase_probe"]["exit_code"] == 0
    and o3_showcase.get("tk1_switches") == "0"
    and o3_showcase.get("unsupported_attrs") == "0"
    and o3_showcase.get("ok") == "true"
    and steps["oracle3_unicode_probe"]["exit_code"] == 0
    and o3_unicode.get("tk1_switches") == "0"
    and o3_unicode.get("unsupported_attrs") == "0"
    and o3_unicode.get("ok") == "true"
    and steps["oracle3_perf_and_tests"]["exit_code"] == 0
    and o3_tests["executed"] >= 4
    and o3_tests["failures"] == 0
    and o3_tests["skipped"] == 0
    and o3_xctrace_ok
)

o4_tests = parse_xctest_summary(steps["oracle4_tests"]["log"])
tsan_tests = parse_xctest_summary(steps["sanitizer_tsan"]["log"])
asan_tests = parse_xctest_summary(steps["sanitizer_asan"]["log"])
tsan_pass = (
    steps["sanitizer_tsan"]["exit_code"] == 0
    and tsan_tests["executed"] > 0
    and tsan_tests["failures"] == 0
    and tsan_tests["skipped"] == 0
)
asan_pass = (
    steps["sanitizer_asan"]["exit_code"] == 0
    and asan_tests["executed"] > 0
    and asan_tests["failures"] == 0
    and asan_tests["skipped"] == 0
)
o4_xctrace_ok = True
o4_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    reload_iv = (xctrace_data or {}).get("signpost_intervals", {}).get("FSEvents -> Worktree diff -> coordinated reload", {})
    o4_xctrace_ok = xctrace_pass and reload_iv.get("count", 0) >= trials
    o4_xctrace_metrics = {
        "status": "PASS" if o4_xctrace_ok else "FAIL",
        "worktree_reload": reload_iv,
    }

o4_pass = (
    steps["oracle4_tests"]["exit_code"] == 0
    and o4_tests["executed"] >= 6
    and o4_tests["failures"] == 0
    and o4_tests["skipped"] == 0
    and tsan_pass
    and asan_pass
    and o4_xctrace_ok
)

o5_live = parse_xctest_summary(steps["oracle5_live_tests"]["log"])
o5_perf = parse_xctest_summary(steps["oracle5_perf_tests"]["log"])
o5_benches = parse_bench_lines(steps["oracle5_perf_tests"]["log"])
top3_match = re.search(r"Top-3=([0-9.]+)%\s+\((\d+)/(\d+)\)", steps["oracle5_live_tests"]["log"])
top3_pct = float(top3_match.group(1)) if top3_match else None
o5_xctrace_ok = True
o5_xctrace_metrics = {"status": "skipped_headless_ci"}
if mode == "full":
    o5_xctrace_ok = (
        xctrace_pass
        and xctrace_data is not None
        and xctrace_data["gates"].get("quick_switcher_35k_p99_le_10ms") is True
        and xctrace_data["gates"].get("workspace_switch_max_le_50ms") is True
        and xctrace_data["gates"].get("phys_footprint_drift_le_15mib") is True
        and xctrace_data["gates"].get("open_fd_delta_le_0") is True
    )
    if xctrace_data:
        o5_xctrace_metrics = {
            "status": "PASS" if o5_xctrace_ok else "FAIL",
            "quick_switcher_rank": xctrace_data["signpost_intervals"].get("Cmd+T query -> filter -> rank"),
            "workspace_switch": xctrace_data["signpost_intervals"].get("Workspace switch -> first interactive frame"),
            "resources_summary": xctrace_data.get("resources_summary"),
        }
    else:
        o5_xctrace_metrics = {"status": "FAIL"}

o5_pass = (
    steps["oracle5_live_tests"]["exit_code"] == 0
    and o5_live["executed"] >= 2
    and o5_live["failures"] == 0
    and o5_live["skipped"] == 0
    and (top3_pct is not None and top3_pct >= 85.0)
    and steps["oracle5_perf_tests"]["exit_code"] == 0
    and o5_perf["executed"] >= 2
    and o5_perf["failures"] == 0
    and o5_perf["skipped"] == 0
    and o5_xctrace_ok
)

o6_input = parse_kv_line(steps["oracle6_input_probe"]["log"], "input_live_probe_summary")
o6_tests = parse_xctest_summary(steps["oracle6_tests"]["log"])
o6_ax_ok = True
o6_ax_report = {"status": "skipped_headless_ci"}
if mode == "full":
    ax_step = steps["oracle6_ax_inspect"]
    ax_parsed = None
    if ax_step["exit_code"] == 0:
        try:
            ax_parsed = json.loads(ax_step["log"])
        except Exception:
            ax_parsed = None
    o6_ax_ok = (
        ax_step["exit_code"] == 0
        and ax_parsed is not None
        and ax_parsed.get("trusted") is True
        and ax_parsed.get("audit", {}).get("passed") is True
    )
    o6_ax_report = {
        "status": "PASS" if o6_ax_ok else "FAIL",
        "trusted": ax_parsed.get("trusted") if ax_parsed else False,
        "audit_passed": ax_parsed.get("audit", {}).get("passed") if ax_parsed else False,
        "discovery_elapsed_ms": ax_parsed.get("discoveryElapsedMs") if ax_parsed else None,
        "forbidden_token_matches": len(ax_parsed.get("audit", {}).get("forbiddenTokenMatches", [])) if ax_parsed else None,
        "suspicious_matches": len(ax_parsed.get("audit", {}).get("suspiciousMatches", [])) if ax_parsed else None,
    }

o6_pass = (
    steps["oracle6_input_probe"]["exit_code"] == 0
    and o6_input.get("ime_cases") == "15/15"
    and o6_input.get("stolen_keys") == "0"
    and all_matched(o6_input.get("focus_parity"))
    and o6_input.get("clipboard_md_ok") == "true"
    and o6_input.get("clipboard_rich_ok") == "true"
    and o6_input.get("clipboard_ref_ok") == "true"
    and o6_input.get("tk1") == "0"
    and o6_input.get("unsupported") == "0"
    and o6_input.get("ok") == "true"
    and steps["oracle6_tests"]["exit_code"] == 0
    and o6_tests["executed"] >= 2
    and o6_tests["failures"] == 0
    and o6_tests["skipped"] == 0
    and o6_ax_ok
)

screenshots = {k: check_png(p) for k, p in shot_paths.items()}
screenshots_ok = (
    steps["screenshot_technical_ide"]["exit_code"] == 0
    and steps["screenshot_monospace_writer"]["exit_code"] == 0
    and steps["screenshot_floating_outline"]["exit_code"] == 0
    and all(v["valid_png"] for v in screenshots.values())
)

overall_pass = (
    preflight_ok
    and o1_pass
    and o2_pass
    and o3_pass
    and o4_pass
    and o5_pass
    and o6_pass
    and screenshots_ok
)

report = {
    "generated_at_utc": datetime.datetime.now(datetime.timezone.utc).isoformat(),
    "mode": mode,
    "overall_status": "PASS" if overall_pass else "FAIL",
    "preflight": {
        "status": "PASS" if preflight_ok else "FAIL",
        "corpus_generated": steps["preflight_corpus"]["exit_code"] == 0,
        "release_app_built": steps["preflight_build_release_app"]["exit_code"] == 0,
        "codesign_strict_verified": steps["preflight_codesign"]["exit_code"] == 0,
        "galley_core_zero_appkit": steps["preflight_galleycore_no_appkit"]["exit_code"] == 0,
        "unit_oracles_tests": {
            "exit_code": steps["unit_oracles_tests"]["exit_code"],
            **unit_stats,
        },
    },
    "oracles": {
        "oracle_1_lossless_git": {
            "status": "PASS" if o1_pass else "FAIL",
            "tests": o1_tests,
            "live_probe": o1_live,
            "chrome_live_probe": o1_chrome,
        },
        "oracle_2_cst_and_symbols": {
            "status": "PASS" if o2_pass else "FAIL",
            "tests": o2_tests,
        },
        "oracle_3_textkit2_and_xctrace": {
            "status": "PASS" if o3_pass else "FAIL",
            "latency_gates": "enforced" if mode == "full" else "skipped_headless_ci",
            "showcase_live_probe": o3_showcase,
            "unicode_live_probe": o3_unicode,
            "tests": o3_tests,
            "benchmarks": o3_benches,
            "xctrace": o3_xctrace_metrics,
        },
        "oracle_4_worktree_and_filesystem": {
            "status": "PASS" if o4_pass else "FAIL",
            "tests": o4_tests,
            "tsan": {"status": "PASS" if tsan_pass else "FAIL", **tsan_tests},
            "asan": {"status": "PASS" if asan_pass else "FAIL", **asan_tests},
            "xctrace": o4_xctrace_metrics,
        },
        "oracle_5_switcher_and_workspaces": {
            "status": "PASS" if o5_pass else "FAIL",
            "latency_gates": "enforced" if mode == "full" else "skipped_headless_ci",
            "live_tests": o5_live,
            "perf_tests": o5_perf,
            "top3_accuracy_pct": top3_pct,
            "benchmarks": o5_benches,
            "xctrace": o5_xctrace_metrics,
        },
        "oracle_6_input_ax_and_parity": {
            "status": "PASS" if o6_pass else "FAIL",
            "input_live_probe": o6_input,
            "tests": o6_tests,
            "ax_inspect_live": o6_ax_report,
        },
    },
    "sanitizers": {
        "tsan": {"status": "PASS" if tsan_pass else "FAIL", "exit_code": steps["sanitizer_tsan"]["exit_code"], **tsan_tests},
        "asan": {"status": "PASS" if asan_pass else "FAIL", "exit_code": steps["sanitizer_asan"]["exit_code"], **asan_tests},
    },
    "xctrace_summary": (
        xctrace_data
        if xctrace_data is not None
        else {"status": "skipped_headless_ci" if mode == "headless_ci" else "FAIL"}
    ),
    "screenshots": {
        "status": "PASS" if screenshots_ok else "FAIL",
        "files": screenshots,
    },
}

os.makedirs(os.path.dirname(os.path.abspath(report_path)), exist_ok=True)
tmp_report = f"{report_path}.tmp.{os.getpid()}"
with open(tmp_report, "w", encoding="utf-8") as f:
    json.dump(report, f, indent=2, sort_keys=True)
    f.write("\n")
os.replace(tmp_report, report_path)

print(f"\n=== Galley Acceptance Oracles Report ({mode}) ===")
print(f"overall_status: {report['overall_status']}")
print(f"preflight:      {report['preflight']['status']}")
for key, val in report["oracles"].items():
    print(f"{key}: {val['status']}")
print(f"screenshots:    {report['screenshots']['status']}")
print(f"report_path:    {os.path.abspath(report_path)}")

if not overall_pass:
    sys.exit(1)
PY
