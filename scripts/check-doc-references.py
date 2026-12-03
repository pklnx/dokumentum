#!/usr/bin/env python3
"""Checks that the references between the development docs, and from code comments to them, resolve, so a
renamed file or heading fails on the pull request and not months later (pklnx/dokumentum-legacy#295).

Scanned: docs/**/*.md, CLAUDE.md, README.md and .claude/*.md (all text), and the comments of other files: in Swift
files the text after `//` and the `/* */` blocks, in Python files the text after `#` and the docstrings, in
`.github/**/*.yml` and `scripts/*.sh` the text after `#`. Whole Python files are not read, so a string literal that
happens to hold a file name and a quote is not a reference. Checked:

1. Every `docs/development/<file>.md` path that is mentioned exists.
2. Every relative Markdown link `[text](target)` (and `[label]: target` definition) in a Markdown file
   resolves to a file or directory, and a `#anchor` on a Markdown target names a heading of that file
   (GitHub's anchor rules: lower case, punctuation dropped, spaces become hyphens, a repeated heading gets
   `-1`, `-2`, ...). Links in code blocks and code spans, and links with a scheme (https:, mailto:), are skipped.
3. Every file-plus-section reference finds its section in that file. Two forms are recognised:

       <file>.md, "<Section>"        e.g.  [release.md](./release.md), "Gates before a TestFlight build"
       "<Section>" in <file>.md      e.g.  "Thumbnail backfill" in [processing.md](./processing.md)

   <file>.md is a Markdown link, a bare name or a path, with or without backticks. The quotes are straight (") or
   curly (“ ”). The quoted name may wrap across a line break (leading indentation, `>`, `//`, `///` or `#` of the
   next line are ignored), and the break may also fall between the file and the quote or between the quote and
   `in`. It must equal a heading, or any bold phrase (`**...**`, not only a paragraph lead; a trailing `.`, `:` or `,`
   is ignored), of that file; case and whitespace do not matter. Code spans and fenced code blocks (three or more
   backticks or tildes) are not read for headings and bold phrases.

Excluded on purpose, because they cannot be matched reliably: a reference with words between the file and the
quote (`release.md, M1: "the first open"`), a section named without a file (`see "Gates"`), a bare file name
without a section, and bare names in prose (`README.md`) that are not links or `docs/development/` paths.

    python3 scripts/check-doc-references.py            # from anywhere in the repository
    python3 scripts/check-doc-references.py --self-test
"""
import ast
import os
import re
import sys
import tempfile
import urllib.parse

SKIP_DIRS = {"build", "node_modules", "Pods", "DerivedData"}
SELF = "check-doc-references.py"

FENCE = re.compile(r"^(\s*>?\s*)(`{3,}|~{3,})(.*)$")
# A closing `#` sequence needs a space before it: `## Using C#` keeps its `#`.
HEADING = re.compile(r"^ {0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$")
CODE_SPAN = re.compile(r"`[^`\n]*`")
BOLD = re.compile(r"\*\*(.+?)\*\*", re.S)
LINK = re.compile(r"(?<!\\)\[(?:[^\[\]]|\[[^\]]*\])*\]\(\s*<?([^)\s>]*)>?(?:\s+(?:\"[^\"]*\"|'[^']*'))?\s*\)")
DEFINITION = re.compile(r"^\s{0,3}\[[^\]]+\]:\s*<?(\S+?)>?(?:\s+.*)?$", re.M)
DOC_PATH = re.compile(r"docs/development/([A-Za-z0-9_.-]+\.md)\b")

# A cited file: the target of a Markdown link, or a bare name or path (optionally in backticks).
_LINK_FILE = r"\]\((?P<l>[^)\s#]+?\.md)(?:#[^)\s]*)?\)"
_PLAIN_FILE = r"(?P<p>[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.md)`?"
FILE_THEN_SECTION = re.compile(
    r"(?:" + _LINK_FILE + "|" + _PLAIN_FILE + r"),[ \t]*(?:\n[ \t>/#]*)?[\"\u201c](?P<q>[^\"\u201c\u201d]{1,150})[\"\u201d]"
)
SECTION_THEN_FILE = re.compile(
    r"[\"\u201c](?P<q>[^\"\u201c\u201d]{1,150})[\"\u201d][ \t]*(?:\n[ \t>/#]*)?\bin[ \t]*(?:\n[ \t>/#]*)?"
    r"(?:\[[^\]]*\]\((?P<l>[^)\s#]+?\.md)(?:#[^)\s]*)?\)|`?(?P<p>[A-Za-z0-9_./-]*[A-Za-z0-9_-]\.md)`?)"
)


def norm(text: str) -> str:
    """A section name for comparison: one line, single spaces, no trailing sentence punctuation, lower case."""
    text = re.sub(r"\s*\n[\s>/#]*", " ", text)
    return re.sub(r"\s+", " ", text).strip().rstrip(".:,;").strip().casefold()


def strip_inline(text: str) -> str:
    """Heading text as rendered: links to their text, no code ticks, emphasis or images."""
    text = re.sub(r"!?\[([^\]]*)\]\([^)]*\)", r"\1", text)
    text = text.replace("`", "")
    text = re.sub(r"(\*\*|__|\*|_(?=\S))", lambda m: "" if m.group(1) in ("**", "*", "__") else m.group(1), text)
    return text.strip()


def slug(heading: str) -> str:
    """GitHub's anchor of a heading (without the -1, -2 suffix for repeats)."""
    text = strip_inline(heading).lower()
    text = re.sub(r"[^\w\- ]", "", text)
    return text.replace(" ", "-")


def blank_fences(text: str) -> str:
    """The text with the lines of fenced code blocks emptied (line numbers stay the same)."""
    out, fence = [], None
    for line in text.split("\n"):
        match = FENCE.match(line)
        if fence is None and match:
            fence = match.group(2)
            out.append("")
        elif fence is not None:
            # A closing fence uses the same character, is at least as long as the opening one and has no text after it.
            if match and match.group(2)[0] == fence[0] and len(match.group(2)) >= len(fence) and not match.group(3).strip():
                fence = None
            out.append("")
        else:
            out.append(line)
    return "\n".join(out)


class Markdown:
    """The anchors, heading names and bold leads of one Markdown file."""

    def __init__(self, text: str):
        body = blank_fences(text)
        self.anchors, self.names, self.bold = set(), set(), set()
        seen = {}
        for line in body.split("\n"):
            match = HEADING.match(line)
            if not match:
                continue
            base = slug(match.group(2))
            count = seen.get(base, 0)
            seen[base] = count + 1
            self.anchors.add(base if count == 0 else f"{base}-{count}")
            self.names.add(norm(strip_inline(match.group(2))))
        # `**` inside a code span (`docs/**/*.md`) is not emphasis: hide those asterisks while pairing.
        hidden = CODE_SPAN.sub(lambda m: m.group(0).replace("*", "\x01"), body)
        for match in BOLD.finditer(hidden):
            lead = norm(strip_inline(match.group(1).replace("\x01", "*")))
            self.bold.add(lead)
            # A lead may carry a trailing tag: **Concurrent saves (I6).** is also "Concurrent saves".
            self.bold.add(re.sub(r"\s*\([^()]*\)$", "", lead))

    def has_section(self, name: str) -> bool:
        name = norm(strip_inline(name))
        return name in self.names or name in self.bold


def docstring_lines(text: str) -> set:
    """The 0-based line numbers a Python file's docstrings (module, class, function) cover."""
    try:
        tree = ast.parse(text)
    except SyntaxError:
        return set()
    covered = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)) and node.body:
            first = node.body[0]
            if (isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant)
                    and isinstance(first.value.value, str)):
                covered.update(range(first.lineno - 1, first.end_lineno))
    return covered


def comment_text(path: str, text: str) -> str:
    """What a file says in prose: all of a Markdown file; of other files only the comments (see the header)."""
    if path.endswith(".md"):
        return text
    swift = path.endswith(".swift")
    marker = "//" if swift else "#"  # for .py, .yml and .sh
    lines = text.split("\n")
    keep = docstring_lines(text) if path.endswith(".py") else set()
    out = []
    for number, line in enumerate(lines):
        index = line.find(marker)
        # Code is blanked to spaces of the same length, so offsets and line numbers stay those of the file.
        out.append(line if number in keep else (" " * index + line[index:] if index >= 0 else " " * len(line)))
    if swift:
        # /* ... */ blocks: copy their text over the blanked lines, keeping the line structure.
        chars = list("\n".join(out))
        for block in re.finditer(r"/\*.*?\*/", text, re.S):
            chars[block.start():block.end()] = list(block.group(0))
        return "".join(chars)
    return "\n".join(out)


def line_of(text: str, offset: int) -> int:
    return text.count("\n", 0, offset) + 1


def collect(root: str):
    """The files to scan, as paths relative to the root."""
    found = []
    for directory, names, files in os.walk(root):
        names[:] = sorted(n for n in names if (not n.startswith(".") or n in (".github", ".claude")) and n not in SKIP_DIRS)
        if os.path.relpath(directory, root).startswith(".claude"):
            names[:] = []  # only the top-level .claude/*.md; no worktrees/ or other subfolders
        for name in sorted(files):
            path = os.path.relpath(os.path.join(directory, name), root)
            parts = path.split(os.sep)
            if name == SELF:
                continue
            if parts[0] == ".claude":
                if len(parts) == 2 and name.endswith(".md"):
                    found.append(path)
                continue
            if parts[0] == ".github":
                if name.endswith((".yml", ".yaml")):
                    found.append(path)
                continue
            if path in ("CLAUDE.md", "README.md") or (parts[0] == "docs" and name.endswith(".md")):
                found.append(path)
            elif name.endswith((".swift", ".py")):
                found.append(path)
            elif parts[0] == "scripts" and len(parts) == 2 and name.endswith(".sh"):
                found.append(path)
    return found


def check(root: str):
    """The problems of the tree under root, as 'path:line: message' (empty when all references resolve)."""
    problems = []
    cache = {}

    def markdown(path: str):
        if path not in cache:
            with open(os.path.join(root, path), encoding="utf-8") as handle:
                cache[path] = Markdown(handle.read())
        return cache[path]

    def resolve(citing: str, target: str):
        """The file a cited name denotes (relative to the root), or None."""
        base = os.path.dirname(citing)
        candidates = [os.path.join(base, target), target, os.path.join("docs", target)]
        if "/" not in target:
            candidates.append(os.path.join("docs", "development", target))
        for candidate in candidates:
            candidate = os.path.normpath(candidate)
            if not candidate.startswith("..") and os.path.isfile(os.path.join(root, candidate)):
                return candidate
        return None

    for path in collect(root):
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            raw = handle.read()
        is_markdown = path.endswith(".md")
        text = comment_text(path, blank_fences(raw) if is_markdown else raw)

        def report(offset: int, message: str):
            problems.append(f"{path}:{line_of(text, offset)}: {message}")

        for match in DOC_PATH.finditer(text):
            if not os.path.isfile(os.path.join(root, "docs", "development", match.group(1))):
                report(match.start(), f"docs/development/{match.group(1)} does not exist")

        if is_markdown:
            prose = re.sub(r"`[^`\n]*`", lambda m: " " * len(m.group(0)), text)
            targets = [(m.start(1), m.group(1)) for m in LINK.finditer(prose)]
            targets += [(m.start(1), m.group(1)) for m in DEFINITION.finditer(prose)]
            for offset, target in targets:
                if not target or re.match(r"[A-Za-z][A-Za-z0-9+.-]*:", target) or target.startswith("//"):
                    continue
                file_part, _, anchor = target.partition("#")
                file_part = urllib.parse.unquote(file_part)
                if file_part:
                    destination = os.path.normpath(os.path.join(os.path.dirname(path), file_part))
                else:
                    destination = path
                full = os.path.join(root, destination)
                if destination.startswith("..") or not os.path.exists(full):
                    report(offset, f"link target {target!r} does not exist")
                elif anchor and destination.endswith(".md") and os.path.isfile(full):
                    if urllib.parse.unquote(anchor).lower() not in markdown(destination).anchors:
                        report(offset, f"link {target!r}: no heading with that anchor in {destination}")

        for pattern in (FILE_THEN_SECTION, SECTION_THEN_FILE):
            for match in pattern.finditer(text):
                cited = match.group("l") or match.group("p")
                destination = resolve(path, cited)
                name = re.sub(r"\s*\n[\s>/#]*", " ", match.group("q"))
                if destination is None:
                    report(match.start(), f'{cited}, "{name}": file not found')
                elif not markdown(destination).has_section(name):
                    report(match.start(), f'{cited}, "{name}": no such heading or bold lead in {destination}')
    return sorted(set(problems))


def self_test() -> None:
    files = {
        "CLAUDE.md": 'Read `docs/development/testing.md`, "Waiting in tests".\n',
        "docs/development/index.md": "# Index\n\n[testing](./testing.md#waiting-in-tests) and [top](#index).\n",
        "docs/development/testing.md": (
            "# Testing\n\n## Waiting in tests\n\n**Bold lead.** Text.\n\n"
            "## Same\n\n## Same\n\n## Gates (v1) & `code`\n\n```\n## Not a heading\n[x](./nope.md)\n```\n"
        ),
        "docs/development/other.md": "# Other\n",
        "Dokumentum/A.swift": '// See docs/development/testing.md, "Bold lead".\nlet path = "docs/development/nope.md"\n',
        "scripts/a.py": '# See "Waiting in tests" in docs/development/testing.md\n',
    }

    def run(extra: dict) -> list:
        with tempfile.TemporaryDirectory() as root:
            for path, content in {**files, **extra}.items():
                os.makedirs(os.path.join(root, os.path.dirname(path)), exist_ok=True)
                with open(os.path.join(root, path), "w", encoding="utf-8") as handle:
                    handle.write(content)
            return check(root)

    def one(extra: dict, expected: int, needle: str = "") -> None:
        problems = run(extra)
        assert len(problems) == expected and all(needle in p for p in problems), (extra, problems)

    one({}, 0)
    # 1. Paths under docs/development.
    one({"docs/development/p.md": "See `docs/development/missing.md`.\n"}, 1, "missing.md does not exist")
    one({"docs/development/p.md": "See `docs/development/other.md`; `docs/development/<file>.md`.\n"}, 0)
    one({"scripts/b.py": "# docs/development/gone.md\n"}, 1, "gone.md does not exist")
    # 2. Links and anchors.
    one({"docs/development/p.md": "[x](./nope.md)\n"}, 1, "does not exist")
    one({"docs/development/p.md": "[x](./other.md#nothing)\n"}, 1, "no heading with that anchor")
    one({"docs/development/p.md": "[x](./other.md#other) [y](./testing.md#same-1) [z](./testing.md#gates-v1--code)\n"}, 0)
    one({"docs/development/p.md": "[x](./testing.md#same-2)\n"}, 1, "no heading with that anchor")
    one({"docs/development/p.md": "[x](#absent)\n"}, 1, "no heading with that anchor")
    one({"docs/development/p.md": "[x](https://example.com/a.md#b) [m](mailto:a@b.c) `[c](./nope.md)`\n"}, 0)
    one({"docs/development/p.md": "[x](../../README.md)\n"}, 1, "does not exist")
    one({"docs/development/p.md": "[x]: ./nope.md\n"}, 1, "does not exist")
    # 3. File plus section.
    one({"docs/development/p.md": '[testing.md](./testing.md), "Waiting in tests".\n'}, 0)
    one({"docs/development/p.md": '[testing.md](./testing.md), "Waiting in time".\n'}, 1, "no such heading or bold lead")
    one({"docs/development/p.md": 'See testing.md, "Bold lead" for it.\n'}, 0)
    one({"docs/development/p.md": 'See `testing.md`, "Gates (v1) & code".\n'}, 0)
    one({"docs/development/p.md": 'See [x](./gone.md), "Anything".\n'}, 2)  # the link and the reference
    one({"docs/development/p.md": '"Waiting in tests" in [testing.md](./testing.md).\n'}, 0)
    one({"docs/development/p.md": '"Waiting in time" in [testing.md](./testing.md).\n'}, 1, "no such heading")
    # A quoted name split across a line break, with indentation and quote marks.
    one({"docs/development/p.md": 'See [testing.md](./testing.md), "Waiting\n  in tests".\n'}, 0)
    one({"docs/development/p.md": '> See [testing.md](./testing.md), "Waiting\n> in tests".\n'}, 0)
    one({"docs/development/p.md": '- see "Waiting in\n  tests" in [testing.md](./testing.md)\n'}, 0)
    one({"docs/development/p.md": 'See [testing.md](./testing.md), "Waiting\n  in time".\n'}, 1, "no such heading")
    one({"docs/development/p.md": 'See testing.md,\n"Waiting in tests".\n'}, 0)
    one({"Dokumentum/B.swift": '/// See docs/development/testing.md, "Waiting\n/// in tests".\n'}, 0)
    one({"Dokumentum/B.swift": '/// See docs/development/testing.md, "Waiting\n/// in time".\n'}, 1, "no such heading")
    one({"scripts/b.py": '# See testing.md, "Waiting\n# in tests".\n'}, 0)
    # The line break may fall between file and quote, or between the closing quote and `in`; the twins are broken.
    one({"docs/development/p.md": 'See testing.md,\n"Waiting in time".\n'}, 1, "no such heading")
    one({"docs/development/p.md": '"Waiting in tests"\nin testing.md\n'}, 0)
    one({"docs/development/p.md": '"Waiting in time"\nin testing.md\n'}, 1, "no such heading")
    one({"docs/development/p.md": '"Waiting in tests" in\ntesting.md\n'}, 0)
    one({"docs/development/p.md": '"Waiting in time" in\ntesting.md\n'}, 1, "no such heading")
    # Curly quotes are read like straight ones.
    one({"docs/development/p.md": 'testing.md, \u201cWaiting in tests\u201d and \u201cBold lead\u201d in testing.md\n'}, 0)
    one({"docs/development/p.md": 'testing.md, \u201cWaiting in time\u201d\n'}, 1, "no such heading")
    one({"docs/development/p.md": '\u201cWaiting in time\u201d in testing.md\n'}, 1, "no such heading")
    # `**` in a code span does not open a bold phrase; the real leads after it are found (and a wrong one is not).
    spans = {"docs/development/s.md": "Glob `docs/**` here.\n\n**Pre-commit hook** text.\n"}
    one({**spans, "docs/development/p.md": '[s.md](./s.md), "Pre-commit hook"\n'}, 0)
    one({**spans, "docs/development/p.md": '[s.md](./s.md), "Pre-commit hooks"\n'}, 1, "no such heading")
    # Any bold phrase counts, also in the middle of a line.
    one({"docs/development/s.md": "Text **Mid phrase** more.\n",
         "docs/development/p.md": 's.md, "Mid phrase"\n'}, 0)
    # A fence of four backticks is not closed by a line of three; text after it is read again.
    fence = "````\n```\n[x](./inside.md)\n```\n[y](./inside2.md)\n````\n[z](./after.md)\n"
    one({"docs/development/p.md": fence}, 1, "after.md")
    one({"docs/development/p.md": "~~~~\n~~~\n[x](./inside.md)\n~~~~\n[z](./after.md)\n"}, 1, "after.md")
    one({"docs/development/p.md": "```\n[x](./inside.md)\n``` text\n[y](./inside2.md)\n```\n"}, 0)
    # A `#` inside a heading stays; only a closing sequence after a space goes.
    sharp = {"docs/development/s.md": "## Using C#\n\n## Closed ##\n\n## Both # and ##\n"}
    one({**sharp, "docs/development/p.md": 's.md, "Using C#" s.md, "Closed" s.md, "Both # and"\n[a](./s.md#using-c)\n'}, 0)
    one({**sharp, "docs/development/p.md": 's.md, "Using C"\n'}, 1, "no such heading")
    # Comments of other files: YAML, shell, `.claude/*.md`, Swift blocks, Python docstrings.
    broken = 'See docs/development/testing.md, "Nothing here".'
    good = 'See docs/development/testing.md, "Waiting in tests".'
    one({".github/workflows/z.yml": f"name: Z\n# {good}\n"}, 0)
    one({".github/workflows/z.yml": f"name: Z\n# {broken}\n"}, 1, "z.yml:2")
    one({".github/actions/a/action.yml": f"# {broken}\n"}, 1, "action.yml:1")
    one({"scripts/z.sh": f"echo hi # {good}\n"}, 0)
    one({"scripts/z.sh": f"echo hi\n# {broken}\n"}, 1, "z.sh:2")
    one({".claude/notes.md": f"{good}\n"}, 0)
    one({".claude/notes.md": f"{broken}\n"}, 1, "notes.md:1")
    one({"Dokumentum/C.swift": f"/*\n {good}\n*/\nlet a = 1\n"}, 0)
    one({"Dokumentum/C.swift": f"/*\n {broken}\n*/\nlet a = 1\n"}, 1, "C.swift:2")
    one({"Dokumentum/C.swift": f'let a = "{broken}"\n'}, 0)
    one({"scripts/c.py": f'"""Module.\n\n{good}\n"""\n'}, 0)
    one({"scripts/c.py": f'"""Module.\n\n{broken}\n"""\n'}, 1, "c.py:3")
    one({"scripts/c.py": f'def f():\n    """{broken}"""\n'}, 1, "c.py:2")
    # Code before a block comment must not shift line numbers or hide a later `//` reference.
    code = "let a = 1\nlet b = 2\nlet c = 3\n"
    one({"Dokumentum/D.swift": code + f"/* a block */\n// filler\n// filler\n// {broken}\n"}, 1, "D.swift:7")
    one({"Dokumentum/D.swift": code + f"/*\n {broken}\n*/\nlet d = 4\n"}, 1, "D.swift:5")
    one({"Dokumentum/D.swift": code + f"/*\n {good}\n*/\n// {good}\n"}, 0)
    # Only .claude/*.md and the YAML of .github are read, not deeper folders or code files there.
    one({".claude/worktrees/x/n.md": f"{broken}\n", ".claude/z.swift": f"// {broken}\n",
         ".github/z.py": f"# {broken}\n"}, 0)
    # Ordinary string literals, also split ones, are not read; nor are other YAML values.
    one({"scripts/c.py": f'x = ("testing.md, "\n     "\"Nothing here\"")\ny = "{broken}"\n'}, 0)
    one({".github/workflows/z.yml": f"run: echo '{broken}'\n"}, 0)
    # A bold lead with a tag, and a name with code ticks.
    one({"docs/development/q.md": "**Concurrent saves (I6).** Text.\n\n**Copies of `id`** Text.\n",
         "docs/development/p.md": 'q.md, "Concurrent saves", q.md, "Concurrent saves (I6)", q.md, "Copies of `id`".\n'}, 0)
    # Excluded forms are not checked; a reference wholly inside a code span is still read.
    one({"docs/development/p.md": 'See testing.md, M1: "nonsense" and the "Gates" of it.\n'}, 0)
    one({"docs/development/p.md": 'Code: `testing.md, "nonsense"`\n\n```\ntesting.md, "nonsense"\n```\n'}, 1, "nonsense")
    print("self-test passed")


def main() -> int:
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    problems = check(root)
    for problem in problems:
        print(f"error: {problem}")
    if not problems:
        print("doc references are fine")
    return 1 if problems else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        self_test()
        sys.exit(0)
    sys.exit(main())
