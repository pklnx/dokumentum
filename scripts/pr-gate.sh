#!/bin/bash
# The pre-merge gate (docs/development/checks.md, "The pre-merge gate"; docs/development/process.md, section 2).
# The coordinator runs it on the build machine, from a worktree of `origin/main`, never from a pull request's tree, at the
# pre-merge step. It tests the PR's head in a fresh worktree with fresh derived data and a fresh simulator device:
# build-for-testing and test-without-building of the `Default` plan, the localisation check on the derived data, and a
# compile-only build of `UISmoke`, on iOS and then on macOS, then Core on a one-thread pool when in scope.
# Only on green does it post the summary comment and the
# commit status `app-tests` = success for the head SHA it fetched itself; a red run posts nothing.
#
#   bash scripts/pr-gate.sh run <pr> --work <dir>     the gate: posts on green only
#   bash scripts/pr-gate.sh check <sha> --work <dir>  the same run on any commit, posts nothing (main, a red nightly
#                                                     run, the release commit)
#   bash scripts/pr-gate.sh verify <pr>               read only: the head's `app-tests` status, its creator and the
#                                                     summary comment it points to, for the pre-merge comment
#   bash scripts/pr-gate.sh --self-test               temporary folders and fake gh, xcrun, xcodebuild and swift only;
#                                                     macOS and Linux (run in `lint`)
#
# <dir> is an existing folder outside the main working tree (the coordinator's scratchpad); the run's folder
# `pr-gate-<pr>-<sha7>-<time>` goes there, with the worktree, derived data, logs, result bundles and the summary
# (`summary.md`, `summary.json`). Every deletion of the run is checked to lie under it; the EXIT trap also deletes the
# script's own temporary folder `pr-gate.XXXXXX` under `TMPDIR` (gh's answers).
#
# The build lock is the agents' lock (process.md, section 6): an empty folder, taken with a `mkdir` loop, held from
# before the toolchain check to after the one-thread Core run (or, when that does not run, the deletion of the device),
# and removed only if this run's own `mkdir`
# created it. A lock that is not free after 60 minutes fails the run; it is never removed here. Its path comes from
# the environment variable DOKUMENTUM_BUILD_LOCK, set on the build machine outside the repository (process.md,
# section 6, "Machine values"): `run` and `check` refuse to start, before any step, when it is unset, empty, not
# absolute or its parent folder is missing. `verify` and `--self-test` do not need it.
# Never: osascript, System Events, `open -a Simulator`, `simctl shutdown all`, `erase` or `delete unavailable`. Only
# devices named `dokumentum-gate-*` are deleted, by UDID: each gate run holds the lock while its device lives, so any
# such device found under the lock is a leftover.
# Residual: process-table exhaustion can prevent the poll or the tree guard from forking. The bound then does not
# hold: waiting for the child (including cleanup's reap) can hold the build lock indefinitely.
#
# This file is a gate file: a change needs the maintainer's explicit OK (CLAUDE.md, ticket flow step 7).
set -uo pipefail

REPO_SLUG="pklnx/dokumentum"
BOT_LOGIN="robert-dot-pklnx-bot"
CONTEXT="app-tests"
LOCK="${DOKUMENTUM_BUILD_LOCK:-}"
LOCK_POLL=10
LOCK_WAIT=3600
DEVICE_PREFIX="dokumentum-gate-"
DEVICE_TYPE="com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"
RUNTIME="com.apple.CoreSimulator.SimRuntime.iOS-27-0"
OPEN_FILES=10240
# The four targets of the Default plan; each must report at least one passed test on each platform.
TARGETS="DokumentumKitTests DokumentumTestSupportTests DokumentumCoreTests DokumentumTests"
KILL_AFTER=5
CORE_TIMEOUT=1200
CORE_POLL=1
# Keep in step with docs/development/testing.md, "The strict-pool step (pklnx/dokumentum-legacy#174)" (self-test 18a2).
CORE_SKIPS=(
    --skip 'FoundationModelsRealModelTests/(theModelClassifiesASyntheticBill|aTextOfTheCapIsCutToTheBudget)'
    --skip 'VisionRecognitionTests'
    --skip 'DetectionLetterTests/aScannedLetter'
)

# The inner runs of --self-test only: a temporary repository name and lock, and the fakes, which require_fakes checks.
# The lock still comes from DOKUMENTUM_BUILD_LOCK, which must then equal the self-test's lock (require_lock).
SELF_TEST="${PR_GATE_SELF_TEST:-}"
TEST_LOCK=""
if [ "$SELF_TEST" = 1 ]; then
    REPO_SLUG="${PR_GATE_TEST_REPO:?}"
    TEST_LOCK="${PR_GATE_TEST_LOCK:?}"
    LOCK_POLL="${PR_GATE_TEST_LOCK_POLL:-0.1}"
    LOCK_WAIT="${PR_GATE_TEST_LOCK_WAIT:-30}"
    CORE_TIMEOUT="${PR_GATE_TEST_CORE_TIMEOUT:-30}"
    CORE_POLL="${PR_GATE_TEST_CORE_POLL:-0.2}"
fi

log() { echo "pr-gate: $*"; }
fail() {
    echo "pr-gate: error: $*" >&2
    # After the run folder exists and before finish: the run is red, with this reason in its summary.
    if [ -n "${RUN:-}" ] && [ "${FINISHED:-0}" = 0 ]; then
        FINISHED=1
        meta reason "$*"
        meta verdict red
        meta ended "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        if py render "$RUN" > /dev/null; then echo "pr-gate: red: nothing posted; summary $RUN/summary.md" >&2
        else echo "pr-gate: error: the red summary could not be written" >&2; fi
    fi
    exit 1
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

# In self-test mode, gh, xcrun, xcodebuild and swift must be the fakes of --self-test: a real post or a real simulator is
# impossible there.
require_fakes() {
    [ "$SELF_TEST" = 1 ] || return 0
    local name resolved
    : "${PR_GATE_TEST_BIN:?}"
    for name in gh xcrun xcodebuild swift; do
        resolved="$(command -v "$name" || true)"
        [ "$resolved" = "$PR_GATE_TEST_BIN/$name" ] ||
            fail "self-test mode: $name is '$resolved', not the self-test's fake in $PR_GATE_TEST_BIN"
    done
}

gh_() { require_fakes; gh "$@"; }

# Before anything else in `run` and `check`: the build lock's path from the build machine (process.md, section 6).
# A missing parent folder would otherwise make `mkdir` fail for the full wait and look like a held lock.
require_lock() {
    [ -n "$LOCK" ] || fail "the build lock is not set: DOKUMENTUM_BUILD_LOCK (process.md, section 6); nothing done"
    # The same values as the agent block in process.md, section 6: an absolute path below a folder, no trailing slash.
    case "$LOCK" in
        /?*/*[!/]) ;;
        /*) fail "the build lock '$LOCK' (DOKUMENTUM_BUILD_LOCK) is not usable: the root, a root-level name or a trailing slash; nothing done" ;;
        *) fail "the build lock '$LOCK' (DOKUMENTUM_BUILD_LOCK) is not an absolute path; nothing done" ;;
    esac
    [ -d "$(dirname "$LOCK")" ] ||
        fail "the build lock's parent folder '$(dirname "$LOCK")' (DOKUMENTUM_BUILD_LOCK) does not exist; nothing done"
    if [ "$SELF_TEST" = 1 ] && [ "$LOCK" != "$TEST_LOCK" ]; then
        fail "self-test mode: DOKUMENTUM_BUILD_LOCK is '$LOCK', not the self-test's lock; nothing done"
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# Python helpers (Python 3.9: the Xcode's python3 on the Mac).

py() {
    python3 - "$@" <<'PY'
import json, os, re, sys

def load(path):
    with open(path) as handle:
        return json.load(handle)

def meta(run):
    values = {}
    with open(os.path.join(run, "meta.txt")) as handle:
        for line in handle:
            key, _, value = line.rstrip("\n").partition("\t")
            values[key] = value
    return values

def cmd_prview(path):
    data = load(path)
    print(data.get("headRefOid", ""), data.get("baseRefName", "") or "-",
          "true" if data.get("isCrossRepository") else "false", data.get("state", "") or "-")

def cmd_devices(prefix, path):
    for devices in load(path).get("devices", {}).values():
        for device in devices:
            if device.get("name", "").startswith(prefix):
                print(device["udid"], device["name"], device.get("state", "") or "-")

def cmd_verdict(platform, summary_path, tests_path, out_path, *targets):
    problems = []
    try:
        summary = load(summary_path)
        tests = load(tests_path)
    except Exception as error:
        summary, tests = {}, {}
        problems.append("the result bundle cannot be read: %r" % (error,))
    counts = {target: {"passed": 0, "failed": 0, "skipped": 0, "expected": 0} for target in targets}

    def walk(node, bundle):
        if node.get("nodeType") == "Unit test bundle":
            bundle = node.get("name")
        if node.get("nodeType") == "Test Case" and bundle is not None:
            entry = counts.setdefault(bundle, {"passed": 0, "failed": 0, "skipped": 0, "expected": 0})
            result = node.get("result")
            # An expected failure (withKnownIssue, XCTExpectFailure) is counted apart, never as passed.
            if result == "Passed":
                entry["passed"] += 1
            elif result == "Expected Failure":
                entry["expected"] += 1
            elif result == "Skipped":
                entry["skipped"] += 1
            else:
                entry["failed"] += 1
            return
        for child in node.get("children", []):
            walk(child, bundle)

    for node in tests.get("testNodes", []):
        walk(node, None)
    if summary and summary.get("result") != "Passed":
        problems.append("result %s" % summary.get("result"))
    if summary and summary.get("failedTests", 0) != 0:
        problems.append("%s failed tests" % summary.get("failedTests"))
    for target in targets:
        if counts[target]["passed"] < 1:
            problems.append("%s has no passed test" % target)
    verdict = {"platform": platform, "ok": not problems, "problems": problems, "result": summary.get("result"),
               "passed": summary.get("passedTests", 0), "failed": summary.get("failedTests", 0),
               "skipped": summary.get("skippedTests", 0), "expected": summary.get("expectedFailures", 0),
               "targets": counts}
    with open(out_path, "w") as handle:
        json.dump(verdict, handle, indent=1)
    for problem in problems:
        print("pr-gate: %s: %s" % (platform, problem))
    sys.exit(0 if verdict["ok"] else 1)

def cmd_core_verdict(path, code, timed_out, out_path):
    summary = re.compile(r"Test run with (\d+) tests? (?:in \d+ suites? )?(passed|failed) after [\d.]+ seconds?"
                         r"(?: with (\d+) (known )?issues?(?: \(including (\d+) known issues?\))?)?")
    last = None
    with open(path, encoding="utf-8", errors="replace") as handle:
        for line in handle:
            match = summary.search(line)
            if match:
                last = match
    tests = int(last[1]) if last else 0
    issues = int(last[3] or 0) if last else 0
    known = (issues if last[4] else int(last[5] or 0)) if last else 0
    if timed_out == "1":
        state = "timeout"
    elif int(code) != 0:
        state = "failed"
    elif last and (last[2] != "passed" or issues != known):
        state = "failed"
    elif last is None or tests < 1:
        state = "no-tests"
    else:
        state = "ok"
    with open(out_path, "w") as handle:
        json.dump({"state": state, "tests": tests, "known_issues": known}, handle)
    return 0 if state == "ok" else 1


def cmd_core_skips(path, *skips):
    import shlex
    with open(path) as handle:
        text = handle.read()
    text = " ".join(text.split())
    commands = re.findall(r"swift test --package-path Packages/DokumentumCore\b([^`]+)", text)
    if len(commands) != 1:
        print("expected exactly one Core command in testing.md, found %d" % len(commands))
        return 1
    args = shlex.split(commands[0])
    actual = []
    for i, arg in enumerate(args):
        if arg == "--skip":
            actual.extend((arg, args[i + 1]))
    if actual != list(skips):
        print("testing.md skips differ: %r != %r" % (actual, list(skips)))
        return 1
    return 0


def cmd_render(run):
    m = meta(run)
    steps = []
    path = os.path.join(run, "steps.tsv")
    if os.path.exists(path):
        with open(path) as handle:
            for line in handle:
                platform, step, code, seconds = line.rstrip("\n").split("\t")
                steps.append({"platform": platform, "step": step, "exit": int(code), "seconds": int(seconds)})
    verdicts = {}
    for platform in ("ios", "macos"):
        vpath = os.path.join(run, platform + "-verdict.json")
        if os.path.exists(vpath):
            verdicts[platform] = load(vpath)
    green = m.get("verdict") == "green"
    docs = m.get("scope") == "docs"
    def rel(value):
        # Defence in depth: nothing posted names a path of the build machine. Every occurrence goes, in a
        # space-separated list and in the middle of a text. Not a general path scrubber.
        return str(value).replace(run + "/", "")
    core = {"state": "not-run", "seconds": 0, "tests": 0, "known_issues": 0,
            "bound": int(m.get("core_bound", 1200)), "scope_answer": m.get("core_scope")}
    core_path = os.path.join(run, "core-verdict.json")
    core_step = next((s for s in steps if s["platform"] == "core" and s["step"] == "one-thread"), None)
    if m.get("core_state") == "skipped":
        core["state"] = "skipped"
    elif core_step:
        core.update(state="failed", seconds=core_step["seconds"])
        if os.path.exists(core_path):
            core.update(load(core_path))
    seconds = core["seconds"]
    core_log = "logs/core-one-thread.log"
    if core["state"] == "ok":
        core_cell = "ok, %d s; %s %s" % (seconds, "{:,}".format(core["tests"]),
                                       "test" if core["tests"] == 1 else "tests")
        if core["known_issues"]:
            core_cell += ", %d known issues" % core["known_issues"]
    elif core["state"] == "timeout":
        core_cell = "timed out after %d s (bound %d s); %s" % (seconds, core["bound"], core_log)
    elif core["state"] == "failed":
        code = core_step["exit"]
        core_cell = ("failed (exit %d), %d s; %s" % (code, seconds, core_log) if code else
                     "failed (exit 0, summary says failed), %d s" % seconds)
    elif core["state"] == "no-tests":
        core_cell = "no passed test, %d s" % seconds
    elif core["state"] == "skipped":
        core_cell = "skipped by scope: no change under Packages/ or .xcode-version"
    else:
        core_cell = "not run"
    gate7 = m.get("gate_sha", "")[:7]
    if docs:
        description = "docs only: no app build; gate %s" % gate7
    else:
        counts = ", ".join("%s %s" % (name, "{:,}".format(verdicts.get(p, {}).get("passed", 0)))
                           for p, name in (("ios", "iOS"), ("macos", "macOS")))
        core_desc = "Core one-thread: not in scope" if core["state"] == "skipped" else "Core one-thread passed"
        description = "Default passed: %s; UISmoke built; %s; gate %s" % (counts, core_desc, gate7)
    description = description[:140]
    data = {"verdict": m.get("verdict"), "kind": m.get("kind"), "pr": m.get("pr"), "head": m.get("head"),
            "origin_main": m.get("origin_main"), "strict": m.get("strict"), "scope": m.get("scope"),
            "gate_sha": m.get("gate_sha"), "xcode": m.get("xcode"), "device": m.get("device"),
            "device_udid": m.get("device_udid"), "runtime": m.get("runtime"), "worktree_clean": m.get("worktree_clean"),
            "started": m.get("started"), "ended": m.get("ended"), "steps": steps, "verdicts": verdicts,
            "bundles": m.get("bundles"), "reason": m.get("reason"), "description": description if green else None,
            "core": core}
    with open(os.path.join(run, "summary.json"), "w") as handle:
        json.dump(data, handle, indent=1)
    names = {"ios": "iOS", "macos": "macOS"}
    heading = "green" if green else "red"
    # Every reason is written before the first build: the run stopped without a verdict on the head. Never on green.
    if not green and m.get("reason"):
        heading = "red, stopped before a verdict on the head"
    lines = ["## Pre-merge gate: %s" % heading, ""]
    if m.get("kind") == "run":
        lines.append("- PR #%s, head `%s`, `origin/main` `%s`; %s." % (
            m.get("pr"), m.get("head"), m.get("origin_main"),
            "the head contains main's tip (strict)" if m.get("strict") == "yes" else "strict not checked"))
    else:
        lines.append("- Check of `%s` (no PR, nothing posted), `origin/main` `%s`." % (m.get("head"), m.get("origin_main")))
    lines.append("- Gate: `scripts/pr-gate.sh` at `%s` on `main`." % m.get("gate_sha"))
    if docs:
        lines.append("- Scope: docs only (`scripts/app-scope.py`): every changed file is a docs file, so no app build ran.")
    else:
        lines.append("- Scope: full. %s; device `%s` (%s, UDID `%s`)." % (
            m.get("xcode") or "Xcode ?", m.get("device"), m.get("runtime"), m.get("device_udid")))
        lines.append("")
        lines.append("| Platform | Build (Default) | Localisation | Tests passed / failed / skipped / expected failures "
                     "| UISmoke compiled |")
        lines.append("|---|---|---|---|---|")
        for platform in ("ios", "macos"):
            by_step = {s["step"]: s for s in steps if s["platform"] == platform}
            def cell(step):
                s = by_step.get(step)
                if s is None:
                    return "not run"
                return "%s, %d s" % ("ok" if s["exit"] == 0 else "failed (exit %d)" % s["exit"], s["seconds"])
            v = verdicts.get(platform)
            tests = cell("test")
            if v is not None:
                tests = "{:,} / {:,} / {:,} / {:,}, {}".format(v.get("passed", 0), v.get("failed", 0), v.get("skipped", 0),
                                                       v.get("expected", 0), tests)
                if v.get("problems"):
                    tests += "; " + "; ".join(v["problems"])
            lines.append("| %s | %s | %s | %s | %s |" % (names[platform], cell("build"), cell("localisation"), tests,
                                                         cell("uismoke-build")))
        lines.extend(("", "| Step | Result |", "|---|---|",
                      "| Core on a one-thread pool (`LIBDISPATCH_COOPERATIVE_POOL_STRICT=1`) | %s |" % core_cell))
        if verdicts:
            lines.append("")
            lines.append("| Target | " + " | ".join(names[p] + " passed / failed / skipped / expected failures"
                                                    for p in verdicts) + " |")
            lines.append("|---|" + "---|" * len(verdicts))
            targets = []
            for v in verdicts.values():
                for target in v.get("targets", {}):
                    if target not in targets:
                        targets.append(target)
            for target in targets:
                cells = []
                for v in verdicts.values():
                    c = v.get("targets", {}).get(target, {})
                    cells.append("{:,} / {:,} / {:,} / {:,}".format(c.get("passed", 0), c.get("failed", 0),
                                                                    c.get("skipped", 0), c.get("expected", 0)))
                lines.append("| %s | %s |" % (target, " | ".join(cells)))
        lines.append("")
        lines.append("- Result bundles: %s%s." % (rel(m.get("bundles") or "none").strip(),
                                                  " (deleted after a green run)" if green else " (kept)"))
        lines.append("- Worktree clean after the run (`git status --porcelain --ignored`): %s." % rel(m.get("worktree_clean")))
    if not green and m.get("reason"):
        lines.append("- Stopped: %s." % rel(m.get("reason")))
    lines.append("- Started %s, ended %s (UTC)." % (m.get("started"), m.get("ended")))
    if green and m.get("kind") == "run":
        lines.append("- Status: `%s` = success, \"%s\"." % (m.get("context"), description))
    lines.append("")
    lines.append("— Claude, coordinator (`scripts/pr-gate.sh`)")
    with open(os.path.join(run, "summary.md"), "w") as handle:
        handle.write("\n".join(lines) + "\n")
    print(description)

def cmd_verify(pr, head, bot, context, repo):
    statuses = json.loads(os.environ["STATUSES_JSON"])
    ours = [s for s in statuses if s.get("context") == context]
    print("pr-gate: PR #%s, head %s: %d `%s` status(es)" % (pr, head, len(ours), context))
    for s in ours:
        print("pr-gate:   %s by %s, id %s, \"%s\", %s" % (s.get("state"), (s.get("creator") or {}).get("login"),
                                                         s.get("id"), s.get("description"), s.get("target_url")))
    if not ours:
        print("pr-gate: error: no `%s` status on the head" % context)
        sys.exit(1)
    latest = ours[0]
    problems = []
    if latest.get("state") != "success":
        problems.append("the latest status is %s, not success" % latest.get("state"))
    if (latest.get("creator") or {}).get("login") != bot:
        problems.append("the latest status was created by %s, not %s" % ((latest.get("creator") or {}).get("login"), bot))
    match = re.match(r"^https://github\.com/%s/pull/%s#issuecomment-([0-9]+)$" % (re.escape(repo), re.escape(pr)),
                     latest.get("target_url") or "")
    if not match:
        problems.append("the target URL is not a comment on this PR")
    for problem in problems:
        print("pr-gate: error: " + problem)
    if problems:
        sys.exit(1)
    print(match.group(1))

def cmd_verify_comment(head, bot, description):
    comment = json.loads(os.environ["COMMENT_JSON"])
    body = comment.get("body") or ""
    problems = []
    if (comment.get("user") or {}).get("login") != bot:
        problems.append("the summary comment is by %s, not %s" % ((comment.get("user") or {}).get("login"), bot))
    if head not in body:
        problems.append("the summary comment does not name the head %s" % head)
    if ("\"%s\"" % description) not in body:
        problems.append("the summary comment does not carry the status description")
    for problem in problems:
        print("pr-gate: error: " + problem)
    sys.exit(1 if problems else 0)

commands = {"prview": cmd_prview, "devices": cmd_devices, "verdict": cmd_verdict, "render": cmd_render,
            "verify": cmd_verify, "verify-comment": cmd_verify_comment,
            "core-verdict": cmd_core_verdict, "core-skips": cmd_core_skips}
sys.exit(commands[sys.argv[1]](*sys.argv[2:]))
PY
}

# ---------------------------------------------------------------------------------------------------------------------
# State and cleanup.

WORK=""
RUN=""
WT=""
WT_CREATED=0
LOCK_OURS=0
LOCK_PENDING=0
SLEEPER=""
CHILD=""
DEVICE_UDID=""
GREEN=0
GATE_REPO=""
FINISHED=0
IN_CLEANUP=0
KT_PENDING=0
CORE_SCOPE=""
STEP_CODE=0
STEP_TIMED_OUT=0

# A path that may be deleted: under the --work folder, not the folder itself, no `..`.
under_work() {
    [ -n "$WORK" ] || return 1
    case "$1" in
        *..*) return 1 ;;
        "$WORK"/?*) return 0 ;;
        *) return 1 ;;
    esac
}

delete_path() {
    local path="$1"
    if ! under_work "$path"; then
        log "not deleting '$path': it is not under $WORK"
        return 1
    fi
    [ -e "$path" ] || [ -L "$path" ] || return 0
    chmod -R u+w "$path" 2>/dev/null
    find "$path" -delete 2>/dev/null || log "could not delete all of $path"
}

# The process tree under $1, from one `ps` snapshot (macOS and Linux).
descendants() {
    ps -A -o pid= -o ppid= | awk -v root="$1" '
        { kids[$2] = kids[$2] " " $1 }
        END { n = 1; stack[1] = root
              while (n > 0) { p = stack[n]; n--; c = split(kids[p], a, " ")
                              for (i = 1; i <= c; i++) { print a[i]; stack[++n] = a[i] } } }'
}

# A predicate only: even a self-test mutation of it must never send a signal.
kt_root_ok() {
    case "${1:-}" in '' | 0 | 1 | *[!0-9]*) return 1 ;; esac
    [ "$(ps -o ppid= -p "$1" 2>/dev/null | tr -d ' ')" = "$$" ]
}

kill_tree() {
    local root="${1:-}" log_file="${2:-/dev/null}" pids="" new p i alive="" saved="" sig
    kt_root_ok "$root" || return 0
    if [ "$IN_CLEANUP" = 0 ]; then
        saved="$(trap -p INT TERM HUP)"
        KT_PENDING=0
        trap 'KT_PENDING=1' INT TERM HUP
    fi
    log "freezing the step's tree: $root"
    # Freeze new descendants until the snapshot stops growing; a stopped process cannot fork.
    while :; do
        new=""
        for p in "$root" $(descendants "$root"); do
            case " $pids " in *" $p "*) continue ;; esac
            case "$p" in '' | 0 | 1 | *[!0-9]*) continue ;; esac
            new="$new $p"
        done
        [ -n "$new" ] || break
        pids="$pids$new"
        # shellcheck disable=SC2086
        kill -STOP $new 2>/dev/null
    done
    # shellcheck disable=SC2086
    kill -TERM $pids 2>/dev/null
    # shellcheck disable=SC2086
    kill -CONT $pids 2>/dev/null
    for i in $(seq 1 $((KILL_AFTER * 2))); do
        alive=""
        for p in $pids; do if kill -0 "$p" 2>/dev/null; then alive="$alive $p"; fi; done
        [ -n "$alive" ] || break
        sleep 0.5
    done
    log "the tree:$pids; still alive after TERM:${alive:- none}" | tee -a "$log_file"
    if [ -n "$alive" ]; then
        log "KILL:$alive" | tee -a "$log_file"
        # shellcheck disable=SC2086
        kill -KILL $alive 2>/dev/null
    fi
    alive=""
    for p in $pids; do if kill -0 "$p" 2>/dev/null; then alive="$alive $p"; fi; done
    log "after KILL:${alive:- none}" | tee -a "$log_file"
    if [ "$IN_CLEANUP" = 0 ]; then
        eval "$saved"
        for sig in INT TERM HUP; do
            case "$saved" in *" SIG$sig"*) ;; *) trap - "$sig" ;; esac
        done
        [ "$KT_PENDING" = 0 ] || on_signal
    fi
}

stop_children() {
    kill_tree "$CHILD"
    # Reap our direct child before cleanup releases its resources. This also waits for the shell to observe its exit;
    # under fork failure the tree guard can refuse, leaving this wait unbounded (see the header).
    if [ -n "$CHILD" ]; then wait "$CHILD" 2>/dev/null; fi
    CHILD=""
}

on_signal() {
    trap '' INT TERM HUP
    log "interrupted"
    exit 143
}

release_lock() {
    if [ "$LOCK_OURS" = 1 ]; then
        if rmdir "$LOCK" 2>/dev/null; then log "released the build lock"; else log "could not remove the build lock $LOCK"; fi
        LOCK_OURS=0
    fi
}

cleanup() {
    trap '' INT TERM HUP
    IN_CLEANUP=1
    if [ -n "$SLEEPER" ]; then
        kill "$SLEEPER" 2>/dev/null
        wait "$SLEEPER" 2>/dev/null
        SLEEPER=""
    fi
    stop_children
    delete_device
    release_lock
    if [ "$WT_CREATED" = 1 ] && under_work "$WT"; then
        git -C "$GATE_REPO" worktree remove --force "$WT" > /dev/null 2>&1 || log "could not remove the worktree $WT"
        WT_CREATED=0
    fi
    if [ -n "$RUN" ] && under_work "$RUN"; then
        delete_path "$RUN/dd-ios"
        delete_path "$RUN/dd-macos"
        delete_path "$RUN/spm-core"
        # On red, the logs and result bundles stay for evidence.
        if [ "$GREEN" = 1 ]; then delete_path "$RUN/results"; fi
    fi
}

# ---------------------------------------------------------------------------------------------------------------------
# Steps.

lock_age() {
    python3 -c 'import os, sys, time; print(int(time.time() - os.stat(sys.argv[1]).st_mtime))' "$LOCK" 2>/dev/null ||
        echo "?"
}

take_lock() {
    local start now waiting=0
    start="$(date +%s)"
    while :; do
        # A signal between a successful mkdir and LOCK_OURS=1 is held back, then handled with the flag set.
        trap 'LOCK_PENDING=1' INT TERM HUP
        if mkdir "$LOCK" 2>/dev/null; then LOCK_OURS=1; fi
        trap on_signal INT TERM
        trap - HUP
        if [ "$LOCK_PENDING" = 1 ]; then on_signal; fi
        [ "$LOCK_OURS" = 1 ] && break
        now="$(date +%s)"
        if [ $((now - start)) -ge "$LOCK_WAIT" ]; then
            fail "the build lock is not free after ${LOCK_WAIT}s, held for $(lock_age)s; it is never removed here"
        fi
        if [ "$waiting" = 0 ]; then
            log "waiting for the build lock $LOCK (held for $(lock_age)s)"
            waiting=1
        fi
        sleep "$LOCK_POLL" &
        SLEEPER=$!
        wait "$SLEEPER"
        SLEEPER=""
    done
    log "took the build lock $LOCK"
}

# /Applications/Xcode_<pin>.app if it exists, else /Applications/Xcode.app; ci_post_clone.sh checks the version.
select_xcode() {
    local pin candidate
    pin="$(tr -d '[:space:]' < "$WT/.xcode-version")"
    for candidate in "/Applications/Xcode_$pin.app" "/Applications/Xcode.app"; do
        if [ -d "$candidate/Contents/Developer" ]; then
            export DEVELOPER_DIR="$candidate/Contents/Developer"
            return 0
        fi
    done
    fail "no Xcode found for the pin $pin"
}

gate_devices() {
    xcrun simctl list devices --json > "$RUN/simctl.json" || fail "simctl list failed"
    py devices "$DEVICE_PREFIX" "$RUN/simctl.json"
}

delete_leftover_devices() {
    local udid name state
    # In the main shell, so that a failed simctl list stops the run (a process substitution would swallow it).
    gate_devices > "$RUN/gate-devices.txt" || fail "the gate devices could not be listed"
    while read -r udid name state; do
        [ -n "$udid" ] || continue
        log "leftover gate device $name ($state): deleting $udid"
        xcrun simctl shutdown "$udid" > /dev/null 2>&1
        xcrun simctl delete "$udid" || fail "could not delete the leftover device $udid"
    done < "$RUN/gate-devices.txt"
}

create_device() {
    local name="$1"
    DEVICE_UDID="$(xcrun simctl create "$name" "$DEVICE_TYPE" "$RUNTIME")" || { DEVICE_UDID=""; fail "simctl create failed"; }
    log "created the device $name: $DEVICE_UDID"
    meta device "$name"
    meta device_udid "$DEVICE_UDID"
    meta runtime "$RUNTIME"
    # Boots without a window: no Simulator app is opened.
    xcrun simctl bootstatus "$DEVICE_UDID" -b > "$LOGS/bootstatus.log" 2>&1 || fail "the device did not boot"
}

delete_device() {
    [ -n "$DEVICE_UDID" ] || return 0
    xcrun simctl shutdown "$DEVICE_UDID" > /dev/null 2>&1
    if xcrun simctl delete "$DEVICE_UDID"; then log "deleted the device $DEVICE_UDID"; else log "could not delete the device $DEVICE_UDID"; fi
    DEVICE_UDID=""
}

# 10,240, or the hard limit if lower (testing.md, "Temporary folders": the open files of the iOS test process).
open_files_target() {
    local hard
    hard="$(ulimit -H -n)"
    if [ "$hard" != unlimited ] && [ "$hard" -lt "$OPEN_FILES" ]; then echo "$hard"; else echo "$OPEN_FILES"; fi
}

meta() { printf '%s\t%s\n' "$1" "$2" >> "$RUN/meta.txt"; }

have_beautify() { [ "$SELF_TEST" != 1 ] && command -v xcbeautify > /dev/null 2>&1; }

# Runs one step in the worktree as a child, so a signal stops it (bash defers traps during a foreground command).
run_step() {
    local platform="$1" step="$2" start code
    shift 2
    local log_file="$LOGS/$platform-$step.log"
    start="$(date +%s)"
    log "$platform $step: $*"
    (
        cd "$WT" || exit 1
        if [ "$1" = xcodebuild ] && have_beautify; then
            "$@" 2>&1 | tee "$log_file" | xcbeautify --quiet --disable-colored-output
            exit "${PIPESTATUS[0]}"
        fi
        "$@" > "$log_file" 2>&1
    ) &
    CHILD=$!
    wait "$CHILD"
    code=$?
    CHILD=""
    printf '%s\t%s\t%s\t%s\n' "$platform" "$step" "$code" "$(($(date +%s) - start))" >> "$RUN/steps.tsv"
    if [ "$code" != 0 ]; then log "$platform $step failed (exit $code); log: $log_file"; fi
    return "$code"
}

run_step_bounded() {
    local bound="$1" platform="$2" step="$3" start seconds
    shift 3
    local log_file="$LOGS/$platform-$step.log"
    start="$(date +%s)"
    STEP_TIMED_OUT=0
    log "$platform $step: $*"
    (
        cd "$WT" || exit 1
        "$@" > "$log_file" 2>&1
    ) &
    CHILD=$!
    while [ -n "$(jobs -rp | grep -x "$CHILD")" ]; do
        if [ $(( $(date +%s) - start )) -ge "$bound" ]; then
            kill_tree "$CHILD" "$log_file"
            STEP_TIMED_OUT=1
            break
        fi
        sleep "$CORE_POLL" & SLEEPER=$!
        if [ "$SELF_TEST" = 1 ]; then echo "$SLEEPER" > "$RUN/poll-sleeper.pid"; fi
        wait "$SLEEPER"
        SLEEPER=""
    done
    wait "$CHILD"; STEP_CODE=$?; CHILD=""
    seconds=$(($(date +%s) - start))
    if [ "$STEP_TIMED_OUT" = 1 ]; then
        STEP_CODE=124
        # The bound is time to timeout; escalation completes before this result is recorded.
        seconds="$bound"
        log "$platform $step timed out after $bound s; log: $log_file"
    elif [ "$STEP_CODE" != 0 ]; then
        log "$platform $step failed (exit $STEP_CODE); log: $log_file"
    fi
    printf '%s\t%s\t%s\t%s\n' "$platform" "$step" "$STEP_CODE" "$seconds" >> "$RUN/steps.tsv"
    return "$STEP_CODE"
}

core_command() {
    # Match the ASCII prefix as bytes, so malformed UTF-8 reaches the verdict reader instead of stopping awk.
    LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 DOKUMENTUM_PLIST_JANITOR=0 DOKUMENTUM_TEST_TIMEOUT_SCALE=1 \
        swift test --package-path Packages/DokumentumCore --scratch-path "$RUN/spm-core" "${CORE_SKIPS[@]}" 2>&1 |
        LC_ALL=C awk '/^CoreData: /{n++; next} {print; fflush()} END{printf "pr-gate: left out %d CoreData lines\n", n}'
    return "${PIPESTATUS[0]}"
}

# Only an exact, successful "none" skips. Empty output, errors and unknown answers run.
core_in_scope() { [ "$1" != none ] || [ "$2" != 0 ]; }

core_step() {
    if [ "$CORE_SCOPE" = none ]; then meta core_state skipped; return 0; fi
    run_step_bounded "$CORE_TIMEOUT" core one-thread core_command
    py core-verdict "$LOGS/core-one-thread.log" "$STEP_CODE" "$STEP_TIMED_OUT" "$RUN/core-verdict.json"
}

verdict() {
    local platform="$1" bundle="$RESULTS/$1-test.xcresult"
    xcrun xcresulttool get test-results summary --path "$bundle" > "$RUN/$platform-summary.json" 2> /dev/null
    xcrun xcresulttool get test-results tests --path "$bundle" > "$RUN/$platform-tests.json" 2> /dev/null
    # shellcheck disable=SC2086
    py verdict "$platform" "$RUN/$platform-summary.json" "$RUN/$platform-tests.json" "$RUN/$platform-verdict.json" $TARGETS
}

run_platform() {
    local platform="$1" destination dd="$RUN/dd-$1" code=0
    case "$platform" in
        ios) destination="platform=iOS Simulator,id=$DEVICE_UDID" ;;
        macos) destination="platform=macOS" ;;
    esac
    run_step "$platform" build xcodebuild build-for-testing -scheme Dokumentum -testPlan Default \
        -destination "$destination" -derivedDataPath "$dd" -resultBundlePath "$RESULTS/$platform-build.xcresult" ||
        return 1
    run_step "$platform" localisation python3 scripts/check-localization.py "$dd" || return 1
    run_step "$platform" test xcodebuild test-without-building -scheme Dokumentum -testPlan Default \
        -destination "$destination" -derivedDataPath "$dd" -resultBundlePath "$RESULTS/$platform-test.xcresult" || code=1
    # The verdict is read after a failed run too, so the summary shows the counts.
    verdict "$platform" || code=1
    [ "$code" = 0 ] || return 1
    run_step "$platform" uismoke-build xcodebuild build-for-testing -scheme Dokumentum -testPlan UISmoke \
        -destination "$destination" -derivedDataPath "$dd" -resultBundlePath "$RESULTS/$platform-uismoke-build.xcresult"
}

# The fresh worktree, the toolchain, the lock, the device and both platforms. Returns 0 on green.
full_run() {
    local device_name="$1" clean
    WT="$RUN/src"
    git -C "$GATE_REPO" worktree add --detach "$WT" "$HEAD_SHA" > "$LOGS/worktree.log" 2>&1 ||
        { meta reason "git worktree add failed"; return 1; }
    WT_CREATED=1
    if [ "$(git -C "$WT" rev-parse HEAD)" != "$HEAD_SHA" ]; then meta reason "the worktree is not at the head"; return 1; fi
    clean="$(git -C "$WT" status --porcelain --ignored)"
    if [ -n "$clean" ]; then
        log "the fresh worktree is not clean: $clean"
        meta reason "the fresh worktree is not clean"
        return 1
    fi
    if [ -e "$WT/Config/Local.xcconfig" ]; then meta reason "Config/Local.xcconfig exists"; return 1; fi

    if [ "$SELF_TEST" != 1 ]; then select_xcode; fi
    # ci_post_clone.sh and the version line call xcodebuild: under the lock, like every xcodebuild run.
    take_lock
    if ! CI_PRIMARY_REPOSITORY_PATH="$WT" env -u CI_WORKFLOW -u CI_XCODE_CLOUD bash "$WT/ci_scripts/ci_post_clone.sh" \
        > "$LOGS/toolchain.log" 2>&1; then
        log "the toolchain check failed: $LOGS/toolchain.log"
        meta reason "the toolchain check (ci_post_clone.sh) failed"
        return 1
    fi
    meta xcode "$(xcodebuild -version 2>/dev/null | head -n 1)"
    ulimit -S -n "$(open_files_target)" || log "could not raise the open-file limit to $OPEN_FILES"
    log "open files: soft $(ulimit -S -n), hard $(ulimit -H -n)"
    export XCODE_XCCONFIG_FILE=Config/Unsigned.xcconfig
    export TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE=1

    delete_leftover_devices
    create_device "$device_name"
    local code=0
    run_platform ios && run_platform macos || code=1
    delete_device
    [ "$code" = 0 ] && core_step || code=1
    release_lock

    meta bundles "$(cd "$RESULTS" 2>/dev/null && ls -d ./*.xcresult 2>/dev/null | sed "s|^\./|results/|" | tr '\n' ' ')"
    clean="$(git -C "$WT" status --porcelain --ignored)"
    if [ -z "$clean" ]; then meta worktree_clean yes; else meta worktree_clean "no: $(echo "$clean" | head -n 5 | tr '\n' ' ')"; fi
    return "$code"
}

prepare_work() {
    local dir="$1" common main_tree trees line tree
    [ -n "$dir" ] || fail "--work <dir> is missing"
    [ -d "$dir" ] || fail "--work '$dir' is not an existing folder"
    WORK="$(cd "$dir" && pwd -P)"
    common="$(git -C "$GATE_REPO" rev-parse --path-format=absolute --git-common-dir)" || fail "no git repository"
    main_tree="$(cd "$common/.." && pwd -P)"
    case "$WORK/" in
        "$main_tree/"* | "$GATE_REPO/"*) fail "--work '$WORK' lies inside a working tree of this repository" ;;
    esac
    # Every linked worktree too (other sessions' and agents' included). A missing (prunable) one is skipped; the
    # guards are redundant on purpose, since an empty tree would match every --work.
    trees="$(git -C "$GATE_REPO" worktree list --porcelain)" || fail "git worktree list failed"
    while IFS= read -r line; do
        case "$line" in "worktree "*) tree="${line#worktree }" ;; *) continue ;; esac
        [ -d "$tree" ] || continue
        tree="$(cd "$tree" 2>/dev/null && pwd -P)" || continue
        [ -n "$tree" ] || continue
        case "$WORK/" in "$tree/"*) fail "--work '$WORK' lies inside a working tree of this repository ($tree)" ;; esac
    done <<< "$trees"
}

fetch() {
    git -C "$GATE_REPO" fetch -q --no-write-fetch-head origin main:refs/remotes/origin/main "$@" ||
        fail "git fetch failed"
}

# This checkout must be on origin/main: a PR could otherwise change the script that judges it.
self_check() {
    local gate_head
    gate_head="$(git -C "$GATE_REPO" rev-parse HEAD)"
    git -C "$GATE_REPO" merge-base --is-ancestor HEAD refs/remotes/origin/main ||
        fail "this gate checkout (${gate_head:0:7}) is not on origin/main: run the gate from a worktree of origin/main, never from a PR's tree"
    if [ -n "${1:-}" ] && [ "$gate_head" = "$1" ]; then fail "this gate checkout is the PR's head"; fi
    [ -z "$(git -C "$GATE_REPO" status --porcelain -- scripts/pr-gate.sh scripts/app-scope.py)" ] ||
        fail "the gate's own files differ from its commit ${gate_head:0:7}"
    GATE_SHA="$gate_head"
}

pr_head() {
    local file="$RUN_TMP/view.json" sha base cross state
    gh_ pr view "$PR" --repo "$REPO_SLUG" --json headRefOid,baseRefName,isCrossRepository,state > "$file" ||
        fail "gh pr view failed"
    py prview "$file"
}

post() {
    local now base cross state url view
    # The re-check: if the head moved during the run, nothing is posted.
    view="$(pr_head)" || exit 1
    read -r now base cross state <<< "$view"
    [ "$now" = "$HEAD_SHA" ] || fail "the head moved during the run (${HEAD_SHA:0:7} -> ${now:0:7}): nothing posted"
    url="$(gh_ pr comment "$PR" --repo "$REPO_SLUG" --body-file "$RUN/summary.md")" ||
        fail "the summary comment failed: no status posted"
    url="$(printf '%s\n' "$url" | grep -Eo "https://github\.com/[^ ]+#issuecomment-[0-9]+" | tail -n 1)"
    [ -n "$url" ] || fail "no comment URL from gh pr comment: no status posted"
    gh_ api "repos/$REPO_SLUG/statuses/$HEAD_SHA" -f state=success -f context="$CONTEXT" \
        -f description="$DESCRIPTION" -f target_url="$url" > "$RUN/status.json" || fail "posting the status failed"
    log "posted $CONTEXT = success for $HEAD_SHA: $url"
}

# ---------------------------------------------------------------------------------------------------------------------
# Subcommands.

begin() {
    GATE_REPO="$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null)" || fail "the script is not in a git checkout"
    RUN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/pr-gate.XXXXXX")" || fail "mktemp failed"
    trap 'cleanup; find "$RUN_TMP" -delete 2>/dev/null' EXIT
    trap on_signal INT TERM
}

new_run_dir() {
    RUN="$(mktemp -d "$WORK/pr-gate-$1-${HEAD_SHA:0:7}-$(date -u +%Y%m%dT%H%M%SZ)-XXXX")" || fail "cannot create a run folder in $WORK"
    LOGS="$RUN/logs"
    RESULTS="$RUN/results"
    mkdir "$LOGS" "$RESULTS"
    meta started "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}

finish() {
    FINISHED=1
    meta verdict "$1"
    meta ended "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    DESCRIPTION="$(py render "$RUN")" || fail "the summary could not be written"
    log "summary: $RUN/summary.md"
}

cmd_run() {
    PR="$1"
    case "$PR" in '' | *[!0-9]*) fail "usage: run <pr number> --work <dir>" ;; esac
    require_lock
    begin
    require_fakes
    prepare_work "$2"
    local gh_head base cross state view
    view="$(pr_head)" || exit 1
    read -r gh_head base cross state <<< "$view"
    [ "$cross" = false ] || fail "PR #$PR comes from a fork: refused"
    [ "$base" = main ] || fail "PR #$PR is against '$base', not main: refused"
    [ "$state" = OPEN ] || fail "PR #$PR is $state, not open: refused"
    fetch "+refs/pull/$PR/head:refs/remotes/pr-gate/$PR"
    HEAD_SHA="$(git -C "$GATE_REPO" rev-parse --verify -q "refs/remotes/pr-gate/$PR^{commit}")" || fail "no fetched head"
    [ "$HEAD_SHA" = "$gh_head" ] ||
        fail "the fetched head ${HEAD_SHA:0:7} is not gh's headRefOid ${gh_head:0:7}: nothing posted"
    self_check "$HEAD_SHA"
    local main_sha scope
    main_sha="$(git -C "$GATE_REPO" rev-parse refs/remotes/origin/main)"
    git -C "$GATE_REPO" merge-base --is-ancestor refs/remotes/origin/main "$HEAD_SHA" ||
        fail "PR #$PR does not contain main's tip ${main_sha:0:7}: update the branch from main first"
    scope="$(python3 "$SCRIPT_DIR/app-scope.py" --repo "$GATE_REPO" --base refs/remotes/origin/main --head "$HEAD_SHA")"
    new_run_dir "$PR"
    meta kind run
    meta context "$CONTEXT"
    meta pr "$PR"
    meta head "$HEAD_SHA"
    meta origin_main "$main_sha"
    meta strict yes
    meta gate_sha "$GATE_SHA"
    meta scope "$scope"
    meta core_bound "$CORE_TIMEOUT"
    log "PR #$PR, head $HEAD_SHA, scope $scope"
    if [ "$scope" = docs ]; then
        GREEN=1
        finish green
        post
        exit 0
    fi
    local core_answer core_rc
    if [ "$SELF_TEST" = 1 ] && [ -n "${PR_GATE_TEST_SCOPE_CORE_CMD:-}" ]; then
        core_answer="$(bash -c "$PR_GATE_TEST_SCOPE_CORE_CMD")"; core_rc=$?
    else
        core_answer="$(python3 "$SCRIPT_DIR/app-scope.py" --core --repo "$GATE_REPO" \
            --base refs/remotes/origin/main --head "$HEAD_SHA")"; core_rc=$?
    fi
    CORE_SCOPE=core
    if ! core_in_scope "$core_answer" "$core_rc"; then
        CORE_SCOPE=none
        meta core_scope none
    elif [ "$core_answer" = core ] && [ "$core_rc" = 0 ]; then
        meta core_scope core
    else
        meta core_scope "run (answer '${core_answer:0:40}', exit $core_rc)"
    fi
    if ! full_run "$DEVICE_PREFIX$PR-${HEAD_SHA:0:7}"; then
        finish red
        fail "red: nothing posted; summary $RUN/summary.md"
    fi
    GREEN=1
    finish green
    post
}

cmd_check() {
    local sha="$1" main_sha
    require_lock
    begin
    require_fakes
    prepare_work "$2"
    fetch
    HEAD_SHA="$(git -C "$GATE_REPO" rev-parse --verify -q "$sha^{commit}")" || fail "'$sha' is not a commit"
    self_check ""
    main_sha="$(git -C "$GATE_REPO" rev-parse refs/remotes/origin/main)"
    new_run_dir check
    meta kind check
    meta head "$HEAD_SHA"
    meta origin_main "$main_sha"
    meta gate_sha "$GATE_SHA"
    meta scope full
    CORE_SCOPE=always
    meta core_scope always
    meta core_bound "$CORE_TIMEOUT"
    if ! full_run "${DEVICE_PREFIX}check-${HEAD_SHA:0:7}"; then
        finish red
        fail "red; summary $RUN/summary.md"
    fi
    GREEN=1
    finish green
}

cmd_verify() {
    PR="$1"
    case "$PR" in '' | *[!0-9]*) fail "usage: verify <pr number>" ;; esac
    begin
    require_fakes
    local head base cross state comment_id description view result
    view="$(pr_head)" || exit 1
    read -r head base cross state <<< "$view"
    [ -n "$head" ] || fail "no head"
    STATUSES_JSON="$(gh_ api "repos/$REPO_SLUG/commits/$head/statuses?per_page=100")" || fail "reading the statuses failed"
    export STATUSES_JSON
    result="$(py verify "$PR" "$head" "$BOT_LOGIN" "$CONTEXT" "$REPO_SLUG")" || { echo "$result"; fail "verify failed"; }
    echo "$result" | sed '$d'
    comment_id="$(echo "$result" | tail -n 1)"
    case "$comment_id" in '' | *[!0-9]*) fail "verify failed" ;; esac
    description="$(STATUSES_JSON="$STATUSES_JSON" python3 -c 'import json, os, sys
print([s for s in json.loads(os.environ["STATUSES_JSON"]) if s.get("context") == sys.argv[1]][0].get("description") or "")' "$CONTEXT")"
    COMMENT_JSON="$(gh_ api "repos/$REPO_SLUG/issues/comments/$comment_id")" || fail "reading the summary comment failed"
    export COMMENT_JSON
    py verify-comment "$head" "$BOT_LOGIN" "$description" || fail "verify failed"
    log "verified: $CONTEXT = success on $head by $BOT_LOGIN, summary comment $comment_id"
}

# ---------------------------------------------------------------------------------------------------------------------
# Self-test.

# All self-test signals, including probes and emergency cleanup, pass this helper.
test_signal() {
    local signal="$1" p
    shift
    [ "$#" -gt 0 ] || return 1
    for p in "$@"; do
        case "$p" in '' | 0 | 1 | *[!0-9]*) echo "self-test: refused unsafe pid '$p'" >&2; return 1 ;; esac
        [ "$p" -gt 1 ] || return 1
    done
    kill "-$signal" "$@" 2>/dev/null
}

# The EXIT status is captured before reaping strays, which may change $?.
self_test_cleanup() {
    local code="$1" root="$2"
    if [ "$code" != 0 ] || [ "${PR_GATE_KEEP_TEST_TMP:-0}" = 1 ]; then
        echo "self-test evidence: $root"
        return
    fi
    chmod -R u+w "$root" 2>/dev/null
    find "$root" -delete 2>/dev/null
    [ ! -e "$root" ] || echo "self-test: left $root behind" >&2
}

self_test() {
    local failures=0 script here bin origin gate m0 g7 p out code i
    set +u
    script="$SCRIPT_DIR/$(basename "${BASH_SOURCE[0]}")"
    here="$SCRIPT_DIR"
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/pr-gate-test.XXXXXX")" || fail "mktemp failed"
    tmp="$(cd "$tmp" && pwd -P)"
    case "$tmp" in */pr-gate-test.??????) ;; *) fail "unexpected temporary folder '$tmp'" ;; esac
    echo "self-test temporary folder: $tmp"
    trap 'test_exit=$?; reap_strays; self_test_cleanup "$test_exit" "$tmp"' EXIT

    check() {
        if eval "$2"; then echo "ok    $1"; else
            echo "FAIL  $1: $2"
            failures=$((failures + 1))
            if [ -n "${PR_GATE_SELF_TEST_VERBOSE:-}" ]; then sed 's/^/      out: /' "$out"; sed 's/^/      calls: /' "$state/calls.log"; fi
        fi
    }

    # No real git configuration, no real gh login.
    export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$tmp/gitconfig"
    export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
    printf '[commit]\n\tgpgsign = false\n[init]\n\tdefaultBranch = main\n[advice]\n\tdetachedHead = false\n' > "$tmp/gitconfig"
    mkdir -p "$tmp/gh-config"
    export GH_CONFIG_DIR="$tmp/gh-config" GH_TOKEN="" GITHUB_TOKEN="" GH_ENTERPRISE_TOKEN="" GH_HOST="selftest.invalid"
    unset CI_WORKFLOW CI_XCODE_CLOUD

    # The fakes. Every call goes to calls.log, with [lock] when the test lock exists at that moment.
    bin="$tmp/bin"
    state="$tmp/state"
    mkdir -p "$bin" "$state" "$tmp/work" "$tmp/decoy"
    cat > "$bin/gh" <<'EOF'
#!/bin/bash
s="$PR_GATE_FAKE_STATE"
echo "gh $*" >> "$s/calls.log"
case "$1 $2" in
    "pr view")
        n="$(cat "$s/views" 2>/dev/null || echo 0)"; n=$((n + 1)); echo "$n" > "$s/views"
        if [ -f "$s/view$n.json" ]; then cat "$s/view$n.json"; else cat "$s/view1.json"; fi ;;
    "pr comment")
        while [ $# -gt 0 ]; do [ "$1" = --body-file ] && cp "$2" "$s/comment.md"; shift; done
        echo "https://github.com/selftest/dokumentum/pull/7#issuecomment-1001" ;;
    api\ repos/*/statuses/*) echo '{"id": 5001, "state": "success"}' ;;
    api\ repos/*/commits/*) cat "$s/statuses.json" ;;
    api\ repos/*/issues/comments/*) cat "$s/comment.json" ;;
    *) echo "fake gh: unexpected call: $*" >&2; exit 2 ;;
esac
EOF
    cat > "$bin/xcrun" <<'EOF'
#!/bin/bash
s="$PR_GATE_FAKE_STATE"
mark=""; [ -d "$PR_GATE_TEST_LOCK" ] && mark=" [lock]"
echo "xcrun $*$mark" >> "$s/calls.log"
case ",${PR_GATE_FAKE_XCRUN_FAIL:-}," in *",$1-$2,"*) echo "fake xcrun failure $1 $2" >&2; exit 1 ;; esac
case "$1 $2" in
    "simctl list")
        python3 -c 'import json, sys
devices = [dict(zip(("udid", "name", "state"), line.rstrip("\n").split("\t"))) for line in open(sys.argv[1]) if line.strip()]
print(json.dumps({"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-0": devices}}))' "$s/devices.tsv" ;;
    "simctl create")
        n="$(wc -l < "$s/devices.tsv" | tr -d ' ')"; udid="FAKE-UDID-$n-$$"
        printf '%s\t%s\tShutdown\n' "$udid" "$3" >> "$s/devices.tsv"; echo "$udid" ;;
    "simctl bootstatus" | "simctl shutdown") ;;
    "simctl delete")
        awk -F '\t' -v u="$3" '$1 == u { f = 1 } END { exit !f }' "$s/devices.tsv" || exit 1
        awk -F '\t' -v u="$3" '$1 != u' "$s/devices.tsv" > "$s/devices.tmp"; cat "$s/devices.tmp" > "$s/devices.tsv" ;;
    "xcresulttool get")
        kind="$4"; bundle="$(basename "$6" .xcresult)"
        if [ -f "$s/$bundle.$kind.json" ]; then cat "$s/$bundle.$kind.json"; else cat "$s/default.$kind.json"; fi ;;
    *) echo "fake xcrun: unexpected call: $*" >&2; exit 2 ;;
esac
EOF
    cat > "$bin/xcodebuild" <<'EOF'
#!/bin/bash
s="$PR_GATE_FAKE_STATE"
mark=""; [ -d "$PR_GATE_TEST_LOCK" ] && mark=" [lock]"
if [ "$1" = -version ]; then echo "toolchain xcodebuild -version$mark" >> "$s/calls.log"; echo "Xcode 27.2"; echo "Build version 27C00"; exit 0; fi
echo "xcodebuild $* [env $XCODE_XCCONFIG_FILE $TEST_RUNNER_DOKUMENTUM_TEST_TIMEOUT_SCALE $(ulimit -S -n)] [strict ${LIBDISPATCH_COOPERATIVE_POOL_STRICT:-}]$mark" >> "$s/calls.log"
action="$1"; plan=""; platform=""; bundle=""
while [ $# -gt 0 ]; do
    case "$1" in
        -testPlan) plan="$2" ;;
        -destination) case "$2" in *iOS*) platform=ios ;; *macOS*) platform=macos ;; esac ;;
        -resultBundlePath) bundle="$2" ;;
        -derivedDataPath) mkdir -p "$2/Build" ;;
    esac
    shift
done
key="$action-$plan-$platform"
if [ "$key" = "${PR_GATE_FAKE_HANG:-}" ]; then
    python3 -c 'import time; time.sleep(120)' "$s" & child=$!
    echo "$$ $child" > "$s/hang.pids"
    wait "$child"
    exit 1
fi
[ -z "$bundle" ] || mkdir -p "$bundle"
case " ${PR_GATE_FAKE_FAIL:-} " in *" $key "*) echo "fake failure $key"; exit 65 ;; esac
echo "fake ok $key"
EOF
    cat > "$bin/swift" <<'EOF'
#!/bin/bash
s="$PR_GATE_FAKE_STATE"
mark=""; [ -d "$PR_GATE_TEST_LOCK" ] && mark=" [lock]"
echo "swift $* [env ${LIBDISPATCH_COOPERATIVE_POOL_STRICT:-} ${DOKUMENTUM_PLIST_JANITOR:-} ${DOKUMENTUM_TEST_TIMEOUT_SCALE:-} $(ulimit -S -n)]$mark" >> "$s/calls.log"
scratch=.build
while [ $# -gt 0 ]; do
    if [ "$1" = --scratch-path ]; then scratch="$2"; fi
    shift
done
mkdir -p "$scratch"
: > "$scratch/build-marker"
mode="${PR_GATE_FAKE_SWIFT:-}"
case "$mode" in
    hang | hangdeaf)
        python3 -c 'import os, signal, sys, time
state, lock, mode = sys.argv[1:]
if mode == "hangdeaf":
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(state + "/swift-hang.pids", "w") as h:
    h.write("%d %d\n" % (os.getppid(), os.getpid()))
if mode == "hangdeaf":
    while True:
        with open(state + "/calls.log", "a") as h:
            h.write("alive%s\n" % (" [lock]" if os.path.isdir(lock) else ""))
        time.sleep(0.2)
else:
    time.sleep(120)' "$s" "$PR_GATE_TEST_LOCK" "$mode" &
        wait "$!"
        exit 1 ;;
esac
awk 'BEGIN{for(i=0;i<2000;i++) print "CoreData: sql: fake"}'
case "$mode" in
    invalidutf8) printf '\377\n'; echo '✔ Test run with 1 test in 1 suite passed after 0.1 seconds.' ;;
    silent) exit 0 ;;
    fail | failzero)
        echo '✘ Test run with 627 tests in 80 suites failed after 60.0 seconds with 1 issue.'
        [ "$mode" = failzero ]; exit $? ;;
    zero) echo '✔ Test run with 0 tests in 0 suites passed after 0.1 seconds.' ;;
    one) echo '✔ Test run with 1 test in 1 suite passed after 0.1 seconds.' ;;
    known) echo '✔ Test run with 627 tests in 80 suites passed after 1.0 seconds with 2 known issues.' ;;
    *) sleep 1; echo '✔ Test run with 627 tests in 80 suites passed after 60.0 seconds.' ;;
esac
[ "$mode" != passexit1 ]
EOF
    for p in gh xcrun xcodebuild swift; do
        printf '#!/bin/sh\n: > "%s/decoy-called"\nexit 0\n' "$tmp" > "$tmp/decoy/$p"
    done
    chmod +x "$bin"/* "$tmp/decoy"/*
    printf '{"result": "Passed", "passedTests": 1234, "failedTests": 0, "skippedTests": 5, "expectedFailures": 4}\n' > "$state/default.summary.json"
    test_nodes() {
        python3 -c 'import json, sys
print(json.dumps({"testNodes": [{"nodeType": "Test Plan", "name": "Default", "children": [
    {"nodeType": "Unit test bundle", "name": t, "children": [{"nodeType": "Test Suite", "name": "S", "children": [
        {"nodeType": "Test Case", "name": "a()", "result": "Passed"},
        {"nodeType": "Test Case", "name": "b()", "result": "Skipped"},
        {"nodeType": "Test Case", "name": "c()", "result": "Expected Failure"}]}]} for t in sys.argv[1:]]}]}))' "$@"
    }
    test_nodes $TARGETS > "$state/default.tests.json"
    # The macOS count differs from iOS's, so the description shows both.
    printf '{"result": "Passed", "passedTests": 1111, "failedTests": 0, "skippedTests": 0}\n' > "$state/macos-test.summary.json.keep"

    # The repository: a bare origin built with plumbing, and the gate's clone of main.
    origin="$tmp/origin.git"
    git init -q --bare "$origin"
    # Plumbing on the bare origin with an index of its own; never exported, so the inner runs' git is untouched.
    ogit() { GIT_INDEX_FILE="$tmp/index" git --git-dir="$origin" "$@"; }
    # commit <parent or ""> <message> <path>=<text> | <path>=@<file> ...: prints the new commit.
    commit() {
        local parent="$1" message="$2" spec path value blob
        shift 2
        if [ -n "$parent" ]; then ogit read-tree "$parent"; else ogit read-tree --empty; fi
        for spec in "$@"; do
            path="${spec%%=*}"
            value="${spec#*=}"
            case "$value" in
                @*) blob="$(ogit hash-object -w "${value#@}")" ;;
                *) blob="$(printf '%s\n' "$value" | ogit hash-object -w --stdin)" ;;
            esac
            ogit update-index --add --cacheinfo "100644,$blob,$path"
        done
        ogit commit-tree "$(ogit write-tree)" ${parent:+-p "$parent"} -m "$message"
    }
    printf 'import os, sys\nfail = os.environ.get("PR_GATE_FAKE_L10N_FAIL")\nsys.exit(1 if fail and sys.argv[1].endswith(fail) else 0)\n' \
        > "$tmp/check-localization.py"
    m0="$(commit "" base "scripts/pr-gate.sh=@$script" "scripts/app-scope.py=@$here/app-scope.py" \
        "scripts/check-localization.py=@$tmp/check-localization.py" "ci_scripts/ci_post_clone.sh=xcodebuild -version" \
        ".gitignore=build/
.build/" ".xcode-version=27.2" "docs/a.md=a" "README.md=r" "Dokumentum/App.swift=x")"
    git --git-dir="$origin" update-ref refs/heads/main "$m0"
    gate="$tmp/gate"
    git clone -q "$origin" "$gate"
    g7="${m0:0:7}"
    main_tip() { git --git-dir="$origin" rev-parse refs/heads/main; }

    # pr <files...>: a PR #7 on main's tip; gh reports it open, against main, from this repository.
    pr() {
        p="$(commit "$(main_tip)" pr "$@")"
        git --git-dir="$origin" update-ref refs/pull/7/head "$p"
        view 1 "$p"
    }
    view() { printf '{"headRefOid": "%s", "baseRefName": "%s", "isCrossRepository": %s, "state": "%s"}\n' \
        "$2" "${3:-main}" "${4:-false}" "${5:-OPEN}" > "$state/view$1.json"; }

    # gate <case> <args...>: one inner run with fresh fake state; output in $out, exit code in $code.
    reset_state() {
        : > "$state/calls.log"
        printf 'P-1\tiPhone 18 Pro\tShutdown\n' > "$state/devices.tsv"
        for f in view2.json views comment.md hang.pids swift-hang.pids ios-test.summary.json ios-test.tests.json macos-test.tests.json; do
            [ ! -e "$state/$f" ] || find "$state/$f" -delete
        done
        cp "$state/macos-test.summary.json.keep" "$state/macos-test.summary.json"
    }
    # LOCK_ENV sets DOKUMENTUM_BUILD_LOCK (empty, relative or odd for 20a-20g); LOCK_UNSET=1 leaves it out of the env.
    gate() {
        local name="$1" lock_env
        shift
        out="$tmp/out-$name.txt"
        lock_env=(DOKUMENTUM_BUILD_LOCK="${LOCK_ENV-$tmp/lock}")
        [ "${LOCK_UNSET:-}" != 1 ] || lock_env=(-u DOKUMENTUM_BUILD_LOCK)
        env "${lock_env[@]}" PATH="${GATE_PATH:-$bin:$PATH}" PR_GATE_SELF_TEST=1 PR_GATE_TEST_BIN="$bin" PR_GATE_FAKE_STATE="$state" \
            PR_GATE_TEST_REPO=selftest/dokumentum PR_GATE_TEST_LOCK="$tmp/lock" PR_GATE_TEST_LOCK_WAIT="${LOCK_WAIT_S:-30}" \
            PR_GATE_FAKE_FAIL="${FAKE_FAIL:-}" PR_GATE_FAKE_L10N_FAIL="${FAKE_L10N:-}" PR_GATE_FAKE_HANG="${FAKE_HANG:-}" \
            PR_GATE_FAKE_XCRUN_FAIL="${FAKE_XCRUN:-}" \
            PR_GATE_FAKE_SWIFT="${FAKE_SWIFT:-}" PR_GATE_TEST_CORE_TIMEOUT="${CORE_BOUND:-30}" \
            PR_GATE_TEST_CORE_POLL="${CORE_INTERVAL:-0.2}" PR_GATE_TEST_SCOPE_CORE_CMD="${SCOPE_CORE_CMD:-}" \
            bash "${GATE_SCRIPT:-$gate/scripts/pr-gate.sh}" "$@" > "$out" 2>&1
        code=$?
        return "$code"
    }
    calls() { grep -c -- "$1" "$state/calls.log"; }
    posted() { grep -q "^gh api repos/selftest/dokumentum/statuses/" "$state/calls.log"; }
    commented() { grep -q "^gh pr comment" "$state/calls.log"; }
    nothing_posted() { ! posted && ! commented; }
    builds() { grep -c "^xcodebuild" "$state/calls.log"; }
    worktrees() { git -C "$gate" worktree list | wc -l | tr -d ' '; }
    no_leftovers() {
        [ ! -e "$tmp/lock" ] && [ "$(worktrees)" = 1 ] && ! grep -q dokumentum-gate- "$state/devices.tsv" &&
            [ -z "$(find "$tmp/work" -maxdepth 2 \( -name 'dd-*' -o -name spm-core \))" ]
    }

    gone() {
        local p
        for p in "$@"; do test_signal 0 "$p" && return 1; done
        return 0
    }
    stopped() {
        local p
        for p in "$@"; do
            case "$(ps -o stat= -p "$p" 2>/dev/null)" in *T*) return 0 ;; esac
        done
        return 1
    }
    strays() {
        python3 - "$tmp" <<'PY'
import glob, os, subprocess, sys
root = sys.argv[1]
sleepers = set()
for path in glob.glob(root + "/work/*/poll-sleeper.pid"):
    with open(path) as h:
        sleepers.add(h.read().strip())
rows = subprocess.check_output(["ps", "-A", "-o", "pid=", "-o", "stat=", "-o", "args="], text=True)
for row in rows.splitlines():
    pid, stat, command = row.strip().split(None, 2)
    if int(pid) == os.getpid() or command.startswith("ps -A "):
        continue
    if "Z" not in stat and (root in command or (pid in sleepers and command.startswith("sleep "))):
        print(pid)
PY
    }
    reap_strays() {
        local left
        left="$(strays)"
        if [ -n "$left" ]; then
            # shellcheck disable=SC2086
            test_signal CONT $left
            # shellcheck disable=SC2086
            test_signal KILL $left
        fi
    }
    summary_dir() { sed -n 's/^pr-gate: summary: \(.*\)\/summary.md$/\1/p' "$out"; }
    plain_red() {
        [ "$code" != 0 ] && nothing_posted && grep -qx '## Pre-merge gate: red' "$run_dir/summary.md" &&
            ! grep -q '^- Stopped:' "$run_dir/summary.md"
    }
    want_case() { [ -z "${PR_GATE_SELF_TEST_CASE:-}" ] || [ "$PR_GATE_SELF_TEST_CASE" = "$1" ]; }
    hook() { env PR_GATE_SELF_TEST=1 PR_GATE_TEST_REPO=x PR_GATE_TEST_LOCK=x bash "$gate/scripts/pr-gate.sh" "$@"; }
    local run_dir mode case_id start elapsed gate_pid hang_pids sleeper bg before
    # The verify fixture (16a, 20e): the bot's success status on the head $p and its summary comment.
    local desc="Default passed: iOS 1,234, macOS 1,111; UISmoke built; gate $g7"
    statuses() { printf '[{"id": 5001, "context": "app-tests", "state": "%s", "description": "%s", "target_url": "https://github.com/selftest/dokumentum/pull/7#issuecomment-1001", "creator": {"login": "%s"}}, {"id": 1, "context": "other", "state": "success", "creator": {"login": "x"}}]\n' "$1" "$desc" "$2" > "$state/statuses.json"; }
    verify_fixture() {
        statuses success robert-dot-pklnx-bot
        printf '{"user": {"login": "robert-dot-pklnx-bot"}, "body": "## Pre-merge gate: green\\n- PR #7, head `%s`\\n- Status: `app-tests` = success, \\"%s\\".\\n"}\n' "$p" "$desc" > "$state/comment.json"
    }
    run_dirs() { find "$tmp/work" -maxdepth 1 -name 'pr-gate-*' | wc -l | tr -d ' '; }
    # 20a-20e. The build lock comes from DOKUMENTUM_BUILD_LOCK: `run` and `check` refuse to start without a usable
    # value, before any gh call, build or run folder; `verify` does not need it.
    refused_before_start() {
        [ "$code" != 0 ] && [ ! -s "$state/calls.log" ] && [ "$(run_dirs)" = "$before" ] && [ ! -e "$tmp/lock" ]
    }
    if want_case 20a; then
        reset_state; pr "Dokumentum/App.swift=y"; before="$(run_dirs)"
        LOCK_ENV="" gate 20a run 7 --work "$tmp/work"
        check "20a run with DOKUMENTUM_BUILD_LOCK empty: refused, nothing done" 'refused_before_start && grep -qF "the build lock is not set: DOKUMENTUM_BUILD_LOCK (process.md, section 6); nothing done" "$out"'
        reset_state
        LOCK_UNSET=1 gate 20a-unset run 7 --work "$tmp/work"
        check "20a run with DOKUMENTUM_BUILD_LOCK unset: refused, nothing done" 'refused_before_start && grep -qF "the build lock is not set: DOKUMENTUM_BUILD_LOCK" "$out"'
    fi
    if want_case 20b; then
        reset_state; before="$(run_dirs)"
        LOCK_ENV="" gate 20b check "$m0" --work "$tmp/work"
        check "20b check with DOKUMENTUM_BUILD_LOCK empty: refused, nothing done" 'refused_before_start && grep -qF "the build lock is not set: DOKUMENTUM_BUILD_LOCK" "$out"'
    fi
    if want_case 20c; then
        reset_state; pr "Dokumentum/App.swift=y"; before="$(run_dirs)"
        LOCK_ENV="lock" gate 20c run 7 --work "$tmp/work"
        check "20c a relative DOKUMENTUM_BUILD_LOCK is refused" 'refused_before_start && grep -qF "the build lock '\''lock'\'' (DOKUMENTUM_BUILD_LOCK) is not an absolute path" "$out"'
    fi
    if want_case 20d; then
        reset_state; pr "Dokumentum/App.swift=y"; before="$(run_dirs)"
        LOCK_ENV="$tmp/missing/lock" gate 20d run 7 --work "$tmp/work"
        check "20d a DOKUMENTUM_BUILD_LOCK without its parent folder is refused" 'refused_before_start && grep -qF "the build lock'\''s parent folder '\''$tmp/missing'\'' (DOKUMENTUM_BUILD_LOCK) does not exist" "$out" && [ ! -e "$tmp/missing" ]'
        reset_state; before="$(run_dirs)"
        LOCK_ENV="$tmp/other-lock" gate 20d-other run 7 --work "$tmp/work"
        check "20d in self-test mode only the self-test's lock is accepted" 'refused_before_start && grep -qF "not the self-test'\''s lock" "$out" && [ ! -e "$tmp/other-lock" ]'
    fi
    if want_case 20e; then
        reset_state; pr "Dokumentum/App.swift=y"; verify_fixture
        LOCK_ENV="" gate 20e verify 7
        check "20e verify with DOKUMENTUM_BUILD_LOCK empty still verifies" '[ $code = 0 ] && grep -q "verified: app-tests = success on $p by robert-dot-pklnx-bot" "$out"'
        LOCK_UNSET=1 gate 20e-unset verify 7
        check "20e verify with DOKUMENTUM_BUILD_LOCK unset still verifies" '[ $code = 0 ] && grep -q "verified: app-tests = success on $p by robert-dot-pklnx-bot" "$out"'
    fi
    # 20g. The odd absolute values the agent block refuses (the root, a root-level name, a trailing slash) are refused at
    # once with their own message, not after the lock wait or as "not the self-test's lock".
    if want_case 20g; then
        for case_id in root:/ name:/lock slash:"$tmp/lock/"; do
            reset_state; pr "Dokumentum/App.swift=y"; before="$(run_dirs)"
            LOCK_ENV="${case_id#*:}" gate "20g-${case_id%%:*}" run 7 --work "$tmp/work"
            check "20g the lock value '${case_id#*:}' is refused at once" 'refused_before_start && grep -qF "the build lock '\''${case_id#*:}'\'' (DOKUMENTUM_BUILD_LOCK) is not usable: the root, a root-level name or a trailing slash; nothing done" "$out"'
        done
    fi
    # 20f. require_lock comes first: with a missing --work folder and a missing TMPDIR as well, the refusal names the
    # lock, not the folder (prepare_work) or mktemp (begin), so a require_lock moved behind either is caught.
    if want_case 20f; then
        reset_state; pr "Dokumentum/App.swift=y"; before="$(run_dirs)"
        TMPDIR="$tmp/no-tmpdir" LOCK_ENV="" gate 20f run 7 --work "$tmp/no-work"
        check "20f run: the empty lock is refused before begin and prepare_work" 'refused_before_start && grep -qF "the build lock is not set: DOKUMENTUM_BUILD_LOCK" "$out" && ! grep -qF -e "--work" -e "mktemp" "$out"'
        reset_state; before="$(run_dirs)"
        TMPDIR="$tmp/no-tmpdir" LOCK_ENV="" gate 20f-check check "$m0" --work "$tmp/no-work"
        check "20f check: the empty lock is refused before begin and prepare_work" 'refused_before_start && grep -qF "the build lock is not set: DOKUMENTUM_BUILD_LOCK" "$out" && ! grep -qF -e "--work" -e "mktemp" "$out"'
    fi

    if want_case 19; then
        local cleanup_dir cleanup_output
        cleanup_dir="$(mktemp -d "$tmp/pr-gate-test.XXXXXX")"
        : > "$cleanup_dir/marker"
        PR_GATE_KEEP_TEST_TMP=0 self_test_cleanup 0 "$cleanup_dir"
        check "19 a successful self-test deletes its temporary folder" '[ ! -e "$cleanup_dir" ]'
        cleanup_dir="$(mktemp -d "$tmp/pr-gate-test.XXXXXX")"
        cleanup_output="$(PR_GATE_KEEP_TEST_TMP=0 self_test_cleanup 1 "$cleanup_dir")"
        check "19 a failed self-test keeps and names its evidence" '[ -d "$cleanup_dir" ] && [ "$cleanup_output" = "self-test evidence: $cleanup_dir" ]'
        cleanup_output="$(PR_GATE_KEEP_TEST_TMP=1 self_test_cleanup 0 "$cleanup_dir")"
        check "19 opt-in keeps and names successful evidence" '[ -d "$cleanup_dir" ] && [ "$cleanup_output" = "self-test evidence: $cleanup_dir" ]'
        cleanup_output="$(find() { return 1; }; PR_GATE_KEEP_TEST_TMP=0 self_test_cleanup 0 "$cleanup_dir" 2>&1)"
        check "19 a failed deletion warns that the folder was left behind" '[ "$cleanup_output" = "self-test: left $cleanup_dir behind" ]'
    fi

    if want_case 10c; then
        # The hook sends HUP after mkdir succeeds but before take_lock records ownership.
        out="$tmp/out-10c.txt"
        hook _take_lock_hup "$tmp/hup-lock" > "$out" 2>&1; code=$?
        check "10c HUP during lock acquisition is deferred until ownership is recorded" '[ $code = 143 ] && grep -q interrupted "$out" && grep -q "released the build lock" "$out" && [ ! -e "$tmp/hup-lock" ]'
    fi

    if want_case 0b; then
        mkdir "$tmp/swift-decoy"
        cp "$tmp/decoy/swift" "$tmp/swift-decoy/swift"
        reset_state; pr "Packages/DokumentumCore/Sources/A.swift=y"
        GATE_PATH="$tmp/swift-decoy:$bin:$PATH" gate 0b run 7 --work "$tmp/work"
        check "0b a real swift is refused" '[ $code != 0 ] && grep -q "swift is .*not the self-test.s fake" "$out" && [ ! -e "$tmp/decoy-called" ] && [ "$(calls "^swift ")" = 0 ]'
    fi

    if want_case 18a2; then
        check "18a2 exactly one documented command, with matching skips" 'py core-skips "$SCRIPT_DIR/../docs/development/testing.md" "${CORE_SKIPS[@]}"'
    fi

    if want_case 18k; then
        sleep 30 & p=$!
        check "18k empty, zero and one are refused by the predicate" '! hook _kt_root_ok "" && ! hook _kt_root_ok 0 && ! hook _kt_root_ok 1'
        check "18k a foreign child is refused without a signal" '! hook _kt_root_ok "$p" && test_signal 0 "$p" && ! stopped "$p"'
        check "18k a real child is accepted" 'hook _kt_root_ok_child'
        test_signal TERM "$p"; wait "$p" 2>/dev/null
    fi

    if want_case 18d2; then
        check "18d2 only exact none, exit zero skips" '! hook _core_in_scope none 0'
        for mode in "" core None "none "; do
            check "18d2 answer '$mode' runs" 'hook _core_in_scope "$mode" 0'
        done
        check "18d2 errors run" 'hook _core_in_scope "Traceback…" 1 && hook _core_in_scope none 1 && hook _core_in_scope "" 2'
        reset_state; pr "Dokumentum/App.swift=y"
        SCOPE_CORE_CMD="python3 -c 'import sys; sys.exit(1)'" gate 18d2 run 7 --work "$tmp/work"
        run_dir="$(summary_dir)"
        check "18d2 a crashed scope command runs Core" '[ $code = 0 ] && [ "$(calls "^swift ")" = 1 ] && grep -qF "run (answer '\'''\'', exit 1)" "$run_dir/meta.txt"'
    fi

    for case_id in 18a 18b 18b2 18b3 18d 18e 18e2 18e3 18e4 18e5 18f 18g 18i; do
        want_case "$case_id" || continue
        reset_state; pr "Packages/DokumentumCore/Sources/A.swift=y"
        mode=""
        case "$case_id" in
            18b) mode=fail ;; 18b2) mode=failzero ;; 18b3) mode=passexit1 ;;
            18e) mode=zero ;; 18e2) mode=silent ;; 18e3) mode=one ;; 18e4) mode=known ;;
            18e5) mode=invalidutf8 ;;
            18d) pr "Dokumentum/App.swift=y" ;;
            18i) pr "Packages/DokumentumKit/Sources/DokumentumTestSupport/Waiting.swift=y" ;;
        esac
        if [ "$case_id" = 18g ]; then
            gate "$case_id" check "$m0" --work "$tmp/work"
        elif [ "$case_id" = 18f ]; then
            FAKE_FAIL=test-without-building-Default-ios gate "$case_id" run 7 --work "$tmp/work"
        else
            FAKE_SWIFT="$mode" gate "$case_id" run 7 --work "$tmp/work"
        fi
        run_dir="$(summary_dir)"
        case "$case_id" in
            18a)
                check "18a green, one swift call" '[ $code = 0 ] && [ "$(calls "^swift ")" = 1 ]'
                check "18a exact arguments, strict environment, raised files, lock" 'grep -qxF "swift test --package-path Packages/DokumentumCore --scratch-path $run_dir/spm-core ${CORE_SKIPS[*]} [env 1 0 1 $(open_files_target)] [lock]" "$state/calls.log"'
                check "18a after all six builds and device deletion" '[ "$(sed -n "/^swift /q; /^xcodebuild/p" "$state/calls.log" | wc -l | tr -d " ")" = 6 ] && sed -n "/^swift /q; /^xcrun simctl delete FAKE-UDID-/p" "$state/calls.log" | grep -q .'
                check "18a passed row and description" 'grep -Eq "ok, [0-9]+ s; 627 tests" "$run_dir/summary.md" && grep -q "Core one-thread passed" "$state/comment.md"'
                check "18a SQL filter and its count" '! grep -q "^CoreData:" "$run_dir/logs/core-one-thread.log" && [ "$(tail -n 1 "$run_dir/logs/core-one-thread.log")" = "pr-gate: left out 2000 CoreData lines" ]'
                check "18a clean worktree" 'grep -q "worktree_clean.*yes" "$run_dir/meta.txt"' ;;
            18b | 18b3)
                check "$case_id failed exit is plain red" 'plain_red && grep -q "failed (exit 1)" "$run_dir/summary.md"' ;;
            18b2)
                check "18b2 failed summary with exit zero is red" 'plain_red && grep -q "failed (exit 0, summary says failed)" "$run_dir/summary.md"' ;;
            18d)
                check "18d skipped by scope" '[ $code = 0 ] && [ "$(calls "^swift ")" = 0 ] && [ "$(builds)" = 6 ] && grep -q "skipped by scope" "$run_dir/summary.md" && grep -q "Core one-thread: not in scope" "$state/comment.md"' ;;
            18e | 18e2)
                check "$case_id no passed test is red" 'plain_red && grep -q "no passed test" "$run_dir/summary.md"' ;;
            18e3)
                check "18e3 singular test passes" '[ $code = 0 ] && grep -Eq "ok, [0-9]+ s; 1 test \|" "$run_dir/summary.md"' ;;
            18e4)
                check "18e4 known issues pass and are shown apart" '[ $code = 0 ] && grep -Eq "ok, [0-9]+ s; 627 tests, 2 known issues" "$run_dir/summary.md"' ;;
            18e5)
                check "18e5 invalid UTF-8 does not hide a passed summary" '[ $code = 0 ] && grep -Eq "ok, [0-9]+ s; 1 test \|" "$run_dir/summary.md" && ! grep -q UnicodeDecodeError "$out"' ;;
            18f)
                check "18f Default red leaves Core not run" '[ $code != 0 ] && [ "$(calls "^swift ")" = 0 ] && grep -qF "STRICT=1" "$run_dir/summary.md" && grep "Core on a one-thread" "$run_dir/summary.md" | grep -q "not run"' ;;
            18g | 18i)
                check "$case_id Core runs once" '[ $code = 0 ] && [ "$(calls "^swift ")" = 1 ]' ;;
        esac
        check "$case_id no strays or leftovers" '[ -z "$(strays)" ] && no_leftovers'
        reap_strays
    done

    for case_id in 18c 18c2 18c3 18h 18h2; do
        want_case "$case_id" || continue
        reset_state; pr "Packages/DokumentumCore/Sources/A.swift=y"
        start="$(date +%s)"
        mode=hang
        case "$case_id" in 18c2 | 18c3) mode=hangdeaf ;; esac
        if [ "$case_id" = 18c ] || [ "$case_id" = 18c2 ]; then
            CORE_BOUND=2 FAKE_SWIFT="$mode" gate "$case_id" run 7 --work "$tmp/work"
        else
            before="$(find "$tmp/work" -name summary.md | wc -l)"
            if [ "$case_id" = 18c3 ]; then
                CORE_BOUND=2 FAKE_SWIFT="$mode" gate "$case_id" run 7 --work "$tmp/work" &
            else
                CORE_INTERVAL=5 FAKE_SWIFT="$mode" gate "$case_id" run 7 --work "$tmp/work" &
            fi
            bg=$!
            out="$tmp/out-$case_id.txt"
            for i in $(seq 1 300); do [ -s "$state/swift-hang.pids" ] && break; sleep 0.1; done
            gate_pid="$(ps -A -o pid= -o ppid= -o args= | awk -v bg="$bg" '$2 == bg && /pr-gate.sh run/ { print $1 }')"
            if [ "$case_id" = 18c3 ]; then
                for i in $(seq 1 300); do grep -q "freezing the step.s tree" "$out" && break; sleep 0.1; done
                sleep 1
            fi
            run_dir="$(sed -n 's|^swift .* --scratch-path \(.*\)/spm-core --skip .*|\1|p' "$state/calls.log")"
            sleeper="$(cat "$run_dir/poll-sleeper.pid" 2>/dev/null)"
            if [ "$case_id" = 18h2 ]; then test_signal HUP "$gate_pid"; else test_signal TERM "$gate_pid"; fi
            wait "$bg"; code=$?
        fi
        elapsed=$(($(date +%s) - start))
        hang_pids="$(cat "$state/swift-hang.pids" 2>/dev/null)"
        run_dir="$(summary_dir)"
        # The hang check runs before cleanup of a deliberately broken implementation in counter-proofs.
        # shellcheck disable=SC2086
        check "$case_id hanging tree gone, no stopped process or stray" '[ -n "$hang_pids" ] && gone $hang_pids && ! stopped $hang_pids && [ -z "$(strays)" ]'
        case "$case_id" in
            18c | 18c2)
                check "$case_id bounded plain red" '[ "$elapsed" -lt 20 ] && plain_red && grep -q "timed out after 2 s (bound 2 s)" "$run_dir/summary.md" && grep -q "$(printf "core\tone-thread\t124\t")" "$run_dir/steps.tsv"'
                check "$case_id timeout before releasing lock" 'sed -n "/timed out/,$ p" "$out" | grep -q "released the build lock"' ;;
            18c3)
                check "18c3 deferred signal exits 143, KILL before interrupted" '[ $code = 143 ] && sed -n "/^pr-gate: KILL:/,$ p" "$out" | grep -q "interrupted"' ;;
            18h | 18h2)
                if [ "$case_id" = 18h ]; then
                    check "18h TERM exits 143 and logs interrupted" '[ $code = 143 ] && grep -q interrupted "$out"'
                else
                    check "18h2 HUP exits 129" '[ $code = 129 ]'
                fi
                check "$case_id poll sleeper gone and no summary" '[ -n "$sleeper" ] && gone "$sleeper" && [ "$(find "$tmp/work" -name summary.md | wc -l)" = "$before" ]' ;;
        esac
        if [ "$mode" = hangdeaf ]; then
            # The tree-gone check above pins termination; a periodic "alive [lock]" line cannot pin release timing.
            if [ "$case_id" = 18c2 ]; then
                p="${hang_pids##* }"
                check "18c2 deaf pid named after TERM and in KILL" 'grep "still alive after TERM:" "$run_dir/logs/core-one-thread.log" | grep -qw "$p" && grep "^pr-gate: KILL:" "$run_dir/logs/core-one-thread.log" | grep -qw "$p"'
            fi
        fi
        check "$case_id lock, worktree and scratch freed" 'no_leftovers'
        reap_strays
    done

    if [ -n "${PR_GATE_SELF_TEST_CASE:-}" ]; then
        echo "pr-gate self-test ($PR_GATE_SELF_TEST_CASE): $failures failed."
        [ "$failures" = 0 ]
        return
    fi

    # 0. The guard: in self-test mode a gh, xcrun or xcodebuild that is not the fake is refused before any call.
    reset_state
    pr "Dokumentum/App.swift=y"
    GATE_PATH="$tmp/decoy:$bin:$PATH" gate 0 run 7 --work "$tmp/work"
    check "0 a real gh is refused in self-test mode" '[ $code != 0 ] && grep -q "not the self-test.s fake" "$out" && [ ! -e "$tmp/decoy-called" ] && [ ! -s "$state/calls.log" ]'

    # 14. Step 1: a fork, another base, a PR that is not open.
    reset_state; pr "Dokumentum/App.swift=y"; view 1 "$p" main true
    gate 14a run 7 --work "$tmp/work"
    check "14 a fork is refused" '[ $code != 0 ] && grep -q "from a fork" "$out" && [ "$(builds)" = 0 ] && nothing_posted'
    reset_state; view 1 "$p" release/1.0
    gate 14b run 7 --work "$tmp/work"
    check "14 another base is refused" '[ $code != 0 ] && grep -q "not main" "$out" && [ "$(builds)" = 0 ] && nothing_posted'
    reset_state; view 1 "$p" main false CLOSED
    gate 14c run 7 --work "$tmp/work"
    check "14 a closed PR is refused" '[ $code != 0 ] && grep -q "not open" "$out" && [ "$(builds)" = 0 ] && nothing_posted'

    # 1. The fetched head differs from gh's headRefOid.
    reset_state; pr "Dokumentum/App.swift=y"; view 1 "$m0"
    gate 1 run 7 --work "$tmp/work"
    check "1 a fetched head other than headRefOid is refused" '[ $code != 0 ] && grep -q "is not gh.s headRefOid" "$out" && [ "$(builds)" = 0 ] && nothing_posted'

    # 5. Green on both platforms: one comment, then one status for the fetched SHA; everything cleaned up.
    reset_state; pr "Dokumentum/App.swift=y"
    gate 5 run 7 --work "$tmp/work"
    check "5 green: exit 0" '[ $code = 0 ]'
    check "5 one comment, then one status" '[ "$(calls "^gh pr comment")" = 1 ] && [ "$(calls "^gh api repos/selftest/dokumentum/statuses/")" = 1 ] && grep -n "^gh" "$state/calls.log" | grep -A1 "pr comment" | tail -n 1 | grep -q "statuses/"'
    check "5 the status: success, app-tests, the fetched SHA, the comment URL" 'grep "^gh api" "$state/calls.log" | grep -F "statuses/$p -f state=success -f context=app-tests -f description=Default passed: iOS 1,234, macOS 1,111; UISmoke built; Core one-thread: not in scope; gate $g7 -f target_url=https://github.com/selftest/dokumentum/pull/7#issuecomment-1001" > /dev/null'
    check "5 six builds, iOS first, Default then UISmoke" '[ "$(builds)" = 6 ] && [ "$(grep "^xcodebuild" "$state/calls.log" | cut -d " " -f 1,2,8 | tr "\n" ";")" = "xcodebuild build-for-testing platform=iOS;xcodebuild test-without-building platform=iOS;xcodebuild build-for-testing platform=iOS;xcodebuild build-for-testing platform=macOS;xcodebuild test-without-building platform=macOS;xcodebuild build-for-testing platform=macOS;" ]'
    check "5 the plans: Default, Default, UISmoke per platform" '[ "$(grep -o "testPlan [A-Za-z]*" "$state/calls.log" | tr "\n" ";")" = "testPlan Default;testPlan Default;testPlan UISmoke;testPlan Default;testPlan Default;testPlan UISmoke;" ]'
    check "5 iOS runs on the created device, by UDID" 'grep "^xcodebuild" "$state/calls.log" | head -n 1 | grep -q "platform=iOS Simulator,id=FAKE-UDID-"'
    check "5 unsigned, scale 1, open files raised, no strict pool, under the lock" '[ "$(grep -c "^xcodebuild.*\[env Config/Unsigned.xcconfig 1 $(open_files_target)\] \[strict \] \[lock\]$" "$state/calls.log")" = 6 ]'
    check "5 the toolchain check and the version line run under the lock" '[ "$(grep -c "^toolchain xcodebuild -version \[lock\]$" "$state/calls.log")" = 2 ] && [ "$(grep -c "^toolchain" "$state/calls.log")" = 2 ]'
    check "5 the device lives under the lock" '[ "$(grep -E "^xcrun simctl (list|create|bootstatus|shutdown|delete)" "$state/calls.log" | grep -vc "\[lock\]$")" = 0 ] && grep -q "^xcrun simctl create dokumentum-gate-7-${p:0:7} com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0" "$state/calls.log"'
    check "5 no device, lock, worktree or derived data left" 'no_leftovers'
    check "5 expected failures are counted apart" 'grep -qF "| DokumentumKitTests | 1 / 0 / 1 / 1 | 1 / 0 / 1 / 1 |" "$state/comment.md" && grep -qF "| iOS | ok, " "$state/comment.md" && grep -qF "1,234 / 0 / 5 / 4, ok" "$state/comment.md" && grep -qF "1,111 / 0 / 0 / 0, ok" "$state/comment.md"'
    check "5 the summary comment names the head and the description" 'grep -q "^## Pre-merge gate: green" "$state/comment.md" && grep -qF "$p" "$state/comment.md" && grep -qF "\"Default passed: iOS 1,234, macOS 1,111; UISmoke built; Core one-thread: not in scope; gate $g7\"" "$state/comment.md" && grep -q "skipped by scope" "$state/comment.md"'
    # Kept for the path checks at the end (case 5 is the only green run; reset_state deletes comment.md).
    local green_run
    green_run="$(summary_dir)"
    cp "$state/comment.md" "$tmp/green-comment.md"
    grep "^gh api repos/selftest/dokumentum/statuses/" "$state/calls.log" > "$tmp/green-status.txt"

    # 6. A failed iOS test run, iOS build, iOS localisation check, or macOS-only test failure: red, nothing posted.
    reset_state; pr "Dokumentum/App.swift=y"
    printf '{"result": "Failed", "passedTests": 10, "failedTests": 1, "skippedTests": 0}\n' > "$state/ios-test.summary.json"
    FAKE_FAIL="test-without-building-Default-ios" gate 6a run 7 --work "$tmp/work"
    check "6 an iOS test failure: red, nothing posted" '[ $code != 0 ] && nothing_posted && grep -q "nothing posted" "$out" && [ "$(builds)" = 2 ]'
    local run_dir
    run_dir="$(sed -n "s/^pr-gate: summary: \(.*\)\/summary.md$/\1/p" "$out")"
    check "6 the red summary stays, with the result bundles; no derived data" '[ -n "$run_dir" ] && grep -qx "## Pre-merge gate: red" "$run_dir/summary.md" && ! grep -q "^- Stopped:" "$run_dir/summary.md" && [ -d "$run_dir/results/ios-test.xcresult" ] && [ -d "$run_dir/logs" ] && no_leftovers'
    check "18f case 6a leaves Core not run" '[ "$(calls "^swift ")" = 0 ] && grep "Core on a one-thread" "$run_dir/summary.md" | grep -q "not run"'
    reset_state
    FAKE_FAIL="build-for-testing-Default-ios" gate 6b run 7 --work "$tmp/work"
    check "6 a failed iOS build: red, nothing posted" '[ $code != 0 ] && nothing_posted && [ "$(builds)" = 1 ] && no_leftovers'
    reset_state
    FAKE_L10N="dd-ios" gate 6c run 7 --work "$tmp/work"
    check "6 a failed localisation check: red, nothing posted" '[ $code != 0 ] && nothing_posted && [ "$(builds)" = 1 ] && no_leftovers'
    reset_state
    printf '{"result": "Failed", "passedTests": 1110, "failedTests": 1, "skippedTests": 0}\n' > "$state/macos-test.summary.json"
    gate 6d run 7 --work "$tmp/work"
    check "6 a macOS-only failure (exit 0, result Failed): red, nothing posted" '[ $code != 0 ] && nothing_posted && [ "$(builds)" = 5 ] && grep -q "macos: result Failed" "$out" && no_leftovers'

    # 7. A Default target with no tests on one platform.
    reset_state
    test_nodes DokumentumKitTests DokumentumTestSupportTests DokumentumTests > "$state/macos-test.tests.json"
    gate 7 run 7 --work "$tmp/work"
    check "7 a Default target with 0 tests: red" '[ $code != 0 ] && nothing_posted && grep -q "macos: DokumentumCoreTests has no passed test" "$out"'
    # 7b. A target whose only results are expected failures has no passed test: red.
    reset_state
    test_nodes DokumentumKitTests DokumentumTestSupportTests DokumentumTests | python3 -c 'import json, sys
data = json.load(sys.stdin)
data["testNodes"][0]["children"].append({"nodeType": "Unit test bundle", "name": "DokumentumCoreTests", "children": [
    {"nodeType": "Test Case", "name": "k()", "result": "Expected Failure"}]})
print(json.dumps(data))' > "$state/macos-test.tests.json"
    gate 7b run 7 --work "$tmp/work"
    check "7 a target with only expected failures: red" '[ $code != 0 ] && nothing_posted && grep -q "macos: DokumentumCoreTests has no passed test" "$out" && [ "$(builds)" = 5 ]'

    # 8. The head moves during the run (gh's re-check answers another SHA).
    reset_state; pr "Dokumentum/App.swift=y"; view 2 "$m0"
    gate 8 run 7 --work "$tmp/work"
    check "8 the head moved before posting: nothing posted" '[ $code != 0 ] && grep -q "head moved" "$out" && nothing_posted && [ "$(builds)" = 6 ] && no_leftovers'

    # 9. Docs only, then docs and a Swift file, then docs and a *.md in the app's folder.
    reset_state; pr "docs/a.md=b" "README.md=s" "docs/new.md=n"
    gate 9a run 7 --work "$tmp/work"
    check "9a docs only calls no swift" '[ "$(calls "^swift ")" = 0 ]'
    check "9 docs only: the status without a build" '[ $code = 0 ] && [ "$(builds)" = 0 ] && ! grep -q "^xcrun" "$state/calls.log" && grep "^gh api" "$state/calls.log" | grep -qF "statuses/$p -f state=success -f context=app-tests -f description=docs only: no app build; gate $g7 -f target_url="'
    reset_state; pr "docs/a.md=b" "Dokumentum/App.swift=z"
    gate 9b run 7 --work "$tmp/work"
    check "9 docs and a Swift file: full" '[ $code = 0 ] && [ "$(builds)" = 6 ]'
    reset_state; pr "docs/a.md=b" "Dokumentum/Notes.md=n"
    gate 9c run 7 --work "$tmp/work"
    check "9 docs and Dokumentum/Notes.md: full" '[ $code = 0 ] && [ "$(builds)" = 6 ]'

    # 10. An agent's empty lock: the gate waits, never removes it, and runs after the agent's rmdir.
    reset_state; pr "Dokumentum/App.swift=y"
    mkdir "$tmp/lock"
    gate 10a run 7 --work "$tmp/work" &
    local bg=$!
    for i in $(seq 1 300); do grep -q "waiting for the build lock" "$tmp/out-10a.txt" 2>/dev/null && break; sleep 0.1; done
    check "10 it waits for a held lock, builds nothing meanwhile" 'grep -q "waiting for the build lock" "$tmp/out-10a.txt" && [ "$(builds)" = 0 ] && [ -d "$tmp/lock" ]'
    rmdir "$tmp/lock"
    wait "$bg"; code=$?; out="$tmp/out-10a.txt"
    check "10 it runs after the agent's rmdir and frees its own lock" '[ $code = 0 ] && [ "$(builds)" = 6 ] && posted && no_leftovers'
    reset_state
    mkdir "$tmp/lock"
    LOCK_WAIT_S=1 gate 10b run 7 --work "$tmp/work"
    check "10 a lock that stays held: fails, and the agent's lock is never removed" '[ $code != 0 ] && grep -q "not free after 1s" "$out" && [ -d "$tmp/lock" ] && [ "$(builds)" = 0 ] && nothing_posted'
    # The run folder from the fail hook's line or from finish's, whichever comes first; the stopped heading and reason.
    red_summary() {
        local d
        d="$(sed -n -e "s/^pr-gate: red: nothing posted; summary \(.*\)\/summary.md$/\1/p" \
            -e "s/^pr-gate: summary: \(.*\)\/summary.md$/\1/p" "$out" | head -n 1)"
        [ -n "$d" ] && grep -q "^## Pre-merge gate: red, stopped before a verdict on the head$" "$d/summary.md" &&
            grep -qF -- "- Stopped: $1" "$d/summary.md"
    }
    check "10 a lock that stays held: a red summary with the reason" 'red_summary "the build lock is not free after 1s"'
    # The stopped heading is red-only: a reason in a green run's meta never heads its summary "red, stopped".
    mkdir "$tmp/render-green"
    printf 'kind\trun\nscope\tdocs\nverdict\tgreen\nreason\tleft over\n' > "$tmp/render-green/meta.txt"
    py render "$tmp/render-green" > /dev/null
    check "10 a reason on a green run: the heading stays green, no Stopped line" 'grep -qx "## Pre-merge gate: green" "$tmp/render-green/summary.md" && ! grep -q "^- Stopped:" "$tmp/render-green/summary.md"'
    rmdir "$tmp/lock"

    # 11. SIGTERM during xcodebuild: the whole tree stops, the device goes, the lock and the worktree are freed.
    reset_state
    local runs_before summaries_before
    runs_before="$(find "$tmp/work" -mindepth 1 -maxdepth 1 -name 'pr-gate-*' | wc -l | tr -d ' ')"
    summaries_before="$(find "$tmp/work" -mindepth 2 -maxdepth 2 -name summary.md | wc -l | tr -d ' ')"
    FAKE_HANG="build-for-testing-Default-ios" gate 11 run 7 --work "$tmp/work" &
    bg=$!
    for i in $(seq 1 300); do [ -s "$state/hang.pids" ] && break; sleep 0.1; done
    local gate_pid hang_pids
    gate_pid="$(ps -A -o pid= -o ppid= -o args= | awk -v bg="$bg" '$2 == bg && /pr-gate.sh run/ { print $1 }')"
    hang_pids="$(cat "$state/hang.pids" 2>/dev/null)"
    check "11 the fake xcodebuild hangs" '[ -n "$hang_pids" ] && [ -n "$gate_pid" ]'
    test_signal TERM "$gate_pid"
    wait "$bg"; code=$?; out="$tmp/out-11.txt"
    local alive=""
    for i in $(seq 1 30); do
        alive=""; for p in $hang_pids; do test_signal 0 "$p" && alive="$alive $p"; done
        [ -z "$alive" ] && break; sleep 0.1
    done
    check "11 the xcodebuild tree is stopped" '[ -n "$hang_pids" ] && [ -z "$alive" ] && grep -q "interrupted" "$out"'
    check "11 device deleted, lock released, worktree gone" '[ $code = 143 ] && no_leftovers && nothing_posted'
    check "11 an interrupt writes no summary" '[ "$(find "$tmp/work" -mindepth 1 -maxdepth 1 -name "pr-gate-*" | wc -l | tr -d " ")" = $((runs_before + 1)) ] && [ "$(find "$tmp/work" -mindepth 2 -maxdepth 2 -name summary.md | wc -l | tr -d " ")" = "$summaries_before" ]'
    [ -z "$alive" ] || test_signal KILL $alive

    # 12. The deletion guard: only paths under --work.
    local w="$tmp/work"
    guard() { env PR_GATE_SELF_TEST=1 PR_GATE_TEST_REPO=x PR_GATE_TEST_LOCK=x bash "$gate/scripts/pr-gate.sh" _guard "$@"; }
    check "12 a path under --work" 'guard "$w" "$w/pr-gate-7-x/dd-ios"'
    check "12 not --work itself" '! guard "$w" "$w" && ! guard "$w" "$w/"'
    check "12 not a sibling with the same prefix" '! guard "$w" "${w}x/a"'
    check "12 not a path with .." '! guard "$w" "$w/a/../../b"'
    check "12 not an empty path, not /, not elsewhere" '! guard "$w" "" && ! guard "$w" / && ! guard "$w" "$gate/scripts"'
    reset_state
    gate 12a run 7 --work "$tmp/missing"
    check "12 --work must exist" '[ $code != 0 ] && grep -q "not an existing folder" "$out" && [ ! -s "$state/calls.log" ]'
    mkdir -p "$gate/build"
    gate 12b run 7 --work "$gate/build"
    check "12 --work must lie outside the working tree" '[ $code != 0 ] && grep -q "inside a working tree" "$out" && [ "$(builds)" = 0 ]'
    find "$gate/build" -delete
    git -C "$gate" worktree add -q --detach "$tmp/linked" "$m0" > /dev/null 2>&1
    mkdir "$tmp/linked/scratch"
    reset_state
    gate 12c run 7 --work "$tmp/linked/scratch"
    check "12 --work must lie outside every linked worktree" '[ $code != 0 ] && grep -q "inside a working tree of this repository ($tmp/linked)" "$out" && [ "$(builds)" = 0 ] && nothing_posted'
    git -C "$gate" worktree remove --force "$tmp/linked"
    # A linked worktree whose folder is gone (prunable) is skipped, never a reason to refuse.
    git -C "$gate" worktree add -q --detach "$tmp/gone" "$m0" > /dev/null 2>&1
    find "$tmp/gone" -delete
    reset_state; pr "Dokumentum/App.swift=y"
    gate 12d run 7 --work "$tmp/work"
    check "12 a linked worktree whose folder is gone does not refuse the run" '[ $code = 0 ] && [ "$(builds)" = 6 ] && posted'
    git -C "$gate" worktree prune

    # 13. Leftover gate devices are deleted by UDID under the lock; other devices stay.
    reset_state
    printf 'G-OLD\tdokumentum-gate-3-aaaaaaa\tBooted\nC-1\tdokumentum-ci-1-1-app\tShutdown\nA-1\tdokumentum-agent-x\tBooted\n' >> "$state/devices.tsv"
    gate 13 run 7 --work "$tmp/work"
    check "13 the leftover gate device is deleted by UDID" '[ $code = 0 ] && grep -q "^xcrun simctl delete G-OLD \[lock\]$" "$state/calls.log"'
    check "13 other devices are untouched" '! grep -Eq "^xcrun simctl (shutdown|delete) (C-1|A-1|P-1)" "$state/calls.log" && [ "$(grep -Ec "^(C-1|A-1|P-1)[[:space:]]" "$state/devices.tsv")" = 3 ]'

    # 17. A failed simctl list, create or boot stops the run: red summary, no build, nothing posted, nothing left.
    reset_state; pr "Dokumentum/App.swift=y"
    FAKE_XCRUN="simctl-list" gate 17a run 7 --work "$tmp/work"
    check "17 a failed simctl list stops the run" '[ $code != 0 ] && [ "$(builds)" = 0 ] && ! grep -q "^xcrun simctl create" "$state/calls.log" && nothing_posted && no_leftovers && red_summary "simctl list failed"'
    reset_state
    FAKE_XCRUN="simctl-create" gate 17b run 7 --work "$tmp/work"
    check "17 a failed simctl create: red summary, nothing posted" '[ $code != 0 ] && [ "$(builds)" = 0 ] && nothing_posted && no_leftovers && red_summary "simctl create failed"'
    reset_state
    FAKE_XCRUN="simctl-bootstatus" gate 17c run 7 --work "$tmp/work"
    check "17 a device that does not boot: red summary, device deleted" '[ $code != 0 ] && [ "$(builds)" = 0 ] && nothing_posted && no_leftovers && grep -q "^xcrun simctl delete FAKE-UDID-" "$state/calls.log" && red_summary "the device did not boot"'
    # The toolchain check fails under the lock: stopped, nothing posted, the lock released.
    reset_state; pr "Dokumentum/App.swift=y" "ci_scripts/ci_post_clone.sh=xcodebuild -version; exit 1"
    gate 17d run 7 --work "$tmp/work"
    check "17 a failed toolchain check under the lock: red summary, lock released" '[ $code != 0 ] && [ "$(builds)" = 0 ] && grep -q "^toolchain xcodebuild -version \[lock\]$" "$state/calls.log" && nothing_posted && no_leftovers && red_summary "the toolchain check (ci_post_clone.sh) failed"'

    # 15. check: the same run on a commit, nothing posted.
    reset_state
    gate 15 check "$m0" --work "$tmp/work"
    check "15 check: green, six builds, no gh call" '[ $code = 0 ] && [ "$(builds)" = 6 ] && ! grep -q "^gh" "$state/calls.log" && no_leftovers'
    check "18g case 15 always runs Core" '[ "$(calls "^swift ")" = 1 ]'
    reset_state
    FAKE_FAIL="build-for-testing-UISmoke-macos" gate 15b check "$m0" --work "$tmp/work"
    check "15 check: red on a failed UISmoke compile" '[ $code != 0 ] && [ "$(builds)" = 6 ] && ! grep -q "^gh" "$state/calls.log"'

    # 16. verify: the head's status, its creator and its summary comment.
    reset_state; pr "Dokumentum/App.swift=y"
    verify_fixture
    gate 16a verify 7
    check "16 verify: success by the bot, with its summary comment" '[ $code = 0 ] && grep -q "verified: app-tests = success on $p by robert-dot-pklnx-bot" "$out" && ! grep -q "statuses/.* -f" "$state/calls.log"'
    statuses success "github-actions[bot]"
    gate 16b verify 7
    check "16 verify: another creator fails" '[ $code != 0 ] && grep -q "created by github-actions\[bot\]" "$out"'
    # The bot's older success (16a), and a newer status by another creator first, as GitHub lists them.
    statuses success robert-dot-pklnx-bot
    python3 -c 'import json, sys
s = json.load(open(sys.argv[1])); newer = dict(s[0], id=5002, creator={"login": "someone-else"})
print(json.dumps([newer] + s))' "$state/statuses.json" > "$state/statuses.new"
    cat "$state/statuses.new" > "$state/statuses.json"
    gate 16d verify 7
    check "16 verify: a newer status by another creator over the bot's success fails" '[ $code != 0 ] && grep -q "the latest status was created by someone-else" "$out"'
    printf '[]\n' > "$state/statuses.json"
    gate 16c verify 7
    check "16 verify: no status fails" '[ $code != 0 ] && grep -q "no .app-tests. status" "$out"'

    # 4. A fresh worktree with an ignored file (a post-checkout hook writes one): refused.
    reset_state; pr "Dokumentum/App.swift=y"
    mkdir -p "$tmp/hooks"
    printf '#!/bin/sh\nmkdir -p build && : > build/leftover\n' > "$tmp/hooks/post-checkout"
    chmod +x "$tmp/hooks/post-checkout"
    git -C "$gate" config core.hooksPath "$tmp/hooks"
    gate 4 run 7 --work "$tmp/work"
    git -C "$gate" config --unset core.hooksPath
    check "4 an ignored file in the fresh worktree: refused" '[ $code != 0 ] && grep -q "not clean" "$out" && [ "$(builds)" = 0 ] && nothing_posted && no_leftovers'
    check "4 a stop before the first build: the summary says stopped, with the reason" 'red_summary "the fresh worktree is not clean"'

    # 3. The gate refuses to run from the PR's tree, from a commit not on origin/main, or with edited gate files.
    reset_state; pr "Dokumentum/App.swift=y"
    git --git-dir="$origin" update-ref refs/heads/pr7 "$p"
    git --git-dir="$origin" update-ref refs/heads/side "$(commit "$m0" side "Dokumentum/Side.swift=s")"
    git clone -q -b pr7 "$origin" "$tmp/gate-pr"
    git clone -q -b side "$origin" "$tmp/gate-side"
    git clone -q "$origin" "$tmp/gate-edit"
    echo "# edited" >> "$tmp/gate-edit/scripts/pr-gate.sh"
    GATE_SCRIPT="$tmp/gate-pr/scripts/pr-gate.sh" gate 3a run 7 --work "$tmp/work"
    check "3 from the PR's tree: refused" '[ $code != 0 ] && grep -q "not on origin/main" "$out" && [ "$(builds)" = 0 ] && nothing_posted'
    reset_state
    GATE_SCRIPT="$tmp/gate-side/scripts/pr-gate.sh" gate 3b run 7 --work "$tmp/work"
    check "3 from a commit not on origin/main: refused" '[ $code != 0 ] && grep -q "not on origin/main" "$out" && [ "$(builds)" = 0 ] && nothing_posted'
    reset_state
    GATE_SCRIPT="$tmp/gate-edit/scripts/pr-gate.sh" gate 3c run 7 --work "$tmp/work"
    check "3 with an edited gate file: refused" '[ $code != 0 ] && grep -q "differ from its commit" "$out" && [ "$(builds)" = 0 ] && nothing_posted'

    # 2. main moved on after the PR branched: "update the branch", no build. (Last, with 2b after it: main does not move back.)
    reset_state; pr "Dokumentum/App.swift=y"
    git --git-dir="$origin" update-ref refs/heads/main "$(commit "$(main_tip)" newer "Dokumentum/Other.swift=o")"
    gate 2 run 7 --work "$tmp/work"
    check "2 main ahead of the head: update the branch, no build" '[ $code != 0 ] && grep -q "update the branch from main first" "$out" && [ "$(builds)" = 0 ] && nothing_posted'

    reset_state
    p="$(commit "$m0" docs-old "docs/a.md=old")"
    git --git-dir="$origin" update-ref refs/pull/7/head "$p"
    view 1 "$p"
    gate 2b run 7 --work "$tmp/work"
    check "2 a docs-only head with main ahead: update the branch, nothing posted" '[ $code != 0 ] && grep -q "update the branch from main first" "$out" && [ "$(builds)" = 0 ] && nothing_posted'

    # 19. No text the gate posts holds a path of the build machine (#49). Last: it needs case 5 and the red runs above.
    # A. The posted comment, the status line and every summary. The plain $tmp check is the one that holds on Linux,
    # where check-public-tree.py allows /tmp/...; the scanner bites on macOS.
    local expected_bundles="results/ios-build.xcresult results/ios-test.xcresult results/ios-uismoke-build.xcresult results/macos-build.xcresult results/macos-test.xcresult results/macos-uismoke-build.xcresult "
    check "19 the 820 fix: the green run's meta holds the bundles relative to the run folder" '[ -n "$green_run" ] && [ "$(grep -c "^bundles" "$green_run/meta.txt")" = 1 ] && grep -qxF "$(printf "bundles\t%s" "$expected_bundles")" "$green_run/meta.txt"'
    local leaks=0 scanned=0 f
    path_clean() {
        ! grep -qF -- "$tmp" "$1" && ! grep -qE '(^|[ `"(=])/(private|var|tmp|Users|home|opt)/' "$1" &&
            python3 "$here/check-public-tree.py" --text gate < "$1" > /dev/null
    }
    for f in "$tmp/green-comment.md" "$tmp/green-status.txt" "$tmp"/work/pr-gate-*/summary.md; do
        scanned=$((scanned + 1))
        path_clean "$f" || { leaks=$((leaks + 1)); echo "      path of the build machine in $f"; }
    done
    check "19 the comment, the status line and every summary hold no path of the build machine" '[ "$leaks" = 0 ] && [ "$scanned" -ge 8 ]'
    local want_line="- Result bundles: ${expected_bundles% } (deleted after a green run)." timeout_sum="" failed_sum="" stopped_sum=""
    for f in "$tmp"/work/pr-gate-*/summary.md; do
        grep -qE '^\| Core on a one-thread.*timed out after .*; logs/core-one-thread\.log \|$' "$f" && timeout_sum="$f"
        grep -qE '^\| Core on a one-thread.*failed \(exit 1\), .*; logs/core-one-thread\.log \|$' "$f" && failed_sum="$f"
        grep -qE '^- Stopped: the build lock is not free after 1s, held for [0-9]+s; it is never removed here\.$' "$f" && stopped_sum="$f"
    done
    check "19 not vacuous: the exact bundles line, a Core timeout cell, a Core failed cell, the lock reason" 'grep -qxF -- "$want_line" "$tmp/green-comment.md" && [ -n "$timeout_sum" ] && [ -n "$failed_sum" ] && [ -n "$stopped_sum" ]'

    # B. The renderer alone: absolute paths in meta (bundles, reason) end up relative; the Core cell names the log relative.
    local leak_dir="$tmp/render-leak"
    mkdir "$leak_dir"
    printf 'kind\trun\nscope\tfull\nverdict\tred\nbundles\t%s/results/a.xcresult %s/results/b.xcresult \nreason\tx %s/logs/y\nworktree_clean\tno: x\n' "$leak_dir" "$leak_dir" "$leak_dir" > "$leak_dir/meta.txt"
    printf 'core\tone-thread\t124\t2\n' > "$leak_dir/steps.tsv"
    printf '{"state": "timeout", "tests": 0, "known_issues": 0}\n' > "$leak_dir/core-verdict.json"
    py render "$leak_dir" > /dev/null
    check "19 the renderer alone: no path of the run folder, relative bundles, reason and Core log" '! grep -qF -- "$leak_dir" "$leak_dir/summary.md" && grep -qF -- "- Result bundles: results/a.xcresult results/b.xcresult (kept)." "$leak_dir/summary.md" && grep -qxF -- "- Stopped: x logs/y." "$leak_dir/summary.md" && grep -qF "timed out after 2 s (bound 1200 s); logs/core-one-thread.log" "$leak_dir/summary.md"'

    if [ "$failures" -ne 0 ]; then
        echo "pr-gate self-test: $failures failed."
        exit 1
    fi
    echo "pr-gate self-test passed."
}

case "${1:-}" in
    run) shift; [ "${2:-}" = --work ] || fail "usage: run <pr> --work <dir>"; cmd_run "$1" "${3:-}" ;;
    check) shift; [ "${2:-}" = --work ] || fail "usage: check <sha> --work <dir>"; cmd_check "$1" "${3:-}" ;;
    verify) shift; cmd_verify "${1:-}" ;;
    --self-test) self_test ;;
    # Self-test only: the deletion guard.
    _guard) [ "$SELF_TEST" = 1 ] || fail "_guard is for --self-test only"; WORK="$2"; under_work "${3:-}" ;;
    _core_in_scope) [ "$SELF_TEST" = 1 ] || exit 2; core_in_scope "$2" "$3" ;;
    _take_lock_hup)
        [ "$SELF_TEST" = 1 ] || exit 2
        LOCK="$2"
        trap cleanup EXIT
        trap on_signal INT TERM
        mkdir() {
            command mkdir "$@" || return
            test_signal HUP "$$"
        }
        take_lock ;;
    _kt_root_ok) [ "$SELF_TEST" = 1 ] || exit 2; kt_root_ok "${2:-}" ;;
    _kt_root_ok_child)
        [ "$SELF_TEST" = 1 ] || exit 2
        sleep 30 & p=$!
        kt_root_ok "$p"; code=$?
        test_signal TERM "$p"; wait "$p" 2>/dev/null
        exit "$code" ;;
    *) echo "usage: $0 run <pr> --work <dir> | check <sha> --work <dir> | verify <pr> | --self-test" >&2; exit 2 ;;
esac
