#!/usr/bin/env python3
"""Checks what the public repository must carry and must not carry (pklnx/dokumentum-legacy#472, parts 1 and 2; docs/development/checks.md).

L1  `LICENSE` is the PolyForm Strict License 1.0.0 exactly as pklnx/design-system has it: the pinned size and sha256.
    It is copied, never retyped:
        gh api repos/pklnx/design-system/contents/LICENSE --jq .content | base64 -d > LICENSE
L2  `NOTICE` names the licence "in the file LICENSE", `BRAND-ASSETS.md`, the short summary with its three points,
    where to ask for other uses and a copyright line of 2026, and does not mention the MIT licence (there never was
    one).
L3  `BRAND-ASSETS.md` has a non-empty `## Files` list of backticked paths that exist (a folder when the path ends
    with `/`). A listed path is relative and has no `..` segment; a listed folder is an `*.icon/`, `*.appiconset/` or
    `*.imageset/` folder or lies inside `docs/brand/`. Every tracked file in an `*.icon/` or `*.appiconset/` folder,
    and every tracked image file (IMAGE_SUFFIXES, in any case), lies under a listed path, unless it lies in a test
    folder (a folder whose name ends in `Tests`) or is on NON_BRAND_IMAGES.
L4  `README.md` has a `## License` section that names the licence, links `LICENSE`, `NOTICE` and `BRAND-ASSETS.md`,
    and holds the three points and "open an issue".
T1  No tracked text file holds a path of the build machine, a model name, a personal e-mail address or an App Store
    Connect account URL (its host with `/teams/` or `/apps/<digits>`, which carries the team's or the app's ID; the
    rules at `line_kinds`, also on each line with JSON-escaped slashes, percent-encoding, soft hyphens and other
    invisible or hyphen-like characters undone); a file with a NUL byte in its first 8 KB is skipped and named. Each hit is
    `path:line: kind`. A tracked symlink is not followed: its link text is scanned (`path: kind in the link target`).
    Every tracked path is scanned too (`path: kind in the file name`).
T2  No handover is tracked: no tracked path has a segment containing "handover" in any case, `.claude/HANDOVER.md`
    included; the handover lives on the build machine (process.md, section 7).
T3  `--text <label>` applies T1's rules to the text on stdin, each hit as `<label>:<line>: <kind>`; exit 1 on a hit,
    and exit 1 on empty input (no byte at all), so a failed fetch in front of the pipe never reads as clean.

Tracked files are those `git ls-files` lists. No network. The forbidden forms are built from fragments in this file,
so the scan never finds itself.

    python3 scripts/check-public-tree.py            # from anywhere in the repository
    python3 scripts/check-public-tree.py --self-test
    python3 scripts/check-public-tree.py --text <label> < text
"""
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.parse
from pathlib import Path

LICENSE = "LICENSE"
LICENSE_SIZE = 3593
LICENSE_SHA256 = "e2361f52ad5be22b937a6e983c824a534c5cffa454b6c34af2f8ce0c2cdf7c1a"
LICENSE_NAME = "PolyForm Strict License 1.0.0"

NOTICE = "NOTICE"
BRAND_ASSETS = "BRAND-ASSETS.md"
README = "README.md"

# The summary of LICENSE that NOTICE and README.md carry, word for word as in pklnx/design-system.
SUMMARY_POINTS = [
    "Use for noncommercial purposes only.",
    "No changes to the software and no new works based on it.",
    "No redistribution of the software.",
]
NOTICE_PHRASES = [
    LICENSE_NAME,
    "in the file LICENSE",
    BRAND_ASSETS,
    "In short (LICENSE is the binding text)",
    *SUMMARY_POINTS,
    "open an issue: https://github.com/pklnx/dokumentum/issues",
]
NOTICE_COPYRIGHT = re.compile(r"^Copyright \(c\) 2026 \S", re.M)
# Case-sensitive: "SUBMIT" or "admit" are not the licence.
NOTICE_MIT = re.compile(r"\bMIT\b")

IMAGE_SUFFIXES = {".svg", ".png", ".jpg", ".jpeg", ".pdf", ".icns", ".heic", ".gif", ".webp", ".tif", ".tiff", ".ico",
                  ".avif", ".bmp"}
ICON_FOLDER_SUFFIXES = (".icon", ".appiconset")
# A listed folder is one of these, or lies inside BRAND_FOLDER: a broad item (`docs/`, `Dokumentum/`) would take
# code or docs out of the licence.
LISTED_FOLDER_SUFFIXES = (".icon/", ".appiconset/", ".imageset/")
BRAND_FOLDER = "docs/brand/"
# Tracked image files outside the brand paths and the test folders that are not brand assets, each with its reason.
NON_BRAND_IMAGES = []

FILES_HEADING = re.compile(r"^##[ \t]+Files[ \t]*$", re.M)
HEADING = re.compile(r"^#{1,6}[ \t]", re.M)
LIST_ITEM_PATH = re.compile(r"^[ \t]*[-*][ \t]+`([^`\n]+)`", re.M)
LICENSE_HEADING = re.compile(r"^##[ \t]+License[ \t]*$", re.M)
SECTION_END = re.compile(r"^#{1,2}[ \t]", re.M)


def flat(text):
    """The text with every run of whitespace made one space, so a wrapped line still matches."""
    return " ".join(text.split())


def tracked_files(root):
    output = subprocess.run(["git", "-C", str(root), "ls-files", "-z"], check=True, capture_output=True).stdout
    return [name for name in output.decode("utf-8").split("\0") if name]


def check_license(root):
    """L1."""
    path = root / LICENSE
    if not path.is_file():
        return [f"{LICENSE} is missing; copy it from pklnx/design-system (see this script's header)"]
    data = path.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    if len(data) != LICENSE_SIZE or digest != LICENSE_SHA256:
        return [f"{LICENSE}: {len(data)} bytes with sha256 {digest}, expected {LICENSE_SIZE} bytes with sha256 "
                f"{LICENSE_SHA256}; copy it from pklnx/design-system, never retype it"]
    return []


def check_notice(root):
    """L2."""
    path = root / NOTICE
    if not path.is_file():
        return [f"{NOTICE} is missing"]
    text = path.read_text(encoding="utf-8")
    flat_text = flat(text)
    problems = [f"{NOTICE} does not contain \"{phrase}\"" for phrase in NOTICE_PHRASES if phrase not in flat_text]
    if not NOTICE_COPYRIGHT.search(text):
        problems.append(f"{NOTICE} has no line starting \"Copyright (c) 2026 \"")
    for match in NOTICE_MIT.finditer(text):
        line = text.count("\n", 0, match.start()) + 1
        problems.append(f"{NOTICE}:{line}: mentions MIT; this repository was never under the MIT licence")
    return problems


def listed_paths(text):
    """The backticked paths of the list items under `## Files`, or None when there is no such section."""
    heading = FILES_HEADING.search(text)
    if not heading:
        return None
    rest = text[heading.end():]
    following = HEADING.search(rest)
    section = rest[:following.start()] if following else rest
    return LIST_ITEM_PATH.findall(section)


def under(name, paths):
    return any(name.startswith(path) if path.endswith("/") else name == path for path in paths)


def is_in_test_folder(name):
    return any(segment.endswith("Tests") for segment in name.split("/")[:-1])


def check_brand_assets(root, files, non_brand=None):
    """L3."""
    non_brand = NON_BRAND_IMAGES if non_brand is None else non_brand
    path = root / BRAND_ASSETS
    if not path.is_file():
        return [f"{BRAND_ASSETS} is missing"]
    paths = listed_paths(path.read_text(encoding="utf-8"))
    if paths is None:
        return [f"{BRAND_ASSETS} has no \"## Files\" section"]
    if not paths:
        return [f"{BRAND_ASSETS}: the \"## Files\" list is empty"]
    problems = []
    for listed in paths:
        if listed.startswith("/") or "\\" in listed or ".." in listed.split("/"):
            problems.append(f"{BRAND_ASSETS}: listed path is not a plain relative path: {listed}")
            continue
        if listed.endswith("/") and not (listed.endswith(LISTED_FOLDER_SUFFIXES)
                                         or (listed.startswith(BRAND_FOLDER) and listed != BRAND_FOLDER)):
            problems.append(f"{BRAND_ASSETS}: listed folder is too broad (an icon or image set folder, or a folder "
                            f"inside {BRAND_FOLDER}, is allowed): {listed}")
            continue
        target = root / listed
        exists = target.is_dir() if listed.endswith("/") else target.is_file()
        if not exists:
            kind = "folder" if listed.endswith("/") else "file"
            problems.append(f"{BRAND_ASSETS}: listed path does not exist (as a {kind}): {listed}")
    for name in files:
        in_icon = any(segment.endswith(ICON_FOLDER_SUFFIXES) for segment in name.split("/")[:-1])
        is_image = Path(name).suffix.lower() in IMAGE_SUFFIXES
        if not in_icon and not is_image:
            continue
        if under(name, paths):
            continue
        if not in_icon and (is_in_test_folder(name) or name in non_brand):
            continue
        problems.append(f"{name} is not under a listed path of {BRAND_ASSETS}")
    return problems


def check_readme(root):
    """L4."""
    path = root / README
    if not path.is_file():
        return [f"{README} is missing"]
    text = path.read_text(encoding="utf-8")
    heading = LICENSE_HEADING.search(text)
    if not heading:
        return [f"{README} has no License section (\"## License\")"]
    rest = text[heading.end():]
    following = SECTION_END.search(rest)
    section = flat(rest[:following.start()] if following else rest)
    required = [LICENSE_NAME, "](LICENSE)", "](NOTICE)", f"]({BRAND_ASSETS})", *SUMMARY_POINTS, "open an issue"]
    return [f"{README}, \"License\": does not contain \"{phrase}\"" for phrase in required if phrase not in section]


# T1 and T3 -------------------------------------------------------------------------------------------------------
# Built from fragments, so this file never matches its own rules.

KIND_PATH = "path of the build machine"
KIND_MODEL = "model name"
KIND_ADDRESS = "personal e-mail address"
KIND_ASC = "App Store Connect account URL"

HOME_ROOT = "/" + "Us" + "ers/"
# The home root (in any case: the file system ignores case) followed by a user segment; `x`, `Shared` and a placeholder
# (`<name>`) are allowed, and so is the bare root (no segment) inside a line. Whatever stands before the root (a word,
# a volume name, the data-volume firmlink, a file name), except GitHub's users URL: the root in lower case right after a
# URL host, `https://github.com/users/…`. The root in any other case after a host (`smb://name.local`, an https host)
# is a hit. A bare root at the end of a line is a path wrapped after the root: a hit.
HOME_PATH = re.compile(re.escape(HOME_ROOT) + r"([^/\s\"'`)\],;]*)", re.I)
HOME_ALLOWED = {"", "x", "shared"}
# The host of a URL (`//name.tld`, a top-level domain of letters, an optional port) right before the root; it exempts
# only the lower-case root (`home_hit`).
HOST_BEFORE = re.compile(r"//(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}(?::[0-9]+)?$")
MACHINE_PATHS = [
    # The home path in the project-slug form some tools write: home root and user name joined by dashes.
    re.compile(r"(?<![A-Za-z0-9])-" + "Us" + r"ers-[A-Za-z0-9]", re.I),
    # The per-user temporary roots, and a scratch root with or without the private root in front (`/tmp` is a link).
    re.compile(r"/" + "priv" + r"ate/tmp/|/" + "priv" + r"ate/var/fol" + r"ders/|(?<![A-Za-z])/var/fol" + r"ders/",
               re.I),
    re.compile(r"/tmp/" + "cla" + r"ude-", re.I),
]
MODEL_WORDS = ["op" + "us", "son" + "net", "hai" + "ku", "fa" + "ble", "co" + "dex"]
MODEL_PREFIXES = ["g" + "pt", "g" + "lm"]
_WORDS = "|".join(MODEL_WORDS)
_CAPITALIZED = "|".join(word.capitalize() for word in MODEL_WORDS)
_PREFIXES_CAMEL = "|".join(form for prefix in MODEL_PREFIXES for form in (prefix.upper(), prefix.capitalize()))
# A prefix counts with a digit or a dash after it, or a space and a digit.
_PREFIX_END = r"(?=[0-9-]|[ \t][0-9])"
MODEL_NAMES = [
    # Bounded by letters, not by `\b`, so `_`, a dash or a digit next to the word does not hide it.
    re.compile(r"(?<![a-z])(?:" + _WORDS + r")(?![a-z])", re.I),
    re.compile(r"(?<![a-z])(?:" + "|".join(MODEL_PREFIXES) + r")" + _PREFIX_END, re.I),
    # Camel case: a capitalized word after a lower-case letter, or a word before an upper-case letter.
    re.compile(r"(?<=[a-z])(?:" + _CAPITALIZED + r")(?![a-z])"),
    re.compile(r"(?<![A-Za-z])(?:" + _WORDS + "|" + _CAPITALIZED + r")(?=[A-Z])"),
    re.compile(r"(?<=[a-z])(?:" + _PREFIXES_CAMEL + r")" + _PREFIX_END),
]
# App Store Connect's host followed by a team or an app path: such a URL always carries the team's UUID or the app's
# Apple ID. The host alone, the product's name in words and the reserved `.example` form are no hit.
ASC_ACCOUNT_URL = re.compile(r"(?<![A-Za-z0-9.-])" + "app" + "store" + r"connect\.apple\.com/(?:teams/|apps/[0-9])",
                             re.I)
# `\w` is Unicode: an internationalised domain or local part is an address too.
ADDRESS = re.compile(r"(?<![\w.%+-])([\w.%+-]+)@([\w-]+(?:\.[\w-]+)+)")
# Last labels that are file extensions, not top-level domains (`AppIcon60x60@2x.png`, `Package@swift-6.4.swift`).
# Not `md`: it is a country's domain.
FILE_EXTENSIONS = {"png", "jpg", "jpeg", "pdf", "svg", "swift", "json", "txt", "plist", "heic", "gif", "webp"}
# Undone before the rules run again on a line: invisible characters (a soft hyphen splitting a word) and hyphen-like
# characters (a non-breaking hyphen) and the no-break space.
INVISIBLE = dict.fromkeys(map(ord, "\u00ad\u200b\u200c\u200d\u2060\ufeff"))
HYPHEN_LIKE = {ord(character): "-" for character in "\u2010\u2011\u2012\u2013\u2014\u2212"}
SPACE_LIKE = {ord(character): " " for character in "\u00a0\u202f\u2007"}
RESERVED_DOMAINS = {"example", "example.com", "example.org", "example.net", "localhost"}
RESERVED_SUFFIXES = (".example", ".invalid", ".test", ".localhost")
ALLOWED_ADDRESSES = {"noreply@" + "anthropic.com"}  # the commit trailer, process.md section 1
ALLOWED_ADDRESS_SUFFIXES = ("@users.noreply.github.com",)


def is_personal_address(local, domain):
    domain = domain.lower()
    last = domain.rsplit(".", 1)[-1]
    # A top-level domain has two letters or more (`a@b.c` in a test is none), in any script, or is punycode.
    if not last.startswith("xn--") and (len(last) < 2 or not last.isalpha() or last in FILE_EXTENSIONS):
        return False
    if domain in RESERVED_DOMAINS or domain.endswith(RESERVED_SUFFIXES):
        return False
    address = f"{local}@{domain}"
    return address not in ALLOWED_ADDRESSES and not address.endswith(ALLOWED_ADDRESS_SUFFIXES)


def line_forms(line):
    """The line as written, and with invisible and hyphen-like characters, JSON-escaped slashes and percent-encoding
    undone, so an escaped or split form meets the same rules."""
    plain = line.translate(INVISIBLE).translate(HYPHEN_LIKE).translate(SPACE_LIKE)
    decoded = urllib.parse.unquote(plain.replace("\\/", "/"))
    return list(dict.fromkeys([line, plain, decoded]))


def home_hit(match, line):
    if match.group(0).startswith(HOME_ROOT.lower()) and HOST_BEFORE.search(line[:match.start()]):
        return False
    segment = match.group(1)
    if segment == "":
        return not line[match.end():].strip()
    return segment.lower() not in HOME_ALLOWED and not segment.startswith("<")


def line_kinds(line):
    """T1's rules on one line: the kinds it hits, in a fixed order, each once. Shared by the tree scan, the file names,
    the link targets and --text."""
    forms = line_forms(line)
    kinds = []
    if any(any(home_hit(match, form) for match in HOME_PATH.finditer(form))
           or any(pattern.search(form) for pattern in MACHINE_PATHS) for form in forms):
        kinds.append(KIND_PATH)
    if any(pattern.search(form) for form in forms for pattern in MODEL_NAMES):
        kinds.append(KIND_MODEL)
    if any(is_personal_address(match.group(1), match.group(2)) for form in forms for match in ADDRESS.finditer(form)):
        kinds.append(KIND_ADDRESS)
    if any(ASC_ACCOUNT_URL.search(form) for form in forms):
        kinds.append(KIND_ASC)
    return kinds


def scan_text(label, text):
    """T1 and T3: one `label:line: kind` per hit."""
    return [f"{label}:{number}: {kind}"
            for number, line in enumerate(text.splitlines(), start=1) for kind in line_kinds(line)]


def scan_tree(root, files):
    """T1: the hits and the skipped binary files. A symlink is not followed: its link text is scanned. Every path is
    scanned as a name too."""
    hits, skipped = [], []
    for name in files:
        hits += [f"{name}: {kind} in the file name" for kind in line_kinds(name)]
        path = root / name
        if path.is_symlink():
            hits += [f"{name}: {kind} in the link target" for kind in line_kinds(os.readlink(path))]
            continue
        if not path.is_file():
            continue
        data = path.read_bytes()
        if b"\0" in data[:8192]:
            skipped.append(name)
            continue
        hits += scan_text(name, data.decode("utf-8", errors="replace"))
    return hits, skipped


HANDOVER = ".claude/HANDOVER.md"


def check_handover(files):
    """T2: the known path and any other path with a segment that names a handover, in any case."""
    return [f"{name} is tracked: the handover lives outside the repository (process.md, section 7)"
            for name in files if name == HANDOVER or any("handover" in part.lower() for part in name.split("/"))]


def check(root, skipped=None):
    files = tracked_files(root)
    hits, binary = scan_tree(root, files)
    if skipped is not None:
        skipped += binary
    return (check_license(root) + check_notice(root) + check_brand_assets(root, files) + check_readme(root) + hits
            + check_handover(files))


# Self-test ------------------------------------------------------------------------------------------------------

GOOD_NOTICE = """Example

Copyright (c) 2026 Someone

Example is licensed under the PolyForm Strict License 1.0.0, in the file
LICENSE, with these exceptions:
- the brand assets listed in BRAND-ASSETS.md (all rights reserved);
- third-party parts.

In short (LICENSE is the binding text):
- Use for noncommercial purposes only.
- No changes to the software and no new works based on it.
- No redistribution of the software.
For other uses, open an issue: https://github.com/pklnx/dokumentum/issues
"""

GOOD_BRAND_ASSETS = """# Brand assets

Not under [LICENSE](LICENSE).

## Files

- `App/AppIcon.icon/`: the app icon
- `docs/brand/mark.svg`: the mark

## Afterwards

- `docs/other.svg`: not part of the list
"""

GOOD_README = """# Example

Text.

## License

The [PolyForm Strict License 1.0.0](LICENSE); see [NOTICE](NOTICE). In short (`LICENSE` is the binding text):

- Use for noncommercial purposes only.
- No changes to the software and no new works based on it.
- No redistribution of the
  software.

For other uses, [open an issue](https://github.com/pklnx/dokumentum/issues).

Brand assets: see [BRAND-ASSETS.md](BRAND-ASSETS.md).
"""


def self_test():
    repository = Path(__file__).resolve().parent.parent
    license_bytes = (repository / LICENSE).read_bytes()

    def good_tree(root):
        (root / LICENSE).write_bytes(license_bytes)
        files = {
            NOTICE: GOOD_NOTICE,
            BRAND_ASSETS: GOOD_BRAND_ASSETS,
            README: GOOD_README,
            "App/AppIcon.icon/icon.json": "{}\n",
            "App/AppIcon.icon/Assets/layer.svg": "<svg/>\n",
            "docs/brand/mark.svg": "<svg/>\n",
            "docs/brand/README.md": "# Brand\n",
            "Packages/Core/Tests/CoreTests/Golden/document.pdf": "%PDF-1.4\n",
            "App/Main.swift": "// code\n",
        }
        for name, text in files.items():
            write(root, name, text)

    def write(root, name, text):
        target = root / name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")

    def edit(name, old, new):
        def apply(root):
            path = root / name
            text = path.read_text(encoding="utf-8")
            assert old in text, f"fixture {name} does not contain {old!r}"
            path.write_text(text.replace(old, new, 1), encoding="utf-8")
        return apply

    def add(name, text="<svg/>\n"):
        return lambda root: write(root, name, text)

    def link(name, target):
        def apply(root):
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            os.symlink(target, path)
        return apply

    def remove(name):
        def apply(root):
            target = root / name
            shutil.rmtree(target) if target.is_dir() else target.unlink()
        return apply

    def append_bytes(name, data):
        def apply(root):
            with open(root / name, "ab") as handle:
                handle.write(data)
        return apply

    def untracked(name):
        """Writes the file after `git add`, so it exists but is not tracked."""
        return ("untracked", name)

    item_icon = "- `App/AppIcon.icon/`: the app icon\n"
    item_mark = "- `docs/brand/mark.svg`: the mark\n"
    cases = [
        ("the good tree", None, None),
        # L1
        ("LICENSE with a space appended", append_bytes(LICENSE, b" "),
         "LICENSE: 3594 bytes with sha256"),
        ("LICENSE with one letter changed", edit(LICENSE, "noncommercial", "noncommerical"), f"expected {LICENSE_SIZE}"),
        ("no LICENSE", remove(LICENSE), "LICENSE is missing"),
        # L2
        ("no NOTICE", remove(NOTICE), "NOTICE is missing"),
        ("NOTICE without the brand-assets line",
         edit(NOTICE, "- the brand assets listed in BRAND-ASSETS.md (all rights reserved);\n", ""),
         "NOTICE does not contain \"BRAND-ASSETS.md\""),
        ("NOTICE naming another licence file", edit(NOTICE, "in the file\nLICENSE", "in the file\nCOPYING"),
         "does not contain \"in the file LICENSE\""),
        ("NOTICE without the licence name", edit(NOTICE, "PolyForm Strict License 1.0.0", "a licence"),
         "does not contain \"PolyForm Strict License 1.0.0\""),
        ("NOTICE without the binding-text line", edit(NOTICE, "In short (LICENSE is the binding text):", "In short:"),
         "does not contain \"In short (LICENSE is the binding text)\""),
        ("NOTICE without the first point", edit(NOTICE, "- Use for noncommercial purposes only.\n", ""),
         "does not contain \"Use for noncommercial purposes only.\""),
        ("NOTICE without the second point", edit(NOTICE, "No changes to the software", "Changes to the software"),
         "does not contain \"No changes to the software and no new works based on it.\""),
        ("NOTICE without the third point", edit(NOTICE, "- No redistribution of the software.\n", ""),
         "does not contain \"No redistribution of the software.\""),
        ("NOTICE without the issues link", edit(NOTICE, "pklnx/dokumentum/issues", "pklnx/other/issues"),
         "does not contain \"open an issue: https://github.com/pklnx/dokumentum/issues\""),
        ("NOTICE with a copyright of 2025", edit(NOTICE, "Copyright (c) 2026", "Copyright (c) 2025"),
         "no line starting \"Copyright (c) 2026 \""),
        ("NOTICE without a holder", edit(NOTICE, "Copyright (c) 2026 Someone", "Copyright (c) 2026 "),
         "no line starting \"Copyright (c) 2026 \""),
        ("NOTICE with MIT License", edit(NOTICE, "Example\n\n", "Example\n\nFormerly under the MIT License.\n"),
         "NOTICE:3: mentions MIT"),
        ("NOTICE with SUBMIT in capitals", edit(NOTICE, "Example\n\n", "Example\n\nSUBMIT ISSUES, ADMIT IT.\n"), None),
        ("NOTICE with the German word mit", edit(NOTICE, "Example\n\n", "Example\n\nmit Ausnahmen, Mitte.\n"), None),
        ("NOTICE with a wrapped point", edit(NOTICE, "No changes to the software and", "No changes to the\nsoftware and"),
         None),
        # L3
        ("BRAND-ASSETS.md without the icon item", edit(BRAND_ASSETS, item_icon, ""),
         "App/AppIcon.icon/icon.json is not under a listed path"),
        ("BRAND-ASSETS.md without the icon item, the layer", edit(BRAND_ASSETS, item_icon, ""),
         "App/AppIcon.icon/Assets/layer.svg is not under a listed path"),
        ("a listed file that does not exist", edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/brand/missing.svg`: x\n"),
         "listed path does not exist (as a file): docs/brand/missing.svg"),
        ("a listed folder that does not exist", edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/brand/gone/`: x\n"),
         "listed path does not exist (as a folder): docs/brand/gone/"),
        ("a folder listed without its slash", edit(BRAND_ASSETS, "`App/AppIcon.icon/`", "`App/AppIcon.icon`"),
         "listed path does not exist (as a file): App/AppIcon.icon"),
        ("an unlisted screenshot", add("docs/screenshot.png", "png\n"), "docs/screenshot.png is not under a listed path"),
        ("an unlisted icns", add("App/AppIcon.icns", "icns\n"), "App/AppIcon.icns is not under a listed path"),
        ("an unlisted image in capitals", add("docs/Photo.JPEG", "jpeg\n"), "docs/Photo.JPEG is not under a listed path"),
        ("an unlisted heic", add("docs/photo.heic", "heic\n"), "docs/photo.heic is not under a listed path"),
        ("an unlisted pdf outside the tests", add("docs/manual.pdf", "%PDF\n"), "docs/manual.pdf is not under a listed path"),
        ("an unlisted svg next to a listed one", add("docs/brand/mark-2.svg"), "docs/brand/mark-2.svg is not under"),
        ("an image whose name starts with a listed file", add("docs/brand/mark.svg.png", "png\n"),
         "docs/brand/mark.svg.png is not under a listed path"),
        ("an image in a folder whose name starts with a listed folder", add("App/AppIcon.icon-old/layer.svg"),
         "App/AppIcon.icon-old/layer.svg is not under a listed path"),
        ("an svg listed only after the Files section", add("docs/other.svg"), "docs/other.svg is not under a listed path"),
        ("an appiconset file that is not an image",
         add("App/Assets.xcassets/AppIcon.appiconset/Contents.json", "{}\n"),
         "App/Assets.xcassets/AppIcon.appiconset/Contents.json is not under a listed path"),
        ("an icon folder inside a test folder", add("AppTests/Fixture.icon/icon.json", "{}\n"),
         "AppTests/Fixture.icon/icon.json is not under a listed path"),
        ("an image in a test folder", add("AppTests/fixture.png", "png\n"), None),
        ("a file name that ends in Tests is no test folder", add("docs/SnapshotTests.png", "png\n"),
         "docs/SnapshotTests.png is not under a listed path"),
        ("an untracked image", untracked("docs/scratch.png"), None),
        *[(f"an unlisted {suffix}", add(f"docs/picture.{suffix}", "x\n"), f"docs/picture.{suffix} is not under a listed")
          for suffix in ("gif", "webp", "tif", "tiff", "ico", "avif", "bmp", "GIF")],
        ("a whole docs folder listed", edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/`: everything\n"),
         "listed folder is too broad (an icon or image set folder, or a folder inside docs/brand/, is allowed): docs/"),
        ("the brand folder listed as a whole", edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/brand/`: all\n"),
         "listed folder is too broad"),
        ("a code folder listed", edit(BRAND_ASSETS, item_mark, item_mark + "- `App/`: the app\n"),
         "listed folder is too broad"),
        ("a folder inside the brand folder", (lambda root: (add("docs/brand/set/a.svg")(root),
                                                             edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/brand/set/`: a set\n")(root))),
         None),
        ("an image set folder", (lambda root: (add("App/Assets.xcassets/Logo.imageset/logo.svg")(root),
                                               edit(BRAND_ASSETS, item_mark,
                                                    item_mark + "- `App/Assets.xcassets/Logo.imageset/`: x\n")(root))),
         None),
        ("a listed path with ..", edit(BRAND_ASSETS, item_mark, item_mark + "- `docs/brand/../brand/mark.svg`: x\n"),
         "listed path is not a plain relative path: docs/brand/../brand/mark.svg"),
        ("an absolute listed path", edit(BRAND_ASSETS, item_mark, item_mark + "- `/etc/hosts`: x\n"),
         "listed path is not a plain relative path: /etc/hosts"),
        # T1 in the tree and T2
        ("a tracked file with a machine path", add("docs/notes.md", "a\n" + "/priv" + "ate/tmp/x\n"),
         "docs/notes.md:2: path of the build machine"),
        ("a tracked file with a model name", add("CLAUDE.md", "Uses " + "son" + "net.\n"), "CLAUDE.md:1: model name"),
        ("a tracked file with an address", add("README2.md", "jane" + "@" + "acme-mail.de\n"),
         "README2.md:1: personal e-mail address"),
        ("an untracked file with a machine path", untracked("docs/scratch.md"), None),
        ("a binary file is skipped", add("docs/blob.bin", "\0" + "/priv" + "ate/tmp/x\n"), None),
        ("a tracked handover", add(".claude/HANDOVER.md", "# Handover\n"),
         ".claude/HANDOVER.md is tracked: the handover lives outside the repository (process.md, section 7)"),
        ("a handover under another name", add("docs/session-handover.md", "# State\n"),
         "docs/session-handover.md is tracked: the handover lives outside the repository"),
        ("a handover in lower case", add(".claude/handover.md", "# State\n"),
         ".claude/handover.md is tracked: the handover lives outside the repository"),
        ("a handover folder", add("notes/Handover/state.md", "# State\n"),
         "notes/Handover/state.md is tracked: the handover lives outside the repository"),
        ("a symlink to a machine path", link("docs/link", "/priv" + "ate/tmp/" + "cla" + "ude-1234/x"),
         "docs/link: path of the build machine in the link target"),
        ("a symlink to a home path", link("docs/home", HOME_ROOT + "someone/Work"),
         "docs/home: path of the build machine in the link target"),
        ("a symlink inside the tree", link("docs/brand/alias.md", "README.md"), None),
        ("a folder named in the slug form", add("notes/-" + "Us" + "ers-someone-Work/a.md", "a\n"),
         "notes/-" + "Us" + "ers-someone-Work/a.md: path of the build machine in the file name"),
        ("a file named after a model", add("docs/" + "son" + "net-notes.md", "a\n"),
         "docs/" + "son" + "net-notes.md: model name in the file name"),
        ("a file named with an address", add("notes/jane" + "@" + "acme-mail.de/a.md", "a\n"),
         "personal e-mail address in the file name"),
        ("an empty Files list", edit(BRAND_ASSETS, item_icon + item_mark, "Nothing.\n"), "the \"## Files\" list is empty"),
        ("no Files section", edit(BRAND_ASSETS, "## Files\n", "## Paths\n"), "has no \"## Files\" section"),
        ("no BRAND-ASSETS.md", remove(BRAND_ASSETS), "BRAND-ASSETS.md is missing"),
        # L4
        ("README.md without the License section",
         edit(README, GOOD_README[GOOD_README.index("## License"):], ""),
         "README.md has no License section"),
        ("README.md with the section under another name", edit(README, "## License", "## Licence"),
         "README.md has no License section"),
        ("README.md without the NOTICE link", edit(README, "[NOTICE](NOTICE)", "NOTICE"), "does not contain \"](NOTICE)\""),
        ("README.md without the LICENSE link", edit(README, "1.0.0](LICENSE)", "1.0.0]"), "does not contain \"](LICENSE)\""),
        ("README.md without the BRAND-ASSETS.md link", edit(README, "(BRAND-ASSETS.md)", ""),
         "does not contain \"](BRAND-ASSETS.md)\""),
        ("README.md without the licence name", edit(README, "PolyForm Strict License 1.0.0", "Licence"),
         "does not contain \"PolyForm Strict License 1.0.0\""),
        ("README.md without the second point", edit(README, "- No changes to the software and no new works based on it.\n", ""),
         "does not contain \"No changes to the software and no new works based on it.\""),
        ("README.md without open an issue", edit(README, "[open an issue]", "[ask]"), "does not contain \"open an issue\""),
        ("README.md with the points only after the section",
         edit(README, "## License\n", "## License\n\nSee below.\n\n## Other\n"), "does not contain \"Use for noncommercial"),
        ("README.md with a subsection inside License", edit(README, "For other uses", "### Other uses\n\nFor other uses"),
         None),
        ("no README.md", remove(README), "README.md is missing"),
    ]

    failures = []
    with tempfile.TemporaryDirectory(prefix="check-public-tree-") as scratch:
        for index, (description, mutation, expected) in enumerate(cases):
            root = Path(scratch) / f"case-{index}"
            root.mkdir()
            good_tree(root)
            late = None
            if isinstance(mutation, tuple) and mutation[0] == "untracked":
                late = mutation[1]
            elif mutation is not None:
                mutation(root)
            subprocess.run(["git", "-C", str(root), "init", "-q"], check=True)
            subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
            if late:
                write(root, late, "late " + "/priv" + "ate/tmp/x\n")
            problems = check(root)
            if expected is None:
                if problems:
                    failures.append(f"{description}: expected no problem, got {problems}")
            elif not any(expected in problem for problem in problems):
                failures.append(f"{description}: expected a problem containing {expected!r}, got {problems}")
        # T1: a binary file is skipped and named.
        root = Path(scratch) / "binary"
        root.mkdir()
        good_tree(root)
        add("docs/blob.bin", "\0" + "/priv" + "ate/tmp/x\n")(root)
        subprocess.run(["git", "-C", str(root), "init", "-q"], check=True)
        subprocess.run(["git", "-C", str(root), "add", "-A"], check=True)
        skipped = []
        problems = check(root, skipped)
        if problems or skipped != ["docs/blob.bin"]:
            failures.append(f"a binary file is skipped and named: got {problems}, skipped {skipped}")

    text_cases = text_self_test_cases()
    for description, text, expected in text_cases:
        hits = scan_text("t", text)
        if expected is None and hits:
            failures.append(f"T1 {description}: expected no hit, got {hits}")
        elif expected is not None and f"t:1: {expected}" not in hits:
            failures.append(f"T1 {description}: expected a hit {expected!r}, got {hits}")

    # T3: the same rules on stdin, through the command line.
    script = Path(__file__).resolve()
    allowed = "\n".join(text for _, text, expected in text_cases if expected is None)
    text_runs = [
        ("a machine path", "clean\nsee " + "/priv" + "ate/var/fol" + "ders/ab/T\n", 1, "issue 12:2: " + KIND_PATH),
        ("a model name", "a\nb\nclaude-" + "op" + "us-5\n", 1, "issue 12:3: " + KIND_MODEL),
        ("an address", "write to " + "jane" + "@" + "acme-mail.de\n", 1, "issue 12:1: " + KIND_ADDRESS),
        ("an App Store Connect team URL",
         "https://" + "app" + "store" + "connect.apple.com/teams/00000000-0000-4000-8000-000000000000/apps\n", 1,
         "issue 12:1: " + KIND_ASC),
        ("clean text", "Nothing here; Claude and Anthropic are vendors.\n", 0, ""),
        ("empty input", "", 1, ""),
        ("one empty line (an empty body)", "\n", 0, ""),
        ("the allowed forms", allowed + "\n", 0, ""),
    ]
    for description, text, expected_code, expected_output in text_runs:
        result = subprocess.run([sys.executable, str(script), "--text", "issue 12"], input=text.encode("utf-8"),
                                capture_output=True)
        output = result.stdout.decode("utf-8").strip()
        if result.returncode != expected_code or output != expected_output:
            failures.append(f"T3 {description}: expected exit {expected_code} and {expected_output!r}, got exit "
                            f"{result.returncode} and {output!r}")
        if not text and "issue 12: empty input; nothing was checked" not in result.stderr.decode("utf-8"):
            failures.append(f"T3 {description}: expected the empty-input message, got {result.stderr!r}")

    for failure in failures:
        print(f"self-test failed: {failure}")
    if failures:
        return 1
    print(f"self-test passed ({len(cases) + 1} tree cases, {len(text_cases)} text cases, {len(text_runs)} --text runs)")
    return 0


def text_self_test_cases():
    """T1's cases on single lines: (description, line, the kind it must hit or None). Forbidden forms from fragments."""
    home = HOME_ROOT
    asc = "https://" + "app" + "store" + "connect.apple.com"
    cases = [
        ("a home path", home + "someone/Library/x", KIND_PATH),
        ("a home path with a space", "\"" + home + "some one/Work\"", KIND_PATH),
        ("a home path in lower case", home.lower() + "someone/Work", KIND_PATH),
        ("a home path in capitals", home.upper() + "SOMEONE/Work", KIND_PATH),
        ("a home path with JSON-escaped slashes",
         "{\"p\": \"" + home.replace("/", "\\/") + "someone\\/Work\"}", KIND_PATH),
        ("a percent-encoded home path", "file://" + home.replace("/", "%2F") + "someone%2FWork", KIND_PATH),
        ("a home path wrapped after the root", "see `" + home, KIND_PATH),
        ("the bare home root inside a line", "the root `" + home + "` alone", None),
        ("the placeholder user in another case", home.lower() + "X/Library", None),
        ("the data-volume firmlink form", "/System/Volumes/Data" + home + "someone/Work", KIND_PATH),
        ("a volume name in front", "/Volumes/Macintosh HD" + home + "someone/Work", KIND_PATH),
        ("a word in front", "$PREFIX" + home + "someone/Work", KIND_PATH),
        ("a digit in front", "disk1" + home + "someone/Work", KIND_PATH),
        ("a dash in front", "my-disk" + home + "someone/Work", KIND_PATH),
        ("an underscore in front", "my_disk" + home + "someone/Work", KIND_PATH),
        ("a file name with a dot in front", "build.log" + home + "someone/Work", KIND_PATH),
        ("a users URL", "https://api.github.com" + home.lower() + "someone", None),
        ("a protocol-relative users URL", "see //github.com" + home.lower() + "someone.", None),
        ("a host without a URL in front", "github.com" + home.lower() + "someone", KIND_PATH),
        ("the home root after a file-sharing host", "mount smb://fileserver.local" + home + "someone/Work", KIND_PATH),
        ("the home root after an https host", "https://example.com" + home + "someone/Work", KIND_PATH),
        ("an https host, words, then a home path",
         "see https://github.com and then " + home.lower() + "someone/Work", KIND_PATH),
        ("the placeholder user of a simulator path", "filePath: \"" + home + "x/Library/Developer/CoreSimulator/"
         "Devices/D/data/Containers/Shared/AppGroup/G/\",", None),
        ("a HOME value with the placeholder user", "[\"HOME\": \"" + home + "x\"]", None),
        ("an angle-bracket placeholder", "(not `" + home + "<name>`).", None),
        ("the shared home folder", home + "Shared/file", None),
        ("the project-slug form", "projects/-" + "Us" + "ers-someone-Work/memory", KIND_PATH),
        ("the project-slug form in lower case", "projects/-" + "us" + "ers-someone-work/memory", KIND_PATH),
        ("a word ending in the slug's letters", "per-" + "us" + "ers-guide", None),
        ("the private temporary root", "/priv" + "ate/tmp/scratch", KIND_PATH),
        ("the private per-user temporary root", "/priv" + "ate/var/fol" + "ders/ab/cd/T/x", KIND_PATH),
        ("the per-user temporary root", "/var/fol" + "ders/ab/cd/T/x", KIND_PATH),
        ("a scratch root", "/tmp/" + "cla" + "ude-1234/x", KIND_PATH),
        ("a scratch root under the private root", "/priv" + "ate/tmp/" + "cla" + "ude-1234/x", KIND_PATH),
        ("a scratch root in capitals", "/TMP/" + "CLA" + "UDE-1234/X", KIND_PATH),
        ("the private temporary root in capitals", "/PRIV" + "ATE/TMP/x", KIND_PATH),
        ("a generic temporary URL", "URL(filePath: \"/tmp/Export\")", None),
        ("the iOS device path", "\"/private/var/mobile/Containers/Shared/AppGroup/0A1B/Archive.store\"", None),
        ("the link note", "(`/var` is a link to `/private/var`)", None),
        ("a home path with a tilde", "~/Library/Developer/Xcode", None),
        ("vendor names", "Claude, Anthropic and no Mistral", None),
        ("a model word inside a longer word", "un" + "op" + "us " + "fa" + "bles " + "son" + "nets", None),
        ("a model prefix without a digit", "g" + "pt and " + "g" + "lm", None),
        ("a model prefix and a word", "g" + "pt models", None),
        ("a soft hyphen inside a model word", "op" + "\u00ad" + "us", KIND_MODEL),
        ("a zero-width space inside a model word", "son" + "\u200b" + "net", KIND_MODEL),
        ("a reserved address", "mail@c.example", None),
        ("another reserved address", "someone@a.example", None),
        ("an invalid address", "test@example.invalid", None),
        ("an example.com address", "x@example.com", None),
        ("a test address", "a@b.test", None),
        ("a one-letter domain", "mailto:a@b.c", None),
        ("an icon file name", "AppIcon60x60@2x.png", None),
        ("a package manifest name", "Package@swift-6.4.swift", None),
        ("the commit trailer", "Co-Authored-By: Claude <noreply@anthropic.com>", None),
        ("a GitHub noreply address", "1234+bot@users.noreply.github.com", None),
        ("an address without a dot", "t@t", None),
        ("a personal address", "jane.doe" + "@" + "acme-mail.de", KIND_ADDRESS),
        ("a personal address in capitals", "JANE" + "@" + "ACME.COM", KIND_ADDRESS),
        ("an address at a country domain that is also a file extension", "jane" + "@" + "acme.md", KIND_ADDRESS),
        ("an internationalised domain", "jane" + "@" + "m\u00fcller-mail.de", KIND_ADDRESS),
        ("an internationalised top-level domain", "jane" + "@" + "acme.\u0440\u0444", KIND_ADDRESS),
        ("a punycode top-level domain", "jane" + "@" + "acme.xn--p1ai", KIND_ADDRESS),
        ("a percent-encoded address", "mailto:jane" + "%40" + "acme-mail.de", KIND_ADDRESS),
        ("a format string with %@", "\"ASN %1$@ is used by \u201c%2$@\u201d.\"", None),
        ("another address at the vendor", "someone" + "@" + "anthropic.com", KIND_ADDRESS),
        ("an App Store Connect team URL", asc + "/teams/00000000-0000-4000-8000-000000000000/apps", KIND_ASC),
        ("an App Store Connect app URL", asc + "/apps/1234567890/ci/builds/1", KIND_ASC),
        ("an App Store Connect app URL with JSON-escaped slashes",
         "{\"u\": \"" + asc.replace("/", "\\/") + "\\/apps\\/1234567890\\/ci\"}", KIND_ASC),
        ("the reserved App Store Connect form", "https://appstoreconnect.example/run", None),
        ("the App Store Connect host without a path", asc, None),
        ("App Store Connect in words", "App Store Connect, Xcode Cloud, Usage", None),
    ]
    for word in MODEL_WORDS:
        cases += [(f"{word} with dashes", f"claude-{word}-5", KIND_MODEL),
                  (f"{word} with underscores", f"claude_{word}_5", KIND_MODEL),
                  (f"{word} with a digit", f"{word}5", KIND_MODEL),
                  (f"{word} in capitals", word.upper(), KIND_MODEL),
                  (f"{word} alone", f"the {word} tier", KIND_MODEL),
                  (f"{word} in camel case after a word", f"claude{word.capitalize()}5", KIND_MODEL),
                  (f"{word} in camel case before a word", f"{word}Model", KIND_MODEL),
                  (f"{word} capitalized before a word", f"{word.capitalize()}Model", KIND_MODEL),
                  (f"{word} split by a soft hyphen", f"{word[:2]}\u00ad{word[2:]}", KIND_MODEL),
                  (f"{word} inside a lower-case word", f"x{word}y", None)]
    for prefix in MODEL_PREFIXES:
        cases += [(f"{prefix} with a dash", f"{prefix}-5", KIND_MODEL),
                  (f"{prefix} with a digit", f"{prefix}4o", KIND_MODEL),
                  (f"{prefix} with a space and a digit", f"{prefix} 4", KIND_MODEL),
                  (f"{prefix} with a non-breaking hyphen", f"{prefix}\u20114", KIND_MODEL),
                  (f"{prefix} in camel case", f"chat{prefix.upper()}-4", KIND_MODEL),
                  (f"{prefix} with a space and a word", f"{prefix} tools", None)]
    return cases


def main():
    root = Path(__file__).resolve().parent.parent
    skipped = []
    problems = check(root, skipped)
    for name in skipped:
        print(f"skipped (a NUL byte in its first 8 KB): {name}")
    for problem in problems:
        print(f"error: {problem}")
    if not problems:
        print(f"{LICENSE}, {NOTICE}, {BRAND_ASSETS} and the License section of {README} are fine; no path of the build "
              f"machine, model name, personal e-mail address or App Store Connect account URL in the tracked files, "
              f"and no tracked handover")
    return 1 if problems else 0


def text_mode(label):
    """T3. Empty input fails: a fetch that failed in front of the pipe must not read as a clean text."""
    data = sys.stdin.buffer.read()
    if not data:
        print(f"{label}: empty input; nothing was checked", file=sys.stderr)
        return 1
    hits = scan_text(label, data.decode("utf-8", errors="replace"))
    for hit in hits:
        print(hit)
    return 1 if hits else 0


if __name__ == "__main__":
    if sys.argv[1:] == ["--self-test"]:
        sys.exit(self_test())
    if len(sys.argv) == 3 and sys.argv[1] == "--text":
        sys.exit(text_mode(sys.argv[2]))
    if sys.argv[1:]:
        print("usage: check-public-tree.py [--self-test | --text <label>]", file=sys.stderr)
        sys.exit(2)
    sys.exit(main())
