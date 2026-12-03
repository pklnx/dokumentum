#!/usr/bin/env python3
"""Checks that every UI string has a German translation. Two modes:

    python3 scripts/check-localization.py --catalog            # Linux, no build
    python3 scripts/check-localization.py <derived data path>  # after a build of the app
    python3 scripts/check-localization.py --self-test

Two catalogs, one per target that shows text: the app's Dokumentum/Localizable.xcstrings and the
share extension's DokumentumShare/Localizable.xcstrings (plan of pklnx/dokumentum-legacy#4, part 4). A third, the app's
Dokumentum/InfoPlist.xcstrings, holds the Info.plist texts (the camera's usage text, pklnx/dokumentum-legacy#5, part 2). It
has no `.stringsdata` (its keys come from the generated Info.plist), so only --catalog checks it. A
fourth, the app's Dokumentum/AppShortcuts.xcstrings, holds the App Shortcuts' phrases (pklnx/dokumentum-legacy#13, part 3).
The App Intents metadata processor writes them into the table `AppShortcuts`, which the build mode
does not read by default; since pklnx/dokumentum#51 its target has `"table": "AppShortcuts"` and the build mode reads it.

--catalog reads the catalogs alone: every entry needs a finished German translation (a plural needs
German `one` and `other`, otherwise German reads "1 Dokumente"), and no entry may be `stale` (the
code no longer uses it). No entry may be `needs_review` in any language (pklnx/dokumentum#51). The App
Shortcuts catalog must match the phrases in Dokumentum/Features/Intents/DokumentumShortcuts.swift: one key per
shortcut (its first phrase), and the English `stringSet` holds its phrases. This is the `localization` check.
A German `stringSet` has as many values as the English one (project policy: the phrases are translated one to
one; the string catalog format would allow other counts).

The build mode also finds strings that never reached their catalog. Swift writes the strings it
localizes into `.stringsdata` files during the build, per target. Xcode's IDE adds new ones to the
String Catalog automatically, but `xcodebuild` does not, so a new UI text could ship untranslated.
This mode compares each target's strings with its own catalog; ci_scripts/ci_post_xcodebuild.sh runs
it in Xcode Cloud. After the German check, each target's catalog is synced on a copy with `xcrun xcstringstool
sync` and the *parsed* JSON is compared with the committed one (the IDE's rewrite, pklnx/dokumentum#51): a
difference fails. Formatting (key order, indentation, final newline) is not compared. The app's strings must be there. The extension is built for iOS only, so a macOS
build has none of its strings; they are required once its target was built (its build folder exists).

Exit code 1 lists the keys.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SHORTCUTS_SOURCE = ROOT / "Dokumentum" / "Features" / "Intents" / "DokumentumShortcuts.swift"
# Per target: its catalog, where its .stringsdata are (the project folder <Project>.build holds one
# <Target>.build per target), and whether a build must always have produced them.
TARGETS = [
    {"name": "Dokumentum", "catalog": ROOT / "Dokumentum" / "Localizable.xcstrings",
     "build": "**/Dokumentum.build/*/Dokumentum.build", "always": True, "sync": "*.stringsdata"},
    {"name": "DokumentumShare", "catalog": ROOT / "DokumentumShare" / "Localizable.xcstrings",
     "build": "**/Dokumentum.build/*/DokumentumShare.build", "always": False, "sync": "*.stringsdata"},
    # No build pattern: the build mode skips it.
    {"name": "Dokumentum (Info.plist)", "catalog": ROOT / "Dokumentum" / "InfoPlist.xcstrings",
     "build": None, "always": False},
    # The App Shortcuts' phrases (table AppShortcuts, not Localizable). The app's metadata processor writes them to
    # ExtractedAppShortcutsMetadata.stringsdata of the Dokumentum target (the package targets and the extension write
    # their own, mostly empty ones, which the build pattern excludes); a build without it is an error.
    {"name": "Dokumentum (App Shortcuts)", "catalog": ROOT / "Dokumentum" / "AppShortcuts.xcstrings",
     "build": "**/Dokumentum.build/*/Dokumentum.build", "always": True, "table": "AppShortcuts",
     "sync": "ExtractedAppShortcutsMetadata.stringsdata", "source": SHORTCUTS_SOURCE},
]


def german_units(entry):
    """The German string units of an entry: one, or one per plural variation. A plural entry
    needs both `one` and `other`; a missing one counts as one untranslated unit."""
    german = entry.get("localizations", {}).get("de", {})
    if "stringSet" in german:
        string_set = german["stringSet"]
        return [{"state": string_set.get("state"), "value": value} for value in string_set.get("values", [])] or [{}]
    plural = german.get("variations", {}).get("plural")
    if plural:
        if "one" not in plural or "other" not in plural:
            return [{}]
        return [variant.get("stringUnit", {}) for variant in plural.values()]
    return [german.get("stringUnit", {})]


def untranslated(used, catalog):
    """The used keys without a finished German translation, sorted."""
    return [key for key in sorted(used)
            if any(unit.get("state") != "translated" or not unit.get("value")
                   for unit in german_units(catalog.get(key, {})))]


def needs_review(value):
    """Whether a `needs_review` state occurs anywhere in an entry (any language, unit, set or plural variation)."""
    if isinstance(value, dict):
        return value.get("state") == "needs_review" or any(needs_review(inner) for inner in value.values())
    if isinstance(value, list):
        return any(needs_review(inner) for inner in value)
    return False


def english_set(entry):
    return entry.get("localizations", {}).get("en", {}).get("stringSet", {}).get("values")


def source_phrases(text):
    """The phrase lists of the `phrases: [...]` arrays in the App Shortcuts source, one list per shortcut, with
    `\\(.applicationName)` written as `${applicationName}` (the form of the metadata)."""
    import re
    lists = []
    for array in re.findall(r"phrases:\s*\[(.*?)\]", text, re.DOTALL):
        lists.append([literal.replace("\\(.applicationName)", "${applicationName}")
                      for literal in re.findall(r'"([^"]*)"', array)])
    return lists


def source_problems(catalog, text):
    """The App Shortcuts catalog against the source: one key per shortcut (its first phrase), the English
    `stringSet` holding its phrases, no other key. Fails when the source has no phrases (never vacuous)."""
    shortcuts = source_phrases(text)
    if not shortcuts or any(not phrases for phrases in shortcuts):
        return ["the source has no App Shortcut phrases (the parser found none): check the `phrases: [...]` arrays"]
    problems = []
    for phrases in shortcuts:
        key = phrases[0]
        if key not in catalog:
            problems.append(f"{key!r}: the first phrase of a shortcut has no catalog entry")
        elif english_set(catalog[key]) != phrases:
            problems.append(f"{key!r}: the English stringSet {english_set(catalog[key])!r} differs from the source phrases {phrases!r}")
    first = {phrases[0] for phrases in shortcuts}
    problems += [f"{key!r}: no shortcut has this first phrase (one entry per shortcut, keyed by its first phrase)"
                 for key in sorted(set(catalog) - first)]
    return problems


def catalog_problems(catalog, source_text=None):
    """The problems of a whole catalog, for --catalog. `source_text` is the App Shortcuts source, for that catalog."""
    if not catalog:
        return ["the catalog has no entries"]
    problems = [f"{key!r}: no finished German translation" for key in untranslated(catalog, catalog)]
    problems += [f"{key!r}: needs_review (an approved translation must stay translated)"
                 for key, entry in sorted(catalog.items()) if needs_review(entry)]
    problems += [f"{key!r}: the German stringSet has {len(german_units(entry))} value(s), the English one {len(english_set(entry))}"
                 for key, entry in sorted(catalog.items())
                 if english_set(entry) is not None and "stringSet" in entry.get("localizations", {}).get("de", {})
                 and len(german_units(entry)) != len(english_set(entry))]
    if source_text is not None:
        problems += source_problems(catalog, source_text)
    problems += [f"{key!r}: stale, the code no longer uses it (remove it)"
                 for key, entry in sorted(catalog.items()) if entry.get("extractionState") == "stale"]
    problems += [f"{key!r}: manual, but no finished English value (it would compile to the bare key)"
                 for key, entry in sorted(catalog.items())
                 if entry.get("extractionState") == "manual" and not english_finished(entry)]
    return problems


def english_finished(entry):
    english = entry.get("localizations", {}).get("en", {}).get("stringUnit", {})
    return english.get("state") == "translated" and bool(english.get("value"))


def unit(value):
    return {"stringUnit": {"state": "translated", "value": value}}


def self_test():
    def entry(plural=None, plain=None, **fields):
        german = {}
        if plural is not None:
            german["variations"] = {"plural": {name: unit(text) for name, text in plural.items()}}
        if plain is not None:
            german.update(unit(plain))
        return {"localizations": {"de": german}, **fields}

    catalog = {
        "plain": entry(plain="Text"),
        "plural": entry(plural={"one": "1 Dokument", "other": "%lld Dokumente"}),
        "plural without one": entry(plural={"other": "%lld Dokumente"}),
        "plural without other": entry(plural={"one": "1 Dokument"}),
        "plural with an extra zero": entry(plural={"zero": "keine", "one": "1", "other": "%lld"}),
        "untranslated": {"localizations": {"de": {"stringUnit": {"state": "new", "value": "x"}}}},
        "empty": entry(plain=""),
        "plural one not translated": {"localizations": {"de": {"variations": {"plural": {
            "one": {"stringUnit": {"state": "new", "value": "1"}}, "other": unit("%lld")}}}}},
    }
    expected = ["empty", "missing", "plural one not translated", "plural without one", "plural without other",
                "untranslated"]
    found = untranslated(list(catalog) + ["missing"], catalog)
    assert found == expected, f"expected {expected}, got {found}"

    # --catalog: each case is the number of problems of a whole catalog.
    fine = entry(plain="Text")
    cases = [
        ("all translated", {"a": fine, "b": entry(plural={"one": "1", "other": "%lld"})}, 0),
        ("no entries", {}, 1),
        ("no German at all", {"a": {}}, 1),
        ("state new", {"a": {"localizations": {"de": {"stringUnit": {"state": "new", "value": "x"}}}}}, 1),
        ("plural without one", {"a": entry(plural={"other": "%lld"})}, 1),
        ("plural without other", {"a": entry(plural={"one": "1"})}, 1),
        ("translated but stale", {"a": entry(plain="Text", extractionState="stale")}, 1),
        ("untranslated and stale", {"a": {"extractionState": "stale"}}, 2),
        ("manual is fine", {"a": {**entry(plain="Text", extractionState="manual"), "localizations": {
            "de": unit("Text"), "en": unit("Text")}}}, 0),
        ("manual without English", {"a": entry(plain="Text", extractionState="manual")}, 1),
        ("manual with English not translated", {"a": {**entry(plain="Text", extractionState="manual"),
            "localizations": {"de": unit("Text"), "en": {"stringUnit": {"state": "new", "value": "Text"}}}}}, 1),
    ]
    for name, whole, count in cases:
        problems = catalog_problems(whole)
        assert len(problems) == count, f"{name}: expected {count} problem(s), got {problems}"
    build_cases = self_test_targets(fine)
    print(f"self-test passed ({len(catalog) + 1 + len(cases) + build_cases} cases)")


def self_test_targets(fine):
    """Both modes over two targets in a temporary folder: each target against its own catalog, and the
    extension's strings required only once it was built. Returns the number of cases."""
    import contextlib
    import io
    import tempfile

    def write_json(path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value), encoding="utf-8")

    def stringsdata(root, target, keys):
        write_json(root / "derived" / "Build/Intermediates.noindex/Dokumentum.build/Debug-iphonesimulator"
                   / f"{target}.build" / "Objects-normal/arm64/View.stringsdata",
                   {"source": f"/src/{target}/View.swift",
                    "tables": {"Localizable": [{"key": key} for key in keys]}})

    def run(check, *arguments):
        with contextlib.redirect_stdout(io.StringIO()):
            return check(*arguments)

    cases = 0
    with tempfile.TemporaryDirectory() as directory:
        root = pathlib.Path(directory)
        targets = [
            {"name": "App", "catalog": root / "App.xcstrings", "build": "**/Dokumentum.build/*/App.build", "always": True},
            {"name": "Share", "catalog": root / "Share.xcstrings", "build": "**/Dokumentum.build/*/Share.build",
             "always": False},
        ]
        write_json(targets[0]["catalog"], {"strings": {"Inbox": fine}})
        write_json(targets[1]["catalog"], {"strings": {"Saving": fine}})
        assert run(check_catalog, targets) == 0, "two fine catalogs pass"
        write_json(targets[1]["catalog"], {"strings": {"Saving": {}}})
        assert run(check_catalog, targets) == 1, "an untranslated entry in the second catalog fails"
        write_json(targets[1]["catalog"], {"strings": {"Saving": fine}})
        assert run(check_catalog, targets + [{**targets[1], "catalog": root / "missing.xcstrings"}]) == 1, \
            "a missing catalog fails"
        cases += 3

        derived = root / "derived"
        stringsdata(root, "App", ["Inbox"])
        assert run(check_build, derived, targets) == 0, "the extension not built (macOS) is skipped"
        stringsdata(root, "Share", ["Saving"])
        assert run(check_build, derived, targets) == 0, "each target against its own catalog"
        stringsdata(root, "Share", ["Inbox"])
        assert run(check_build, derived, targets) == 1, "the app's string does not count for the extension"
        stringsdata(root, "Share", [])
        assert run(check_build, derived, targets) == 1, "the extension built without strings fails"
        stringsdata(root, "App", [])
        stringsdata(root, "Share", ["Saving"])
        assert run(check_build, derived, targets) == 1, "the app without strings fails"
        cases += 5

        # A catalog without .stringsdata (the Info.plist texts): --catalog checks it, the build mode skips it.
        info = {"name": "Info", "catalog": root / "Info.xcstrings", "build": None, "always": False}
        write_json(info["catalog"], {"strings": {"NSCameraUsageDescription": {}}})
        assert run(check_catalog, targets + [info]) == 1, "an untranslated Info.plist text fails --catalog"
        write_json(info["catalog"], {"strings": {"NSCameraUsageDescription": fine}})
        assert run(check_catalog, targets + [info]) == 0, "a translated Info.plist text passes --catalog"
        stringsdata(root, "App", ["Inbox"])
        write_json(info["catalog"], {"strings": {"NSCameraUsageDescription": {}}})
        assert run(check_build, derived, targets + [info]) == 0, "the build mode skips the Info.plist catalog"
        cases += 3

        # The App Shortcuts' phrases (pklnx/dokumentum-legacy#13, part 3; shape and checks of pklnx/dokumentum#51): the
        # real TARGETS check their catalog in both modes (table AppShortcuts, the app's build folder).
        shortcuts = [target for target in TARGETS if target["catalog"].name == "AppShortcuts.xcstrings"]
        assert len(shortcuts) == 1 and shortcuts[0]["build"] and shortcuts[0]["table"] == "AppShortcuts" \
            and shortcuts[0]["always"], "TARGETS checks AppShortcuts.xcstrings in both modes"
        phrases = {**shortcuts[0], "catalog": root / "AppShortcuts.xcstrings", "source": None,
                   "build": "**/Dokumentum.build/*/App.build"}
        phrase = "Find documents in ${applicationName}"
        write_json(phrases["catalog"], {"strings": {phrase: {}}})
        assert run(check_catalog, targets + [phrases]) == 1, "an untranslated App Shortcut phrase fails --catalog"
        write_json(phrases["catalog"], {"strings": {phrase: {"localizations": {"de": unit("Dokumente in ${applicationName} finden")}}}})
        assert run(check_catalog, targets + [phrases]) == 0, "a translated App Shortcut phrase passes --catalog"
        cases += 2

        # The build mode reads the AppShortcuts table of the app's ExtractedAppShortcutsMetadata.stringsdata. A missing
        # file or an empty table is an error, not a skip (review N4 of #51).
        def shortcut_data(keys, name="ExtractedAppShortcutsMetadata.stringsdata"):
            write_json(derived / "Build/Intermediates.noindex/Dokumentum.build/Debug-iphonesimulator/App.build"
                       / "Objects-normal/arm64" / name,
                       {"source": "/src/App/Shortcuts.swift", "tables": {"AppShortcuts": [{"key": key} for key in keys]}})

        def identity(copy, files):
            return None

        stringsdata(root, "App", ["Inbox"])
        phrases["sync"] = "ExtractedAppShortcutsMetadata.stringsdata"
        assert run(check_build, derived, targets + [phrases], identity) == 1, "no AppShortcuts stringsdata fails"
        shortcut_data([])
        assert run(check_build, derived, targets + [phrases], identity) == 1, "an empty AppShortcuts table fails"
        shortcut_data([phrase], name="Other.stringsdata")
        assert run(check_build, derived, targets + [phrases], identity) == 1, "another file name is not the metadata"
        (derived / "Build/Intermediates.noindex/Dokumentum.build/Debug-iphonesimulator/App.build"
         / "Objects-normal/arm64/Other.stringsdata").unlink()
        shortcut_data([phrase])
        assert run(check_build, derived, targets + [phrases], identity) == 0, "a translated phrase in the metadata passes"
        write_json(phrases["catalog"], {"strings": {phrase: {}}})
        assert run(check_build, derived, targets + [phrases], identity) == 1, "an untranslated phrase of the metadata fails"
        write_json(phrases["catalog"], {"strings": {phrase: {"localizations": {"de": unit("Dokumente in ${applicationName} finden")}}}})
        cases += 5

        # The drift check: a sync runner that changes a catalog fails and names the key; the identity runner passes.
        def rewriting(copy, files):
            data = json.loads(copy.read_text(encoding="utf-8"))
            data["strings"][phrase]["extractionState"] = "stale"
            copy.write_text(json.dumps(data), encoding="utf-8")
            return None

        def failing(copy, files):
            return "xcstringstool sync failed: stub"

        stdout = io.StringIO()
        with contextlib.redirect_stdout(stdout):
            assert check_build(derived, targets + [phrases], rewriting) == 1, "a rewriting sync fails"
        assert repr(phrase) in stdout.getvalue(), "the failure names the changed key"
        assert run(check_build, derived, targets + [phrases], failing) == 1, "a failing sync fails"
        committed = phrases["catalog"].read_text(encoding="utf-8")
        run(check_build, derived, targets + [phrases], rewriting)
        assert phrases["catalog"].read_text(encoding="utf-8") == committed, "the sync runs on a copy"
        # Formatting is not compared (review N3 of #51): the parsed JSON is.
        def reformatting(copy, files):
            copy.write_text(json.dumps(json.loads(copy.read_text(encoding="utf-8")), indent=4) + "\n", encoding="utf-8")
            return None
        assert run(check_build, derived, targets + [phrases], reformatting) == 0, "a reformatting sync passes"
        cases += 5

        # --catalog: needs_review anywhere, the German stringSet count, the match with the source.
        def fixed(count_de=2, state_de="translated", state_en="new", key=phrase, values=None):
            values = ["Find documents in ${applicationName}", "Search ${applicationName}"] if values is None else values
            return {key: {"localizations": {
                "en": {"stringSet": {"state": state_en, "values": values}},
                "de": {"stringSet": {"state": state_de, "values": ["de"] * count_de}}}}}

        source = 'phrases: [\n "Find documents in \\(.applicationName)",\n "Search \\(.applicationName)",\n ],\n'
        assert catalog_problems(fixed(), source) == [], "the extracted form passes"
        assert any("needs_review" in problem for problem in catalog_problems(fixed(state_de="needs_review"), source)), "a German stringSet in needs_review fails"
        assert any("needs_review" in problem for problem in catalog_problems(fixed(state_en="needs_review"), source)), "an English needs_review fails"
        unit_review = {phrase: {"localizations": {"de": {"stringUnit": {"state": "needs_review", "value": "x"}}}}}
        assert any("needs_review" in problem for problem in catalog_problems(unit_review)), "a German stringUnit in needs_review fails"
        plural_review = {"a": {"localizations": {"de": {"variations": {"plural": {
            "one": unit("1"), "other": {"stringUnit": {"state": "needs_review", "value": "x"}}}}}}}}
        assert any("needs_review" in problem for problem in catalog_problems(plural_review)), "a plural in needs_review fails"
        assert len(catalog_problems(fixed(count_de=1), source)) == 1, "a German stringSet with one value fewer fails"
        assert len(catalog_problems(fixed(count_de=3), source)) == 1, "a German stringSet with one value more fails"
        assert catalog_problems(fixed(count_de=0), source), "an empty German stringSet fails"
        old_form = {"Find documents in ${applicationName}": {"localizations": {"de": unit("x")}},
                    "Search ${applicationName}": {"localizations": {"de": unit("y")}}}
        assert catalog_problems(old_form, source), "the four-key form (one key per phrase) fails against the source"
        assert catalog_problems(fixed(), source.replace("Search", "Look up")), "a source phrase the catalog lacks fails"
        assert catalog_problems(fixed(), source + 'phrases: ["Add \\(.applicationName)"]'), "a shortcut without an entry fails"
        assert catalog_problems(fixed(), "struct X {}"), "a source without phrases fails (never vacuous)"
        assert source_problems({}, "struct X {}"), "the source match fails on a source without phrases, whatever the catalog"
        assert source_phrases(source) == [["Find documents in ${applicationName}", "Search ${applicationName}"]], "the parser"
        real = SHORTCUTS_SOURCE.read_text(encoding="utf-8")
        assert len(source_phrases(real)) == 2 and all(len(phrases) == 2 for phrases in source_phrases(real)), \
            "the parser finds both shortcuts of the real source"
        cases += 15
    return cases


def load_catalog(path):
    return json.loads(path.read_text(encoding="utf-8"))["strings"]


def relative(path):
    return path.relative_to(ROOT) if path.is_relative_to(ROOT) else path


def check_catalog(targets=TARGETS):
    failed = False
    for target in targets:
        name = relative(target["catalog"])
        if not target["catalog"].is_file():
            print(f"error: {name} is missing")
            failed = True
            continue
        source = target.get("source")
        problems = catalog_problems(load_catalog(target["catalog"]),
                                    source.read_text(encoding="utf-8") if source else None)
        for problem in problems:
            print(f"error: {name}: {problem}")
        if problems:
            failed = True
        else:
            print(f"{name}: every entry has a finished German translation, none is stale or needs review.")
    if failed:
        print("Fix them in Xcode (the catalog editor) or by hand.")
        return 1
    return 0


def used_strings(derived_data, build_pattern, table="Localizable", files="*.stringsdata"):
    """The keys of a table (Localizable by default) in a target's .stringsdata, each with a file that uses it, and
    whether the target's build folder exists at all."""
    used = {}
    folders = list(derived_data.glob(build_pattern))
    for folder in folders:
        for path in folder.glob(f"**/{files}"):
            data = json.loads(path.read_text(encoding="utf-8"))
            for entry in data.get("tables", {}).get(table, []):
                used.setdefault(entry["key"], data.get("source", str(path)))
    return used, bool(folders)


def xcstringstool_sync(catalog, stringsdata):
    """Runs `xcrun xcstringstool sync` on a catalog (in place) with the given .stringsdata. Returns an error text or None."""
    import subprocess
    try:
        result = subprocess.run(["xcrun", "xcstringstool", "sync", str(catalog), "--stringsdata", *map(str, stringsdata)],
                                capture_output=True, text=True)
    except OSError as error:
        return f"cannot run xcrun xcstringstool: {error}"
    return None if result.returncode == 0 else f"xcstringstool sync failed: {result.stderr.strip() or result.stdout.strip()}"


def changed_keys(committed, synced):
    """The keys whose entry differs between two catalogs (parsed), sorted."""
    return sorted(key for key in set(committed) | set(synced) if committed.get(key) != synced.get(key))


def drift(target, derived_data, run_sync):
    """The keys the IDE's sync would change in the target's committed catalog, or an error text. The catalog is
    copied under its real name (the name decides the table) into a temporary folder; the committed file stays."""
    import shutil
    import tempfile
    pattern = target.get("sync")
    files = sorted(path for folder in derived_data.glob(target["build"]) for path in folder.glob(f"**/{pattern}"))
    if not files:
        return None, f"no {pattern} of {target['name']} under {derived_data}"
    with tempfile.TemporaryDirectory() as directory:
        copy = pathlib.Path(directory) / target["catalog"].name
        shutil.copyfile(target["catalog"], copy)
        error = run_sync(copy, files)
        if error:
            return None, error
        return changed_keys(load_catalog(target["catalog"]), load_catalog(copy)), None


def check_build(derived_data, targets=TARGETS, run_sync=xcstringstool_sync):
    failed = False
    for target in targets:
        if target["build"] is None:
            print(f"{relative(target['catalog'])} has no .stringsdata; --catalog checks it.")
            continue
        table = target.get("table", "Localizable")
        used, built = used_strings(derived_data, target["build"], table, target.get("sync", "*.stringsdata"))
        if not used:
            if target["always"] or built:
                print(f"error: no {table} strings of {target['name']} found in .stringsdata files under {derived_data}. "
                      f"Build the app first, with -derivedDataPath {derived_data}.")
                failed = True
            else:
                print(f"{target['name']} was not built (an iOS-only target in another platform's build); skipped.")
            continue
        catalog = load_catalog(target["catalog"])
        problems = [f"  {key!r}  (used in {pathlib.Path(used[key]).name})" for key in untranslated(used, catalog)]
        if problems:
            print(f"UI strings of {target['name']} without a German translation in {relative(target['catalog'])}:")
            print("\n".join(problems))
            print("Add them in Xcode (the catalog editor lists new strings after a build) or by hand.")
            failed = True
        else:
            print(f"All {len(used)} UI strings of {target['name']} have a German translation.")
        if target.get("sync"):
            changed, error = drift(target, derived_data, run_sync)
            if error:
                print(f"error: {error}")
                failed = True
            elif changed:
                print(f"error: Xcode's string sync would rewrite {relative(target['catalog'])} (committed form differs from "
                      f"what the build extracts): {', '.join(map(repr, changed))}")
                failed = True
            else:
                print(f"{relative(target['catalog'])} is a fixed point of the sync (no rewrite by Xcode).")
    return 1 if failed else 0


def main(arguments):
    if arguments == ["--self-test"]:
        self_test()
        return 0
    if arguments == ["--catalog"]:
        return check_catalog()
    if len(arguments) == 1 and not arguments[0].startswith("-"):
        return check_build(pathlib.Path(arguments[0]))
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
