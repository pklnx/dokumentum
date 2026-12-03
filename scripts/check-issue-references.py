#!/usr/bin/env python3
"""Checks that a bare issue or PR reference in a tracked text file can be an issue of this repository (#47; docs/development/checks.md, "Issue references").

The repository was started from a private one (pklnx/dokumentum-legacy). A bare `#<n>` here means an issue or PR of
THIS repository; one of the previous repository is written `pklnx/dokumentum-legacy#<n>`.

A reference is `#` and 1 to 4 digits (no leading zero), with no word character, `&`, `#`, `/`, `{` or `$` before the
`#` (so `page#12`, `&#38;`, `a/#3`, `${#2}` and `$#` are not references) and no word character or `-` after the number
(so hex colours such as `#9791f1` and anchors such as `#2-section` are not references); a `/` before the `#` is allowed
after `#<digits>/`, so the second number of `#14/#15` is found. Also references: `<owner>/<repo>#<n>` and
`github.com/<owner>/<repo>/(issues|pull)/<n>`.

R1  A bare reference, `pklnx/dokumentum#<n>` and `github.com/pklnx/dokumentum/(issues|pull)/<n>` need
    1 <= n <= C, the ceiling: the highest number this repository can have given out.
R2  `pklnx/dokumentum-legacy#<n>`, `github.com/pklnx/dokumentum-legacy/...` and every other `<owner>/<repo>#<n>` are
    valid whatever n is.
R3  C = max(FLOOR, H) + SLACK. H is the highest `(#<n>)` that ends the subject of the last HISTORY commits of HEAD
    (first parent): squash merges are named after their PR, and issues and PRs share one number sequence. Without
    readable history (no git, a shallow clone) H is FLOOR, and the summary line says so.
R4  Not vacuous: fewer than MIN_FILES scanned files or fewer than MIN_REFERENCES references in total fail the run.
R5  ALLOWED lists `(path, exact line text, reason)` that are not reported; an entry that matches nothing is stale and
    fails. It is empty: a reference that is none (a hex colour is not one) needs no entry.

Tracked files are those `git ls-files` lists. A file with a NUL byte in its first 8 KB is skipped and named; a
symlink is not followed. No network. The self-test builds its fixture numbers at run time, so this file holds no bare
number above the ceiling and needs no exception.

    python3 scripts/check-issue-references.py            # from anywhere in the repository
    python3 scripts/check-issue-references.py --self-test
"""
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

# The highest number of this repository when the check was written: the 46 copied issues and this one.
# Raise it when a real issue or PR above the ceiling is cited (the rare case; the history rule follows the merges).
FLOOR = 47
# Issues and PRs that exist but are not merged yet: a plan creates up to about ten sub-issues at once, and an
# implementer cites its own issue in the comments it writes.
SLACK = 40
# How many first-parent commits of HEAD are read for H.
HISTORY = 300
# A broken pattern, an unreadable file list or a tree stripped of references fails loudly: the tree has about 800
# tracked files and about 4,400 references.
MIN_FILES = 500
MIN_REFERENCES = 100
LEGACY = "pklnx/dokumentum-legacy"
THIS = "pklnx/dokumentum"
# (path, exact line text, reason): a reference line that must stay as it is. Empty.
ALLOWED = []

_BEFORE = r"(?:(?<![\w&#/{$])|(?<=#\d/)|(?<=#\d\d/)|(?<=#\d\d\d/)|(?<=#\d\d\d\d/))"
_AFTER = r"(?![\w-])"
BARE = re.compile(_BEFORE + r"#([1-9]\d{0,3})" + _AFTER)
# <owner>/<repo>#<n>; the owner and the repository may hold word characters, dots and hyphens.
QUALIFIED = re.compile(r"(?<![\w.-])([\w.-]+/[\w.-]+)#([1-9]\d{0,3})" + _AFTER)
URL = re.compile(r"github\.com/([\w.-]+/[\w.-]+)/(?:issues|pull)/(\d+)(?![\w-])")


def tracked_files(root):
    output = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], check=True, capture_output=True).stdout
    return [name for name in output.decode("utf-8").split("\0") if name]


def ceiling(root):
    """(C, H or None, note). H is None when the history cannot be read or holds no `(#<n>)` subject."""
    height = None
    note = ""
    try:
        result = subprocess.run(["git", "-C", str(root), "log", "--first-parent", f"-{HISTORY}", "--format=%s", "HEAD"],
                                capture_output=True, text=True)
        if result.returncode != 0:
            note = "history not readable"
        else:
            numbers = [int(m.group(1)) for m in (re.search(r"\(#(\d+)\)$", s) for s in result.stdout.splitlines()) if m]
            height = max(numbers) if numbers else None
            note = "" if numbers else "no (#<n>) subject in the history"
    except OSError:
        note = "git not available"
    return max(FLOOR, height or 0) + SLACK, height, note


def references(line):
    """(kind, number, text) for every reference on the line: kind is "this" (bare rule) or "other" (valid)."""
    found = []
    for match in BARE.finditer(line):
        found.append(("this", int(match.group(1)), match.group(0)))
    for match in QUALIFIED.finditer(line):
        kind = "this" if match.group(1).lower() == THIS else "other"
        found.append((kind, int(match.group(2)), match.group(0)))
    for match in URL.finditer(line):
        kind = "this" if match.group(1).lower() == THIS else "other"
        found.append((kind, int(match.group(2)), match.group(0)))
    return found


def check(root, out, min_files=MIN_FILES, min_references=MIN_REFERENCES, allowed=None):
    """Scans the tracked files; the lines of the report go to `out`; returns the exit code."""
    allowed = ALLOWED if allowed is None else allowed
    top, height, note = ceiling(root)
    used = set()
    scanned = bare = qualified = 0
    skipped, problems = [], []
    for name in tracked_files(root):
        path = root / name
        if path.is_symlink() or not path.is_file():
            continue
        data = path.read_bytes()
        if b"\0" in data[:8192]:
            skipped.append(name)
            continue
        scanned += 1
        for number, line in enumerate(data.decode("utf-8", errors="replace").split("\n"), start=1):
            for kind, value, text in references(line):
                if kind == "other":
                    qualified += 1
                    continue
                bare += 1
                if value <= top:
                    continue
                entry = next((a for a in allowed if a[0] == name and a[1] == line), None)
                if entry is not None:
                    used.add(entry)
                    continue
                problems.append(f"{name}:{number}: {text} is above the ceiling {top}: it cannot be an issue of this "
                                f"repository yet; a reference to the previous repository is written {LEGACY}#{value}")
    for entry in allowed:
        if entry not in used:
            problems.append(f"{entry[0]}: stale ALLOWED entry, no line matches: {entry[1]!r}")
    for name in skipped:
        out.append(f"skipped (a NUL byte in its first 8 KB): {name}")
    where = f"history up to #{height}" if height else f"no history ({note})"
    out.append(f"scanned {scanned} files, {bare + qualified} references: {bare} bare, {qualified} qualified; "
               f"ceiling {top} ({where}, floor {FLOOR}, slack {SLACK})")
    if scanned < min_files:
        problems.append(f"only {scanned} files scanned, fewer than {min_files}: nothing was checked")
    if bare + qualified < min_references:
        problems.append(f"only {bare + qualified} references found, fewer than {min_references}: nothing was checked")
    out.extend(f"error: {problem}" for problem in problems)
    return 1 if problems else 0


def git(root, *args, **kwargs):
    base = ["git", "-C", str(root), "-c", "user.name=t", "-c", "user.email=t@example.invalid",
            "-c", "commit.gpgsign=false"]
    subprocess.run(base + list(args), check=True, capture_output=True, **kwargs)


def self_test():
    failures = []
    temporary = []

    def tree(files, subjects=("fixture",), links=None):
        """A temporary git repository: one commit per subject, the files in the first one; returns its root."""
        root = Path(tempfile.mkdtemp(prefix="issue-refs-"))
        temporary.append(root)
        git(root, "init", "-q")
        for name, content in files.items():
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(content if isinstance(content, bytes) else content.encode("utf-8"))
        for name, destination in (links or {}).items():
            os.symlink(destination, root / name)
        git(root, "add", "-A")
        for index, subject in enumerate(subjects):
            git(root, "commit", "-q", "--allow-empty", "-m", subject)
        return root

    def run(files, subjects=("fixture",), links=None, allowed=(), min_files=1, min_references=0):
        root = tree(files, subjects, links)
        out = []
        code = check(root, out, min_files, min_references, list(allowed))
        return code, "\n".join(out)

    def expect(name, condition, detail=""):
        if not condition:
            failures.append(f"{name}: {detail}")

    def n(value):
        return "#" + str(value)

    top = FLOOR + SLACK  # no history subject in a fixture repository: the floor decides
    legacy = lambda value: LEGACY + n(value)  # noqa: E731
    above = top + 1

    # R1: the boundary, and what is no reference
    code, text = run({"a.md": f"x {n(top)}\n"})
    expect("a number at the ceiling passes", code == 0, text)
    code, text = run({"a.md": f"x {n(above)}\n"})
    expect("a number above the ceiling fails", code == 1 and "a.md:1:" in text and f"{n(above)} is above" in text, text)
    code, text = run({"a.md": f"{n(0)} {n('00012')} {n(1)}\n"})
    expect("#0 and a leading zero are no references", code == 0 and "1 references: 1 bare" in text, text)
    # R2: qualified forms pass whatever the number
    qualified = (f"{legacy(above)} owner/repo{n(above)} https://github.com/{LEGACY}/pull/{above} "
                 f"https://github.com/selftest/dokumentum/issues/{above}\n")
    code, text = run({"a.md": qualified})
    expect("qualified forms pass", code == 0 and "4 references: 0 bare, 4 qualified" in text, text)
    # this repository, qualified, follows the bare rule
    code, text = run({"a.md": f"{THIS}{n(above)}\n"})
    expect("this repository's qualified form fails above the ceiling", code == 1, text)
    code, text = run({"a.md": f"{THIS}{n(top)}\n"})
    expect("this repository's qualified form passes at the ceiling", code == 0, text)
    # URL forms of this repository
    code, text = run({"a.md": f"https://github.com/{THIS}/issues/{above}\n"})
    expect("an issue URL above the ceiling fails", code == 1 and "above the ceiling" in text, text)
    code, text = run({"a.md": f"https://github.com/{THIS}/issues/{top} https://github.com/{THIS}/pull/{top}\n"})
    expect("issue and PR URLs at the ceiling pass", code == 0 and "2 references: 2 bare" in text, text)
    # every form is found (all with a number above the ceiling, so each is reported)
    forms = {
        "paren": f"(see {n(above)})", "pr": f"PR {n(above)}", "issue": f"issue {n(above)}",
        "list": f"{n(above)}, {n(above + 1)}", "and": f"{n(above)} and {n(above + 1)}",
        "slash": f"{n(above)}/{n(above + 1)}", "possessive": f"{n(above)}'s plan", "colon": f"{n(above)}: text",
    }
    for form, text_ in forms.items():
        code, out = run({"a.md": text_ + "\n"})
        count = 2 if form in ("list", "and", "slash") else 1
        expect(f"form {form} is found", code == 1 and out.count("is above the ceiling") == count, out)
    for name, content, count in [
        ("start.md", f"{n(above)} starts the line\n", 1), ("table.md", f"| a | {n(above)} |\n", 1),
        ("code.swift", f"// {n(above)}\n/// {n(above)}\nlet s = \"{n(above)}\"\n", 3),
        ("code.py", f"x = \"see {n(above)}\"  # {n(above)}\n", 2),
    ]:
        code, out = run({name: content})
        expect(f"{name} is scanned", code == 1 and out.count("is above the ceiling") == count, out)
    # not references
    not_references = ["#9791f1", "#3B82F6", "${" + n(2) + "}", "$#", "&" + n(38) + ";", "(#some-anchor)", "page" + n(12),
                      "a/" + n(3), "/text" + n(2) + "Fxml", "#<n>", "#N", n(12345), n(2) + "-section", n("0123"),
                      "#define", "#expect(x)"]
    code, out = run({"a.md": "\n".join(not_references) + "\n"})
    expect("not references are not counted", code == 0 and "0 references" in out, out)
    # R3: the ceiling from the history
    code, out = run({"a.md": f"{n(60 + SLACK)}\n"}, subjects=("one", "Add x (" + n(60) + ")", "two (not a PR)"))
    expect("the ceiling follows the squash subject", code == 0 and f"ceiling {60 + SLACK} " in out, out)
    code, out = run({"a.md": f"{n(above)}\n"}, subjects=("Add x (" + n(10) + ")",))
    expect("a subject below the floor changes nothing", code == 1 and f"ceiling {top} " in out, out)
    code, out = run({"a.md": "x\n"}, subjects=("one", "two"))
    expect("no (#<n>) subject: the floor, said in the summary", f"ceiling {top} (no history" in out, out)
    code, out = run({"a.md": f"{n(above)}\n"}, subjects=("Fix (" + n(9999) + ") typo in the middle",))
    expect("a number in the middle of a subject is not read", f"ceiling {top} " in out and code == 1, out)
    # R4: not vacuous
    code, out = run({}, min_files=MIN_FILES, min_references=MIN_REFERENCES)
    expect("an empty tree fails", code == 1 and "nothing was checked" in out, out)
    code, out = run({"a.md": f"{n(1)} {n(2)}\n"}, min_files=2, min_references=1)
    expect("too few files fail", code == 1 and "fewer than 2" in out, out)
    code, out = run({"a.md": f"{n(1)}\n"}, min_files=1, min_references=2)
    expect("too few references fail", code == 1 and "fewer than 2" in out, out)
    code, out = run({"a.md": "no reference\n"}, min_files=1, min_references=1)
    expect("a tree where nothing is found fails", code == 1, out)
    # skipped and symlink
    code, out = run({"bin.dat": b"\0" + n(above).encode(), "a.md": "x\n"})
    expect("a NUL file is skipped and named", code == 0 and "skipped (a NUL byte in its first 8 KB): bin.dat" in out, out)
    outside_root = Path(tempfile.mkdtemp(prefix="issue-refs-outside-"))
    temporary.append(outside_root)
    outside = outside_root / "t.md"
    outside.write_text(n(above) + "\n", encoding="utf-8")
    code, out = run({"a.md": "x\n"}, links={"link.md": str(outside)})
    expect("a symlink is not followed", code == 0 and "1 files" in out, out)
    # R5: ALLOWED
    line = f"keep {n(above)} as it is"
    code, out = run({"a.md": f"{line}\nother {n(above)}\n"}, allowed=[("a.md", line, "reason")])
    expect("an entry silences exactly its line", code == 1 and "a.md:2:" in out and "a.md:1:" not in out, out)
    code, out = run({"a.md": "clean\n"}, allowed=[("a.md", line, "reason")])
    expect("an entry that matches nothing is stale", code == 1 and "stale ALLOWED entry" in out, out)
    # the summary line and the exit code of a green run
    code, out = run({"a.md": f"{n(1)} {legacy(300)}\n"})
    expect("a green run prints the summary", code == 0 and out.startswith("scanned 1 files, 2 references: 1 bare, 1 qualified"), out)
    # this file is scanned like every file and holds no finding
    here = Path(__file__).resolve()
    own = []
    for number, text_ in enumerate(here.read_text(encoding="utf-8").split("\n"), start=1):
        own += [f"{number}: {t}" for kind, value, t in references(text_) if kind == "this" and value > top]
    expect("the script's own text has no finding", not own, "; ".join(own))

    for folder in temporary:
        shutil.rmtree(folder, ignore_errors=True)
    for failure in failures:
        print(f"FAIL {failure}")
    print(f"self-test: {'FAILED' if failures else 'ok'} ({len(failures)} failures)")
    return 1 if failures else 0


def main():
    root = Path(__file__).resolve().parent.parent
    out = []
    code = check(root, out)
    print("\n".join(out))
    return code


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    if sys.argv[1:]:
        print("usage: check-issue-references.py [--self-test]", file=sys.stderr)
        sys.exit(2)
    sys.exit(main())
