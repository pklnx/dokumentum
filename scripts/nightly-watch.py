#!/usr/bin/env python3
"""Turns a red (or missing) Xcode Cloud `Nightly` run on `main` into an issue (pklnx/dokumentum-legacy#415;
docs/development/checks.md, "A red nightly run").

The GitHub Actions workflow `nightly-watch` (.github/workflows/nightly-watch.yml) runs this daily at
05:00 UTC, after the nightly (03:00 CET), with the workflow's own `GITHUB_TOKEN` (no API key):

- It finds the newest commit on `main` whose `Dokumentum | Nightly | …` check runs are current —
  completed within the last 20 hours, or still running — looking back over the last commits of
  `main`. The look-back ends at the first commit older than that window whose runs are not current:
  an older commit was superseded before the last nightly started, so no commit older than it can
  have a current run either. The check runs are read with `filter=all`, and the newest run per
  check name counts — by `id`, the highest wins: Xcode Cloud never updates its queued or
  "action running" check run, it starts a new completed one beside it with the same `started_at`,
  so `started_at` alone would always pick the placeholder.
- Still running (the newest run of a name by `id` not completed): it prints so and writes nothing.
- Red (any conclusion other than `success`): opens an issue labelled `nightly` with the commit, the
  failed check names, the failed tests and the link to the run. With an open `nightly` issue it
  comments there instead of opening a second one.
- No run found: the same, as red — "no Nightly run in the last 20 hours", so one missed night is
  already reported the next morning — so a silently failing schedule shows.
- Green: comments "green again on <sha>" on the open `nightly` issue and closes it.

The failed tests are the check run's `output.text` before its first `## <n> Warnings` heading,
trimmed, with `@` outside code broken by a zero-width space so a quoted compiler note cannot become
a mention. A hidden marker in the report (`<!-- nightly-watch: <sha> -->`; the day for the missing
case, `green <sha>` for the green comment) makes the report idempotent: a second run of the same
day does not comment twice for the same commit. The script creates the `nightly` label when it is
missing (the label normally comes from `.github/labels.json`).

    python3 scripts/nightly-watch.py             # the watch: needs GITHUB_TOKEN and GITHUB_REPOSITORY
    python3 scripts/nightly-watch.py --dry-run  # reads only, prints what it would do, writes nothing
    python3 scripts/nightly-watch.py --self-test

The GitHub REST API is called with `urllib` from the standard library only. The self-test runs on
canned answers, without network, fed by three answers of the real API, trimmed, with every ID, SHA
and URL replaced by a synthetic one that keeps their order:
`scripts/nightly-watch-fixture.json` (`GET repos/pklnx/dokumentum/commits/<sha>/check-runs`,
2026-11-23: `Release`, `main` and Linux-check runs, but no `Nightly` one — the missing case),
`scripts/nightly-watch-fixture-green.json` (the same commit with `filter=all`, the workflow names
adapted to `Nightly`: beside every completed run sits its in-progress or queued placeholder with
the same `started_at`, and the completed run must win by id) and
`scripts/nightly-watch-fixture-red.json` (`GET repos/pklnx/dokumentum/commits/<sha>/check-runs?filter=all`,
2026-11-21, pklnx/dokumentum-legacy#349: the macOS run `action_required`, `## 2 Test Failures` before `## 18 Warnings`,
with its placeholders beside the completed runs, the names adapted from `PR` to `Nightly`,
everything else verbatim).
"""
import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone

API = "https://api.github.com"
BRANCH = "main"
CHECK_PREFIX = "Dokumentum | Nightly |"
# The window is 20 hours: the nightly ends about 02:21 UTC and the watch runs at 05:00 UTC, so
# last night's run is about 2.6 hours old when the watch looks, and one missed night — the newest
# run about 26.7 hours old the next morning — is already outside it and reported that morning.
WINDOW = timedelta(hours=20)
MAX_COMMITS = 30
# The cap of every pagination loop: an API that keeps sending a `next` link fails loudly instead
# of looping until the job's timeout.
MAX_PAGES = 50
LABEL = "nightly"
LABEL_COLOR = "191970"
LABEL_DESCRIPTION = "Red or missing Xcode Cloud Nightly run (opened by the nightly-watch workflow)"
TEXT_LIMIT = 4000
WARNINGS = re.compile(r"^## \d+ Warning", re.MULTILINE)
HERE = os.path.dirname(os.path.abspath(__file__))
FIXTURE = os.path.join(HERE, "nightly-watch-fixture.json")
FIXTURE_GREEN = os.path.join(HERE, "nightly-watch-fixture-green.json")
FIXTURE_RED = os.path.join(HERE, "nightly-watch-fixture-red.json")
SIGNATURE = "— Claude, coordinator (`scripts/nightly-watch.py`)"
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)


class ApiError(Exception):
    """An API call failed; nothing has been written."""


def parse_time(text):
    """A GitHub API timestamp (`2026-11-23T08:53:08Z`) as an aware datetime, or None."""
    if not isinstance(text, str) or not text:
        return None
    try:
        return datetime.strptime(text, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
    except ValueError:
        pass
    try:
        moment = datetime.fromisoformat(text.replace("Z", "+00:00"))
        return moment if moment.tzinfo else moment.replace(tzinfo=timezone.utc)
    except ValueError:
        return None


def short(sha):
    return (sha or "")[:7]


def marker(key):
    return f"<!-- nightly-watch: {key} -->"


class GitHubApi:
    """The REST API through `urllib`; `request` returns (status, headers, parsed JSON or None)."""

    def __init__(self, repo, token, api=API):
        self.repo = repo
        self.token = token
        self.api = api

    def request(self, method, path, body=None):
        """`path` is a path relative to `/repos/<owner>/<repo>/`, or an absolute
        `https://api.github.com/…` URL: the Link header's `next` form, which carries the
        repository id instead of the owner and repo names."""
        if path.startswith(self.api + "/"):
            url = path
        else:
            url = f"{self.api}/repos/{self.repo}/{path}"
        data = json.dumps(body).encode("utf-8") if body is not None else None
        headers = {
            "Authorization": f"Bearer {self.token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "nightly-watch",
        }
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                status, link = response.status, response.headers.get("Link")
                raw = response.read()
        except urllib.error.HTTPError as error:
            status = error.code
            link = error.headers.get("Link") if error.headers else None
            raw = error.read()
        except (urllib.error.URLError, OSError) as error:
            raise ApiError(f"{method} {path}: {error}") from error
        try:
            parsed = json.loads(raw.decode("utf-8", "replace")) if raw else None
        except ValueError:
            parsed = None
        return status, {"Link": link} if link else {}, parsed

    def get(self, path, ok=(200,)):
        status, headers, data = self.request("GET", path)
        if status not in ok:
            raise ApiError(f"GET {path}: HTTP {status}")
        return status, headers, data

    def get_all(self, path):
        """A list answer, following the Link header's `next` page while there is one, at most
        MAX_PAGES of them."""
        items = []
        pages = 0
        while path:
            pages += 1
            if pages > MAX_PAGES:
                raise ApiError(f"GET {path}: more than {MAX_PAGES} pages")
            _, headers, data = self.get(path)
            if not isinstance(data, list):
                raise ApiError(f"GET {path}: not a list")
            items.extend(data)
            path = self.next_page(headers.get("Link"))
        return items

    def next_page(self, link):
        """The `rel="next"` URL of a Link header, or None when there is no next page. Any `next`
        URL this API cannot take raises ApiError: a silently short list would break the marker
        search without anyone noticing."""
        for part in (link or "").split(","):
            fields = part.split(";")
            if any(field.strip() == 'rel="next"' for field in fields[1:]):
                url = fields[0].strip().strip("<>")
                if not url.startswith(self.api + "/"):
                    raise ApiError(f'cannot follow the next page "{url}"')
                return url
        return None

    def post(self, path, body, ok=(200, 201)):
        status, _, data = self.request("POST", path, body)
        if status not in ok:
            raise ApiError(f"POST {path}: HTTP {status}")
        return data

    def patch(self, path, body, ok=(200,)):
        status, _, data = self.request("PATCH", path, body)
        if status not in ok:
            raise ApiError(f"PATCH {path}: HTTP {status}")
        return data


def get_check_runs(api, sha):
    """All check runs of a commit: `per_page=100` so a commit with many runs is one page, and
    `filter=all` so a run still in progress does not hide the completed ones of the same name.
    Follows the Link header's `next` page while there is one, at most MAX_PAGES of them."""
    path = f"commits/{sha}/check-runs?per_page=100&filter=all"
    runs = []
    pages = 0
    while path:
        pages += 1
        if pages > MAX_PAGES:
            raise ApiError(f"GET {path}: more than {MAX_PAGES} pages of check runs")
        _, headers, data = api.get(path)
        if not isinstance(data, dict):
            raise ApiError(f"GET {path}: no check_runs list")
        collected = data.get("check_runs")
        if not isinstance(collected, list):
            raise ApiError(f"GET {path}: no check_runs list")
        runs.extend(collected)
        path = api.next_page(headers.get("Link"))
    return runs


def nightly_state(runs, now):
    """The nightly's state among one commit's check runs, or None when no Nightly run is current:
    "still running" when the newest run of a name — by `id`, the highest wins — is not completed
    (Xcode Cloud leaves its queued or "action running" placeholder behind and starts a new
    completed run beside it with the same `started_at`, so `started_at` alone would always pick
    the placeholder and the watch would never say anything else), or green or red over the newest
    completed runs, at least one of which finished within the window."""
    newest = {}
    for index, run in enumerate(runs):
        name = str(run.get("name") or "")
        if not name.startswith(CHECK_PREFIX):
            continue
        # The highest id is the newest run of the name; `started_at` and the list order only
        # break ties between runs without ids.
        key = (run.get("id") or 0, parse_time(run.get("started_at")) or EPOCH, index)
        if name not in newest or key >= newest[name][0]:
            newest[name] = (key, run)
    if not newest:
        return None
    runs_newest = [entry[1] for entry in newest.values()]
    if any(run.get("status") != "completed" for run in runs_newest):
        return {"verdict": "still running", "runs": runs_newest}
    completed = [parse_time(run.get("completed_at")) for run in runs_newest]
    if all(moment is None or now - moment > WINDOW for moment in completed):
        return None
    verdict = "green" if all(run.get("conclusion") == "success" for run in runs_newest) else "red"
    return {"verdict": verdict, "runs": runs_newest}


def find_nightly(api, now):
    """The nightly's state on `main`: the sha, verdict and newest runs of the newest commit with
    current `Dokumentum | Nightly | …` check runs (verdict None when there is none), how many
    commits were examined and `main`'s tip."""
    _, _, commits = api.get(f"commits?sha={BRANCH}&per_page={MAX_COMMITS}")
    if not isinstance(commits, list):
        raise ApiError(f"GET commits?sha={BRANCH}&per_page={MAX_COMMITS}: not a list")
    newest = (commits[0].get("sha") or "") if commits else ""
    examined = 0
    for commit in commits:
        examined += 1
        sha = commit.get("sha") or ""
        state = nightly_state(get_check_runs(api, sha), now)
        if state is not None:
            return {"sha": sha, "verdict": state["verdict"], "runs": state["runs"],
                    "looked": examined, "newest": newest}
        pushed = parse_time(((commit.get("commit") or {}).get("committer") or {}).get("date"))
        # A commit older than the window whose runs are not current was superseded before the last
        # nightly started, so no older commit can have a current run either: stop looking.
        if pushed is not None and now - pushed > WINDOW:
            break
    return {"sha": None, "verdict": None, "runs": [], "looked": examined, "newest": newest}


def open_nightly_issue(api):
    """The newest open issue labelled `nightly`, or None; a pull request is not an issue here."""
    issues = [item for item in api.get_all(f"issues?state=open&labels={LABEL}&per_page=100")
              if "pull_request" not in item]
    return issues[0] if issues else None


def issue_texts(api, issue):
    """The issue's body and the bodies of its comments, following every page: where the markers are."""
    texts = [issue.get("body") or ""]
    for item in api.get_all(f"issues/{issue['number']}/comments?per_page=100"):
        texts.append(item.get("body") or "")
    return texts


def failed_checks(runs):
    return [run for run in runs if run.get("conclusion") != "success"]


def trim(text):
    """`text` cut to TEXT_LIMIT characters, with a note when it was cut."""
    text = (text or "").strip()
    if len(text) <= TEXT_LIMIT:
        return text
    return (text[:TEXT_LIMIT].rstrip()
            + f"\n\n… (trimmed: the first {TEXT_LIMIT} of {len(text)} characters; the full text is "
              "on the check run)")


def escape_mentions(text):
    """`@` outside code — a `<code>…</code>` span (its attributes included) or a markdown backtick
    span outside one — becomes `@` plus a zero-width space, so GitHub cannot link a mention in a
    quoted compiler note. A backtick inside a `<code>` span is text, not a span delimiter, so a
    stray one cannot switch the escaping off."""
    parts = re.split(r"(<code\b[^>]*>|</code>|`+)", text)
    in_code = False
    in_ticks = False
    for index, part in enumerate(parts):
        if part.startswith("<code"):
            in_code = True
        elif part == "</code>":
            in_code = False
        elif part and set(part) == {"`"}:
            if not in_code:
                in_ticks = not in_ticks
        elif not in_code and not in_ticks:
            parts[index] = part.replace("@", "@\u200b")
    return "".join(parts)


def run_link(run):
    name = run.get("name") or CHECK_PREFIX
    url = run.get("html_url")
    return f"[{name}]({url})" if url else f"`{name}`"


def tests_block(run):
    """The failed tests of one run: its `output.text` before the first `## <n> Warnings` heading
    (the warnings are not tests, and a cut inside their open HTML hides the rest of the report),
    trimmed, with mentions broken outside code."""
    text = (run.get("output") or {}).get("text") or ""
    cut = WARNINGS.search(text)
    if cut:
        text = text[:cut.start()]
    text = trim(text)
    if text:
        return f"**{run.get('name')}**\n\n{escape_mentions(text)}"
    return f"**{run.get('name')}**\n\n(no failed tests in the check run's `output.text`)"


def red_title(sha):
    return f"Nightly red on {short(sha)}"


def missing_title(now):
    return f"No Nightly run in the last 20 hours ({now.strftime('%Y-%m-%d')})"


def red_body(repo, sha, runs):
    failed = failed_checks(runs)
    lines = [
        f"The Xcode Cloud workflow `Nightly` is red on `{BRANCH}`: {len(failed)} of {len(runs)} "
        f"check run(s) at commit [`{short(sha)}`](https://github.com/{repo}/commit/{sha}) did not "
        "succeed.",
        "",
        "**Failed checks**",
    ]
    for run in failed:
        details = run.get("details_url")
        line = f"- {run_link(run)} — conclusion `{run.get('conclusion') or 'unknown'}`"
        if details:
            line += f" ([run in App Store Connect]({details}))"
        lines.append(line)
    lines += ["", "**Failed tests**, from the check runs' `output.text`:", ""]
    lines.append("\n\n".join(tests_block(run) for run in failed))
    lines += ["", marker(sha), "", SIGNATURE]
    return "\n".join(lines)


def missing_body(repo, now, newest, looked):
    lines = [
        f"No `{CHECK_PREFIX} …` check run completed in the last 20 hours (since "
        f"{(now - WINDOW).strftime('%Y-%m-%d %H:%M')} UTC): none of the last {looked} commit(s) of "
        f"`{BRANCH}` has one (newest [`{short(newest)}`](https://github.com/{repo}/commit/{newest})).",
        "",
        "Either the nightly schedule in Xcode Cloud stopped, or its run is very late: nothing is "
        "queued or running now, and nothing finished within the window.",
        "",
        marker("missing " + now.strftime("%Y-%m-%d")),
        "",
        SIGNATURE,
    ]
    return "\n".join(lines)


def green_body(repo, sha, runs):
    lines = [
        f"The Xcode Cloud workflow `Nightly` is green again on `{BRANCH}`: all {len(runs)} check "
        f"run(s) at commit [`{short(sha)}`](https://github.com/{repo}/commit/{sha}) succeeded. "
        "Closing this issue.",
        "",
        marker("green " + sha),
        "",
        SIGNATURE,
    ]
    return "\n".join(lines)


def ensure_label(api, lines):
    """The `nightly` label, created when it is missing (`.github/labels.json` normally has it)."""
    status, _, _ = api.get(f"labels/{LABEL}", ok=(200, 404))
    if status == 200:
        return
    api.post("labels", {"name": LABEL, "color": LABEL_COLOR, "description": LABEL_DESCRIPTION})
    lines.append(f"created the label `{LABEL}`")


def create_issue(api, title, body, lines, dry_run):
    if dry_run:
        lines.append(f"would open a new issue labelled `{LABEL}`: {title}")
        return
    ensure_label(api, lines)
    created = api.post("issues", {"title": title, "body": body, "labels": [LABEL]}) or {}
    number = created.get("number")
    names = [label.get("name") for label in created.get("labels") or []]
    if "labels" in created and LABEL not in names:
        # GitHub drops the labels silently when the caller cannot set them on creation: add after.
        api.post(f"issues/{number}/labels", {"labels": [LABEL]})
        lines.append(f"added the label `{LABEL}` to issue #{number} after the API dropped it")
    lines.append(f"opened issue #{number}: {created.get('html_url')}")


def comment(api, number, body, lines, dry_run):
    if dry_run:
        lines.append(f"would comment on issue #{number}")
        return
    created = api.post(f"issues/{number}/comments", {"body": body}) or {}
    lines.append(f"commented on issue #{number}: {created.get('html_url')}")


def close(api, number, lines, dry_run):
    if dry_run:
        lines.append(f"would close issue #{number}")
        return
    api.patch(f"issues/{number}", {"state": "closed"})
    lines.append(f"closed issue #{number}")


def green(api, issue, state, lines, dry_run):
    mark = marker("green " + state["sha"])
    lines.append(f"green on {short(state['sha'])}: all {len(state['runs'])} check run(s) succeeded")
    if issue is None:
        lines.append(f"no open `{LABEL}` issue: nothing to do")
        return lines
    if not any(mark in text for text in issue_texts(api, issue)):
        comment(api, issue["number"], green_body(api.repo, state["sha"], state["runs"]), lines,
                dry_run)
    else:
        lines.append(f"green already reported on issue #{issue['number']}")
    close(api, issue["number"], lines, dry_run)
    return lines


def watch(api, now, dry_run=False):
    """One watch: the nightly's state on `main` becomes an issue, a comment, a close — or nothing,
    when the nightly is still running."""
    lines = []
    state = find_nightly(api, now)
    if state["verdict"] == "still running":
        lines.append(f"the Nightly run on {short(state['sha'])} is still in progress: "
                     "nothing to do")
        return lines
    issue = open_nightly_issue(api)
    if state["verdict"] == "green":
        return green(api, issue, state, lines, dry_run)
    if state["sha"] is None:
        mark = marker("missing " + now.strftime("%Y-%m-%d"))
        title = missing_title(now)
        body = missing_body(api.repo, now, state["newest"], state["looked"])
        lines.append(f"no fresh `{CHECK_PREFIX} …` run on the last {state['looked']} commit(s) "
                     f"of `{BRANCH}`")
    else:
        mark = marker(state["sha"])
        title = red_title(state["sha"])
        body = red_body(api.repo, state["sha"], state["runs"])
        failed = failed_checks(state["runs"])
        lines.append(f"red on {short(state['sha'])}: {len(failed)} of {len(state['runs'])} "
                     "check run(s) failed")
    if issue is None:
        create_issue(api, title, body, lines, dry_run)
    elif any(mark in text for text in issue_texts(api, issue)):
        lines.append(f"already reported on issue #{issue['number']}: nothing to do")
    else:
        comment(api, issue["number"], body, lines, dry_run)
    return lines


def self_test():
    now = datetime(2026, 11, 24, 5, 0, tzinfo=timezone.utc)  # 05:00 UTC, the daily run
    fresh = "2026-11-24T03:20:00Z"     # the nightly finished about two hours before `now`
    started = "2026-11-24T02:55:00Z"   # and started a little before that
    stale = "2026-11-22T10:00:00Z"     # 43 hours before `now`: outside the 20-hour window
    tip_date = "2026-11-24T01:00:00Z"  # inside the window
    old_date = "2026-11-21T09:00:00Z"  # outside the window
    ios = "Dokumentum | Nightly | Default - iOS"
    mac = "Dokumentum | Nightly | Default - macOS"
    failed_text = ('## 1 Failure \n<details><summary>Details</summary><dl><br><dd>'
                   'DokumentumTests/ScanSmokeTests.swift:31<br>      <code>failed: the camera '
                   'permission sheet never came up</code></dd></dl></details>')

    def commit(sha, date):
        return {"sha": sha, "commit": {"committer": {"date": date}}}

    def run(name, conclusion, completed=fresh, *, status="completed", text="",
            started_at=started, run_id=None):
        return {"name": name, "status": status, "conclusion": conclusion, "id": run_id,
                "started_at": started_at,
                "completed_at": completed if status == "completed" else None,
                "html_url": "https://github.com/selftest/dokumentum/runs/1",
                "details_url": "https://appstoreconnect.example/run",
                "output": {"title": "", "summary": "", "text": text}}

    def answer(*runs):
        return {"total_count": len(runs), "check_runs": list(runs)}

    def issue(number=7, body="An earlier report."):
        return {"number": number, "state": "open", "title": "Nightly red earlier", "body": body,
                "labels": [{"name": LABEL}]}

    def comment_entry(body):
        return {"id": 9101, "body": body}

    # A commits answer of the real shape (synthetic SHAs).
    real_commits = [commit("d1e2f3a4b5c6d7e8f9a0b1c2d3e4f5a6b7c8d9e0", "2026-11-23T12:40:53Z"),
                    commit("e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6c7d8e9f0", "2026-11-23T10:42:51Z"),
                    commit("f1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d7e8f9a0", "2026-11-23T10:29:48Z")]
    with open(FIXTURE, encoding="utf-8") as handle:
        real_check_runs = json.load(handle)
    with open(FIXTURE_GREEN, encoding="utf-8") as handle:
        green_check_runs = json.load(handle)
    with open(FIXTURE_RED, encoding="utf-8") as handle:
        red_check_runs = json.load(handle)

    commits_path = f"commits?sha={BRANCH}&per_page={MAX_COMMITS}"
    issues_path = f"issues?state=open&labels={LABEL}&per_page=100"
    # The real Link header form: the repository id, not the owner and repo names.
    comments_page2 = ("https://api.github.com/repositories/1000001/issues/7/comments"
                      "?per_page=100&page=2")
    checkruns_page2 = ("https://api.github.com/repositories/1000001/commits/{sha}/check-runs"
                       "?per_page=100&filter=all&page=2")

    def check_runs_path(sha):
        return f"commits/{sha}/check-runs?per_page=100&filter=all"

    sha_tip = "a1b2c3d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0"
    sha_two = "b1c2d3e4f5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0"
    sha_three = "c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5f6a7b8c9d0"

    class FakeApi(GitHubApi):
        """Canned answers (a Link header as the third tuple item); records every write, so a case
        can assert what the script did."""

        def __init__(self, answers, write_answers=()):
            super().__init__("selftest/dokumentum", "fake-token")
            self.answers = answers
            self.write_answers = list(write_answers)
            self.gets = []
            self.posts = []

        def request(self, method, path, body=None):
            if method == "GET":
                self.gets.append(path)
                if path not in self.answers:
                    raise AssertionError(f"unexpected GET {path}")
                canned = self.answers[path]
                link = canned[2] if len(canned) > 2 else None
                return canned[0], {"Link": link} if link else {}, canned[1]
            self.posts.append((method, path, body))
            data = self.write_answers.pop(0) if self.write_answers else {}
            return (201 if method == "POST" else 200), {}, data

    total = failures = 0

    def case(description, fine, detail=""):
        nonlocal total, failures
        total += 1
        if fine:
            print(f"ok    {description}")
        else:
            print(f"FAIL  {description}: {detail}")
            failures += 1

    def watch_once(answers, write_answers=(), dry_run=False, moment=now):
        api = FakeApi(answers, write_answers)
        return api, watch(api, moment, dry_run)

    def red_answers(runs):
        return {commits_path: (200, [commit(sha_tip, tip_date)]),
                check_runs_path(sha_tip): (200, answer(*runs)),
                issues_path: (200, []),
                f"labels/{LABEL}": (404, {"message": "Not Found"})}

    label_created = {"name": LABEL, "color": LABEL_COLOR, "description": LABEL_DESCRIPTION}

    def created_issue(labels=(LABEL,)):
        return {"number": 31, "html_url": "https://github.com/selftest/dokumentum/issues/31",
                "labels": [{"name": name} for name in labels]}

    comment_created = {"id": 9102,
                       "html_url": "https://github.com/selftest/dokumentum/issues/7#issuecomment-9102"}

    # Red, no open issue: the label is created, then the issue, with the report as its body.
    api, lines = watch_once(red_answers((run(ios, "failure", text=failed_text), run(mac, "success"))),
                            (label_created, created_issue()))
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("red, no open issue: creates the label and opens one",
         len(api.posts) == 2 and api.posts[0][1] == "labels"
         and api.posts[0][2]["color"] == LABEL_COLOR and api.posts[1][1] == "issues"
         and api.posts[1][2]["labels"] == [LABEL]
         and api.posts[1][2]["title"] == "Nightly red on a1b2c3d"
         and marker(sha_tip) in body and ios in body and failed_text in body
         and "runs/1" in body and "App Store Connect" in body and body.endswith(SIGNATURE)
         and "opened issue #31" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Red, the label exists: the issue opens without the label being created.
    answers = red_answers((run(ios, "failure", text=failed_text),))
    answers[f"labels/{LABEL}"] = (200, {"name": LABEL})
    api, lines = watch_once(answers, (created_issue(),))
    case("red, the label exists: opens the issue without creating the label",
         [post for post in api.posts if post[1] == "labels"] == []
         and len(api.posts) == 1 and api.posts[0][1] == "issues"
         and "opened issue #31" in " ".join(lines),
         f"posts={api.posts!r}")

    # Red, and the created issue loses its label on the way: it is added after.
    api, lines = watch_once(answers, (created_issue(labels=()),))
    case("red, the created issue loses its label: adds it after",
         len(api.posts) == 2
         and [(post[1], post[2]) for post in api.posts] == [("issues", api.posts[0][2]),
                                                        ("issues/31/labels", {"labels": [LABEL]})]
         and "added the label" in " ".join(lines),
         f"posts={api.posts!r}")

    # Red, an open issue: the report becomes a comment there, not a second issue.
    answers = red_answers((run(ios, "failure", text=failed_text),))
    answers[issues_path] = (200, [issue()])
    answers[f"issues/7/comments?per_page=100"] = (200, [])
    api, lines = watch_once(answers, (comment_created,))
    case("red, an open issue: comments there instead of opening one",
         len(api.posts) == 1 and api.posts[0][1] == "issues/7/comments"
         and marker(sha_tip) in api.posts[0][2]["body"] and failed_text in api.posts[0][2]["body"]
         and "commented on issue #7" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Red, the marker is the issue's body (the issue this script opened): nothing to do.
    answers = red_answers((run(ios, "failure"),))
    answers[issues_path] = (200, [issue(body=red_body("selftest/dokumentum", sha_tip,
                                                      [run(ios, "failure")]))])
    answers[f"issues/7/comments?per_page=100"] = (200, [])
    api, lines = watch_once(answers)
    case("red, the report is the issue body: no second report",
         api.posts == [] and "already reported" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Red, the marker is one of the issue's comments (its body has none): nothing to do.
    answers = red_answers((run(ios, "failure"),))
    answers[issues_path] = (200, [issue()])
    answers[f"issues/7/comments?per_page=100"] = (200, [comment_entry(marker(sha_tip) + " red")])
    api, lines = watch_once(answers)
    case("red, the report is a comment: no second report",
         api.posts == [] and "already reported" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Green, an open issue: the green comment and the close.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(run(ios, "success"), run(mac, "success"))),
               issues_path: (200, [issue()]), f"issues/7/comments?per_page=100": (200, []),
               f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, (comment_created,))
    case("green, an open issue: comments green and closes it",
         len(api.posts) == 2 and api.posts[0][1] == "issues/7/comments"
         and "green again" in api.posts[0][2]["body"]
         and marker("green " + sha_tip) in api.posts[0][2]["body"]
         and api.posts[1] == ("PATCH", "issues/7", {"state": "closed"})
         and "closed issue #7" in " ".join(lines),
         f"posts={api.posts!r}")

    # Green, the green comment is already there (a close that failed earlier): only the close.
    answers[f"issues/7/comments?per_page=100"] = (
        200, [comment_entry(green_body("selftest/dokumentum", sha_tip, [run(ios, "success")]))])
    api, lines = watch_once(answers)
    case("green already reported: only closes",
         api.posts == [("PATCH", "issues/7", {"state": "closed"})]
         and "green already reported" in " ".join(lines),
         f"posts={api.posts!r}")

    # Green, no open issue: nothing to do.
    answers[issues_path] = (200, [])
    # The phantom issue 0 serves the counter-proof that breaks the nothing-to-do branch.
    answers[f"issues/0/comments?per_page=100"] = (200, [])
    api, lines = watch_once(answers)
    case("green, no open issue: nothing to do",
         api.posts == [] and "nothing to do" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Missing: the real commits at a real moment (four hours after the fixture's runs), the real
    # check-runs answer on the tip (Release, main and Linux runs, but no Nightly one) — no current
    # Nightly run, so an issue opens that says so.
    missing_now = datetime(2026, 11, 23, 12, 0, tzinfo=timezone.utc)
    answers = {commits_path: (200, real_commits),
               check_runs_path(real_commits[0]["sha"]): (200, real_check_runs),
               check_runs_path(real_commits[1]["sha"]): (200, answer()),
               check_runs_path(real_commits[2]["sha"]): (200, answer()),
               issues_path: (200, []), f"labels/{LABEL}": (404, {"message": "Not Found"})}
    api, lines = watch_once(answers, (label_created, created_issue()), moment=missing_now)
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("missing: no current Nightly run on the real commits (the fixture)",
         len(api.posts) == 2
         and api.posts[1][2]["title"] == "No Nightly run in the last 20 hours (2026-11-23)"
         and marker("missing 2026-11-23") in body and "d1e2f3a" in body
         and "the last 3 commit(s)" in body
         and len([path for path in api.gets if "check-runs" in path]) == 3
         and "no fresh" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Missing again the same day, the issue open with the marker in its body: nothing to do.
    answers[issues_path] = (200, [issue(body=missing_body("selftest/dokumentum", missing_now,
                                                         real_commits[0]["sha"], 3))])
    answers[f"issues/7/comments?per_page=100"] = (200, [])
    api, lines = watch_once(answers, moment=missing_now)
    case("missing twice a day: no second report",
         api.posts == [] and "already reported" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Missing, an issue open from an earlier red: the missing report becomes a comment.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer()),
               issues_path: (200, [issue(body=red_body("selftest/dokumentum", sha_two,
                                                       [run(ios, "failure")]))]),
               f"issues/7/comments?per_page=100": (200, []),
               f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, (comment_created,))
    case("missing on a later day, an issue open: comments",
         api.posts == [("POST", "issues/7/comments", api.posts[0][2])]
         and marker("missing 2026-11-24") in api.posts[0][2]["body"]
         and "commented on issue #7" in " ".join(lines),
         f"posts={api.posts!r}")

    # Stale runs (older than the window) do not count, so the nightly counts as missing.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(run(ios, "success", completed=stale))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, (created_issue(),))
    case("stale runs (older than 20 hours) do not count",
         bool(api.posts) and api.posts[0][2]["title"] == missing_title(now)
         and "no fresh" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # A nightly still in progress: still running, nothing written, not missing.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(run(ios, None, status="in_progress"))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("a nightly still in progress: still running, nothing written",
         api.posts == [] and "still in progress" in " ".join(lines)
         and "no fresh" not in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # One completed and one still in progress (an issue open): still running, nothing written.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(run(ios, "success"),
                                                      run(mac, None, status="in_progress"))),
               issues_path: (200, [issue()]), f"issues/7/comments?per_page=100": (200, []),
               f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("one completed and one still in progress: still running, nothing written",
         api.posts == [] and "still in progress" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # Tonight's run in progress on an unchanged tip whose last night's runs completed (the tip
    # older than the window; tonight's placeholder has the higher id, as Xcode Cloud writes it):
    # still running, not a false "missing".
    answers = {commits_path: (200, [commit(sha_tip, old_date)]),
               check_runs_path(sha_tip): (200, answer(
                   run(ios, None, status="in_progress", started_at="2026-11-24T04:50:00Z",
                       run_id=200),
                   run(ios, "success", completed="2026-11-24T02:21:00Z",
                       started_at="2026-11-24T01:55:00Z", run_id=100))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("tonight's run in progress on an old tip: still running, not missing",
         api.posts == [] and "still in progress" in " ".join(lines)
         and "no fresh" not in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # The look-back stops at the first commit older than the window: the third is never asked.
    answers = {commits_path: (200, [commit(sha_tip, tip_date), commit(sha_two, old_date),
                                     commit(sha_three, old_date)]),
               check_runs_path(sha_tip): (200, answer()),
               check_runs_path(sha_two): (200, answer()),
               check_runs_path(sha_three): (200, answer()),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, (created_issue(),))
    asked = [path for path in api.gets if "check-runs" in path]
    case("the look-back stops at the first commit older than the window",
         asked == [check_runs_path(sha_tip), check_runs_path(sha_two)]
         and "the last 2 commit(s)" in api.posts[0][2]["body"],
         f"asked={asked!r}")

    # Only `Dokumentum | Nightly |` counts: the real tip's Release, main and Linux runs (plus a
    # fresh `lint`, as a real tip has) are ignored, so the verdict is the second commit's green.
    answers = {commits_path: (200, [commit(real_commits[0]["sha"], "2026-11-23T12:40:53Z"),
                                    commit(sha_two, "2026-11-23T08:00:00Z")]),
               check_runs_path(real_commits[0]["sha"]):
                   (200, {"total_count": 9,
                          "check_runs": real_check_runs["check_runs"] + [run("lint", "success")]}),
               check_runs_path(sha_two): (200, answer(run(ios, "success"), run(mac, "success"))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("only `Dokumentum | Nightly |` counts (Release, main and lint are ignored)",
         "green on b1c2d3e" in " ".join(lines) and "nothing to do" in " ".join(lines)
         and len([path for path in api.gets if "check-runs" in path]) == 2,
         f"lines={lines!r} gets={api.gets!r}")

    # The newest commit with current runs decides, not an older green one.
    answers = red_answers((run(ios, "failure", text=failed_text), run(mac, "success")))
    answers[commits_path] = (200, [commit(sha_tip, tip_date), commit(sha_two, "2026-11-23T08:00:00Z")])
    answers[check_runs_path(sha_two)] = (200, answer(run(ios, "success"), run(mac, "success")))
    api, lines = watch_once(answers, (label_created, created_issue()))
    case("the newest commit with runs decides, not an older green one",
         len(api.posts) == 2 and api.posts[1][2]["title"] == "Nightly red on a1b2c3d"
         and api.gets == [commits_path, check_runs_path(sha_tip), issues_path,
                          f"labels/{LABEL}"],
         f"posts={api.posts!r} gets={api.gets!r}")

    # One failed of two: only the failed check is in the report.
    api, lines = watch_once(red_answers((run(ios, "failure", text=failed_text), run(mac, "success"))),
                            (label_created, created_issue()))
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("one failed of two: only the failed check is in the report",
         "1 of 2" in body and ios in body and mac not in body,
         f"body={body!r}")

    # A real red run (the trimmed `filter=all` answer of pklnx/dokumentum-legacy#349's `action_required` macOS run, its
    # placeholders beside the completed runs): the report carries the failures, not the warnings
    # behind them — and the placeholders do not make it "still in progress".
    red_now = datetime(2026, 11, 21, 12, 0, tzinfo=timezone.utc)
    answers = {commits_path: (200, [commit(sha_tip, "2026-11-21T09:00:00Z")]),
               check_runs_path(sha_tip): (200, red_check_runs),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, (created_issue(),), moment=red_now)
    body = api.posts[0][2]["body"] if api.posts else ""
    case("a real red run (action_required, the red fixture): failures without the warnings",
         len(api.posts) == 1 and api.posts[0][2]["title"] == "Nightly red on a1b2c3d"
         and "`action_required`" in body and "DocumentListViewTests" in body
         and "## 18 Warnings" not in body and "Warning" not in body
         and marker(sha_tip) in body and body.endswith(SIGNATURE),
         f"posts={api.posts!r} body={body[:400]!r}")
    case("the real red answer's placeholders do not make it still running",
         "still in progress" not in " ".join(lines) and len(api.posts) == 1
         and api.posts[0][2]["title"] == "Nightly red on a1b2c3d",
         f"lines={lines!r} posts={api.posts!r}")

    # A real green answer (the green fixture, `filter=all`, ids in their real order): beside every
    # completed run sits its in-progress or queued placeholder with the same `started_at` — the
    # completed run must win by id, or the watch would always say "still in progress" and never
    # report anything.
    green_now = datetime(2026, 11, 23, 12, 0, tzinfo=timezone.utc)
    answers = {commits_path: (200, [commit("9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b",
                                           "2026-11-23T08:00:00Z")]),
               check_runs_path("9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b"):
                   (200, green_check_runs),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers, moment=green_now)
    case("a real green answer (filter=all): the completed run wins over its placeholder",
         api.posts == [] and "green on 9a8b7c6" in " ".join(lines)
         and "still in progress" not in " ".join(lines) and "nothing to do" in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # The newest run of a name by id still queued: still running, nothing written.
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(
                   run(ios, "success", completed="2026-11-24T02:21:00Z",
                       started_at="2026-11-24T01:55:00Z", run_id=100),
                   run(ios, None, status="queued", started_at="2026-11-24T04:55:00Z",
                       run_id=200))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("the newest run per name by id still queued: still running",
         api.posts == [] and "still in progress" in " ".join(lines)
         and "no fresh" not in " ".join(lines),
         f"posts={api.posts!r} lines={lines!r}")

    # A failures section longer than the limit is still trimmed.
    api, lines = watch_once(red_answers((run(ios, "failure", text="A" * 6000),)),
                            (label_created, created_issue()))
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("a long failures section is trimmed",
         "(trimmed: the first 4000 of 6000 characters" in body and "A" * 4000 in body
         and "A" * 4001 not in body,
         f"len={len(body)}")

    # `@` outside code is broken by a zero-width space; inside code it is left alone.
    at_text = ("## 1 Failure \n<code>@Sendable</code> and `@MainActor` and a bare @user in the "
               "failure message")
    api, lines = watch_once(red_answers((run(ios, "failure", text=at_text),)),
                            (label_created, created_issue()))
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("`@` outside code gets a zero-width space",
         "@\u200buser" in body and "@\u200bSendable" not in body and "@\u200bMainActor" not in body,
         f"body={body!r}")

    # A stray backtick inside <code> (and a <code> with attributes) keeps the escaping on.
    stray_text = ('## 1 Failure \n<code>a ` stray @tick</code> and '
                  '<code class="swift">@MainActor</code> then a bare @user')
    api, lines = watch_once(red_answers((run(ios, "failure", text=stray_text),)),
                            (label_created, created_issue()))
    body = api.posts[1][2]["body"] if len(api.posts) > 1 else ""
    case("a stray backtick inside <code> keeps the escaping on",
         "@\u200buser" in body and "@\u200btick" not in body and "@\u200bMainActor" not in body,
         f"body={body!r}")

    # The marker is on the second page of comments, behind the real Link header form
    # (`repositories/<id>`, not the repo slug): still no second report.
    answers = red_answers((run(ios, "failure"),))
    answers[issues_path] = (200, [issue()])
    answers[f"issues/7/comments?per_page=100"] = (
        200, [comment_entry("an older report")],
        f'<{comments_page2}>; rel="next"')
    answers[comments_page2] = (200, [comment_entry(marker(sha_tip) + " red")])
    api, lines = watch_once(answers, (comment_created,))
    case("the marker on the second comments page (real Link form): no second report",
         api.posts == [] and comments_page2 in api.gets
         and "already reported" in " ".join(lines),
         f"posts={api.posts!r} gets={api.gets!r}")

    # A next page this API cannot take raises, never a silently short list.
    answers[f"issues/7/comments?per_page=100"] = (
        200, [comment_entry("an older report")], '<https://evil.example/next>; rel="next"')
    api = FakeApi(answers, (comment_created,))
    try:
        watch(api, now)
        raised = False
    except ApiError:
        raised = True
    case("an unfollowable next page raises, never a short list",
         raised and api.posts == [], f"raised={raised} posts={api.posts!r}")

    # The check runs themselves follow their next page (the same real Link form).
    answers = {commits_path: (200, [commit(sha_tip, tip_date)]),
               check_runs_path(sha_tip): (200, answer(run(ios, "success")),
                                         f'<{checkruns_page2.format(sha=sha_tip)}>; rel="next"'),
               checkruns_page2.format(sha=sha_tip): (200, answer(run(mac, "success"))),
               issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})}
    api, lines = watch_once(answers)
    case("check-runs follow their next page (real Link form)",
         api.posts == [] and checkruns_page2.format(sha=sha_tip) in api.gets
         and "all 2 check run(s) succeeded" in " ".join(lines),
         f"posts={api.posts!r} gets={api.gets!r} lines={lines!r}")

    # A next page that never ends (the same `next` link every time) raises at the cap: the
    # first page plus MAX_PAGES - 1 repeats, then the loop gives up loudly.
    answers = red_answers((run(ios, "failure", text=failed_text),))
    answers[issues_path] = (200, [issue()])
    answers[f"issues/7/comments?per_page=100"] = (
        200, [comment_entry("an older report")], f'<{comments_page2}>; rel="next"')
    answers[comments_page2] = (200, [comment_entry("an older report")],
                               f'<{comments_page2}>; rel="next"')
    api = FakeApi(answers, (comment_created,))
    try:
        watch(api, now)
        raised = False
    except ApiError:
        raised = True
    repeats = len([path for path in api.gets if path == comments_page2])
    case("a next page that never ends raises at the cap",
         raised and api.posts == [] and repeats == MAX_PAGES - 1,
         f"raised={raised} posts={api.posts!r} repeats={repeats}")

    # A commits answer that is not a list raises.
    api = FakeApi({commits_path: (200, {}), issues_path: (200, []),
                   f"labels/{LABEL}": (200, {"name": LABEL})})
    try:
        watch(api, now)
        raised = False
    except ApiError:
        raised = True
    case("a commits answer that is not a list raises",
         raised and api.posts == [], f"raised={raised} posts={api.posts!r}")

    # A check-runs answer without a check_runs list raises.
    api = FakeApi({commits_path: (200, [commit(sha_tip, tip_date)]),
                   check_runs_path(sha_tip): (200, {"total_count": 0, "check_runs": {}}),
                   issues_path: (200, []), f"labels/{LABEL}": (200, {"name": LABEL})})
    try:
        watch(api, now)
        raised = False
    except ApiError:
        raised = True
    case("a check-runs answer without a check_runs list raises",
         raised and api.posts == [], f"raised={raised} posts={api.posts!r}")

    # --dry-run writes nothing, with and without an open issue.
    answers = red_answers((run(ios, "failure", text=failed_text),))
    answers[issues_path] = (200, [issue()])
    answers[f"issues/7/comments?per_page=100"] = (200, [])
    api, lines = watch_once(answers, dry_run=True)
    answers[issues_path] = (200, [])
    api2, lines2 = watch_once(answers, dry_run=True)
    case("--dry-run writes nothing",
         api.posts == [] and "would comment on issue #7" in " ".join(lines)
         and api2.posts == [] and "would open a new issue" in " ".join(lines2),
         f"posts={api.posts!r}/{api2.posts!r} lines={lines!r}/{lines2!r}")

    # A failed API call aborts before anything is written.
    api = FakeApi({commits_path: (403, []), issues_path: (200, []),
                   f"labels/{LABEL}": (200, {"name": LABEL})})
    try:
        watch(api, now)
        raised = False
    except ApiError:
        raised = True
    case("a failed API call aborts before anything is written",
         raised and api.posts == [], f"raised={raised} posts={api.posts!r}")

    if failures:
        print(f"self-test failed ({failures} of {total} cases)")
        raise SystemExit(1)
    print(f"nightly-watch self-test passed ({total} cases)")


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dry-run", action="store_true",
                        help="read only: print what would happen, write nothing")
    parser.add_argument("--self-test", action="store_true",
                        help="run the self-test on canned API answers, without network")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    token = os.environ.get("GITHUB_TOKEN")
    repo = os.environ.get("GITHUB_REPOSITORY")
    wanted = [name for name, value in (("GITHUB_TOKEN", token), ("GITHUB_REPOSITORY", repo))
              if not value]
    if wanted:
        print("error: set " + " and ".join(wanted), file=sys.stderr)
        return 2
    api = GitHubApi(repo, token)
    try:
        lines = watch(api, datetime.now(timezone.utc), args.dry_run)
    except ApiError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1
    for line in lines:
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main())
