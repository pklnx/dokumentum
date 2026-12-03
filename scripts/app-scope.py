#!/usr/bin/env python3
"""The docs rule of the pre-merge gate (scripts/pr-gate.sh; docs/development/checks.md, "The pre-merge gate").

A commit is `docs` when every file it changes since the merge base with the base (`base...head`) is a docs file, and
`full` otherwise. If in doubt, the answer is `full`: no changed files, a diff that cannot be read, or any error.
Docs files are `docs/**`, a `*.md` in the root or directly in `.claude/`, `.github/ISSUE_TEMPLATE/**` and
`.github/labels.json`. A `*.md` anywhere else (`Dokumentum/Notes.md`, `Packages/X/README.md`) is not a docs file, and
neither is a workflow, an action, a script or a test plan. A rename counts with its old and its new name.

    python3 scripts/app-scope.py --base <commit> --head <commit> [--repo <dir>]   # prints `docs` or `full`
    python3 scripts/app-scope.py --core --base <commit> --head <commit>        # prints `core` or `none`
    python3 scripts/app-scope.py --self-test

pr-gate.sh runs this file from its own checkout of `main`, never from the tree it tests.
With --core, any change under Packages/ or to .xcode-version needs the one-thread Core run.
An empty diff or an error answers core.
"""
import argparse
import os
import subprocess
import sys
import tempfile

DOCS_PREFIXES = ("docs/", ".github/ISSUE_TEMPLATE/")
DOCS_FILES = (".github/labels.json",)


def is_docs(path):
    if path.startswith(DOCS_PREFIXES) or path in DOCS_FILES:
        return True
    if not path.endswith(".md"):
        return False
    folder, _, _ = path.rpartition("/")
    return folder in ("", ".claude")


def changed_files(base, head, cwd="."):
    """The paths changed since the merge base, renames as delete and add, so both names count. None when git fails."""
    result = subprocess.run(
        ["git", "diff", "--name-only", "-z", "--no-renames", f"{base}...{head}", "--"],
        cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)
    if result.returncode != 0:
        return None
    return [p.decode("utf-8", "surrogateescape") for p in result.stdout.split(b"\0") if p]


def classify(files):
    files = [f for f in (files or []) if f]
    if files and all(is_docs(f) for f in files):
        return "docs"
    return "full"


def classify_core(files):
    files = [f for f in (files or []) if f]
    if not files or any(f.startswith("Packages/") or f == ".xcode-version" for f in files):
        return "core"
    return "none"


def scope(base, head, cwd=".", core=False):
    fallback = "core" if core else "full"
    if not base or not head:
        return fallback
    return (classify_core if core else classify)(changed_files(base, head, cwd))


def self_test():
    docs = ["docs/development/index.md", "docs/img/a.png", "README.md", "CLAUDE.md", ".claude/HANDOVER.md",
            ".github/ISSUE_TEMPLATE/bug.yml", ".github/labels.json", "docs/new name.md"]
    for path in docs:
        assert is_docs(path), path
    code = ["Dokumentum/App.swift", "scripts/app-scope.py", "scripts/pr-gate.sh", "ci_scripts/ci_post_clone.sh",
            ".github/workflows/checks.yml", ".github/workflows/release.yml", ".github/actions/install-swift/action.yml",
            ".github/dependabot.yml", "TestPlans/Default.xctestplan", "Config/Unsigned.xcconfig",
            "Dokumentum/Localizable.xcstrings", "Packages/X/README.md", "Dokumentum/Notes.md", ".claude/agents/x.md",
            "docsx/a.txt", "mydocs/a.txt", ".github/labels.jsonx", ".github/ISSUE_TEMPLATE", "a.md.swift",
            "Dokumentum.xcodeproj/project.pbxproj", "LICENSE", ".xcode-version", ".gitignore"]
    for path in code:
        assert not is_docs(path), path
    assert classify(["docs/a.md"]) == "docs"
    assert classify(["docs/a.md", "README.md"]) == "docs"
    assert classify(["docs/a.md", "Dokumentum/App.swift"]) == "full"
    assert classify(["docs/a.md", "Dokumentum/Notes.md"]) == "full", "a *.md outside the docs places"
    assert classify([".github/workflows/checks.yml"]) == "full", "a workflow is never docs"
    assert classify([]) == "full" and classify([""]) == "full" and classify(None) == "full"
    assert scope("", "b") == "full" and scope("a", "") == "full"
    for path in ("Packages/DokumentumCore/Sources/A.swift", "Packages/DokumentumCore/Tests/A.swift",
                 "Packages/DokumentumKit/Sources/DokumentumTestSupport/Waiting.swift",
                 "Packages/DokumentumCore/Package.swift", "Packages/New/Resource.txt", ".xcode-version"):
        assert classify_core([path]) == "core", "core path: " + path
    for path in ("Dokumentum/App.swift", "docs/a.md", "scripts/pr-gate.sh"):
        assert classify_core([path]) == "none", "non-core path: " + path
    for files in ([], [""], None):
        assert classify_core(files) == "core", "empty core diff"
    assert scope("", "b", core=True) == "core"

    env = dict(os.environ, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="t",
               GIT_AUTHOR_EMAIL="t@t", GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")

    def git(cwd, *args):
        subprocess.run(["git", "-c", "commit.gpgsign=false", *args], cwd=cwd, env=env, check=True,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def write(cwd, path, text):
        full = os.path.join(cwd, path)
        os.makedirs(os.path.dirname(full), exist_ok=True)
        with open(full, "w") as handle:
            handle.write(text)

    def sha(cwd):
        return subprocess.run(["git", "rev-parse", "HEAD"], cwd=cwd, env=env, stdout=subprocess.PIPE, check=True,
                              universal_newlines=True).stdout.strip()

    def branch(cwd, name, files, start="main"):
        git(cwd, "checkout", "-q", "-B", name, start)
        for path, text in files.items():
            write(cwd, path, text)
        git(cwd, "add", "-A")
        git(cwd, "commit", "-q", "--allow-empty", "-m", name)
        return sha(cwd)

    with tempfile.TemporaryDirectory() as root:
        git(root, "init", "-q")
        git(root, "symbolic-ref", "HEAD", "refs/heads/main")
        write(root, "docs/a.md", "a\n")
        write(root, "Dokumentum/App.swift", "x\n")
        write(root, "Packages/DokumentumCore/Sources/A.swift", "a\n")
        git(root, "add", "-A")
        git(root, "commit", "-q", "-m", "base")
        base = sha(root)
        docs_head = branch(root, "docs", {"docs/a.md": "b\n", "docs/new name.md": "c\n", "README.md": "r\n"})
        assert scope(base, docs_head, root) == "docs", "docs"
        code_head = branch(root, "code", {"docs/a.md": "b\n", "Dokumentum/App.swift": "y\n"})
        assert scope(base, code_head, root) == "full", "code"
        notes_head = branch(root, "notes", {"docs/a.md": "b\n", "Dokumentum/Notes.md": "n\n"})
        assert scope(base, notes_head, root) == "full", "a *.md in the app's folder"
        assert scope(base, branch(root, "empty", {}), root) == "full", "an empty diff"
        git(root, "checkout", "-q", "-B", "move", "main")
        git(root, "mv", "Dokumentum/App.swift", "docs/App.md")
        git(root, "commit", "-q", "-m", "move")
        assert scope(base, sha(root), root) == "full", "a rename counts both names"
        git(root, "checkout", "-q", "-B", "move-docs", "main")
        git(root, "mv", "docs/a.md", "docs/b.md")
        git(root, "commit", "-q", "-m", "move docs")
        assert scope(base, sha(root), root) == "docs", "a rename inside docs"
        newer = branch(root, "main", {"Dokumentum/Other.swift": "o\n"})
        assert scope(newer, docs_head, root) == "docs", "only what the head changed since the merge base"
        assert scope(base, "1" * 40, root) == "full", "a git error"
        assert scope(base, "1" * 40, root, core=True) == "core", "core git error"
        assert scope(base, base, root, core=True) == "core", "core empty diff"
        assert scope(base, code_head, root, core=True) == "none", "app only"
        core_head = branch(root, "core", {"Packages/DokumentumCore/Tests/A.swift": "t\n"})
        assert scope(base, core_head, root, core=True) == "core", "core test"
        git(root, "checkout", "-q", "-B", "move-core", base)
        git(root, "mv", "Packages/DokumentumCore/Sources/A.swift", "docs/Core.md")
        git(root, "commit", "-q", "-m", "move core")
        assert scope(base, sha(root), root, core=True) == "core", "core rename counts both names"
    print("app-scope self-test passed.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", default="")
    parser.add_argument("--head", default="")
    parser.add_argument("--repo", default=".")
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--core", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return 0
    try:
        result = scope(args.base, args.head, args.repo, core=args.core)
    except Exception as error:  # Any error means run.
        result = "core" if args.core else "full"
        print(f"app-scope: {error!r}, so the scope is {result}.", file=sys.stderr)
    print(result)
    return 0


if __name__ == "__main__":
    sys.exit(main())
