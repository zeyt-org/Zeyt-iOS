#!/usr/bin/env python3
"""The app's texts (docs/localization.md): one String Catalog is the source of truth, Swift reads it through typed names.

  l10n.py gen               write PairxChat/Sources/Core/Localization/Strings.swift from Localizable.xcstrings, and
                            Android's strings_catalog.xml and Strings.kt (l10n_android.py)
  l10n.py merge FILE.json   add or replace strings from a batch file, then gen
  l10n.py check             the catalog is complete and consistent, Strings.swift is current, and no Swift file has
                            more Russian literals than scripts/l10n-baseline.json allows (the migration only goes down)
  l10n.py baseline          write scripts/l10n-baseline.json from the current code (after a migration step)

A batch file is {"key": {"en": "…", "ru": "…", "comment": "…"}}; a plural gives each language a dict of CLDR forms,
{"en": {"one": "%lld friend", "other": "%lld friends"}, "ru": {"one": "…", "few": "…", "many": "…", "other": "…"}}.
Keys are `area.screen.thing` in lower snake case; the first part names the Swift namespace (`Strings.Auth.…`).
`{app}` in a text is the messenger's name and `{study}` the study app's (Strings.swift `Brand`), never typed out.
"""
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

IOS = Path(__file__).resolve().parents[1]
CATALOG = IOS / "PairxChat" / "Localization" / "Localizable.xcstrings"
GENERATED = IOS / "PairxChat" / "Sources" / "Core" / "Localization" / "Strings.swift"
BASELINE = IOS / "scripts" / "l10n-baseline.json"
# The permission prompts (Info.plist): English in project.yml, every language in this catalog.
INFOPLIST = IOS / "App" / "InfoPlist.xcstrings"
PROJECT = IOS / "project.yml"
# Where the app's own Swift lives; Upstream (third-party provenance) and tests are not the app's texts.
SWIFT_ROOTS = ["PairxChat/Sources", "App/Sources", "Share", "Notifications"]
LANGUAGES = ["en", "ru"]
# CLDR plural categories each language needs (https://www.unicode.org/cldr/charts/latest/supplemental/language_plural_rules.html).
PLURALS = {"en": ["one", "other"], "ru": ["one", "few", "many", "other"]}
KEY = re.compile(r"^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$")
SPEC = re.compile(r"%(?:(\d+)\$)?(lld|ld|d|@|f)")
RUSSIAN = re.compile(r'"(?:[^"\\\n]|\\.)*[А-Яа-яЁё](?:[^"\\\n]|\\.)*"')
# `%@` takes anything that prints itself, as a Swift interpolation does: names, numbers kept as they were shown.
SWIFT_TYPES = {"lld": "Int", "ld": "Int", "d": "Int", "@": "some CustomStringConvertible", "f": "Double"}


def load() -> dict:
    return json.loads(CATALOG.read_text(encoding="utf-8")) if CATALOG.exists() else {"sourceLanguage": "en", "strings": {}, "version": "1.0"}


def save(catalog: dict) -> None:
    catalog["strings"] = dict(sorted(catalog["strings"].items()))
    CATALOG.parent.mkdir(parents=True, exist_ok=True)
    # Xcode's own layout (" : " separators, two spaces), so that editing in Xcode leaves no diff noise.
    CATALOG.write_text(json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n", encoding="utf-8")


def unit(value: str) -> dict:
    return {"stringUnit": {"state": "translated", "value": value}}


def entry(item: dict) -> dict:
    out = {"extractionState": "manual", "localizations": {}}
    if item.get("comment"):
        out["comment"] = item["comment"]
    for lang in LANGUAGES:
        value = item.get(lang)
        if isinstance(value, dict):
            out["localizations"][lang] = {"variations": {"plural": {form: unit(text) for form, text in value.items()}}}
        elif value is not None:
            out["localizations"][lang] = unit(value)
    return out


def texts(record: dict, lang: str) -> dict:
    """The forms of a key in a language: {"": text} for a plain string, {form: text} for a plural; {} when missing."""
    loc = record.get("localizations", {}).get(lang)
    if not loc:
        return {}
    if "stringUnit" in loc:
        return {"": loc["stringUnit"]["value"]}
    plural = loc.get("variations", {}).get("plural", {})
    return {form: v["stringUnit"]["value"] for form, v in plural.items()}


def specs(text: str) -> list:
    """The format arguments of a text in order of position: [(position, swift type)]."""
    found, auto = {}, 0
    for match in SPEC.finditer(text.replace("%%", "")):
        if match.group(1):
            position = int(match.group(1))
        else:
            auto += 1
            position = auto
        found[position] = SWIFT_TYPES[match.group(2)]
    return [found[p] for p in sorted(found)]


# Names a declaration must quote (members may use them after a dot unquoted).
SWIFT_KEYWORDS = set("""associatedtype class deinit enum extension fileprivate func import init inout internal let open operator
private precedencegroup protocol public rethrows static struct subscript typealias var break case catch continue default defer do
else fallthrough for guard if in repeat return throw switch where while as false is nil self Self super throws true try any some
""".split())


def camel(parts: list) -> str:
    words = "_".join(parts).split("_")
    name = words[0] + "".join(w[:1].upper() + w[1:] for w in words[1:])
    return f"`{name}`" if name in SWIFT_KEYWORDS else name


def swift_literal(text: str) -> str:
    return json.dumps(text, ensure_ascii=False)


def generate(catalog: dict) -> str:
    spaces: dict = {}
    for key, record in catalog["strings"].items():
        head, *rest = key.split(".")
        spaces.setdefault(head, []).append((key, rest, record))
    lines = ["// Generated by scripts/l10n.py from PairxChat/Localization/Localizable.xcstrings. Do not edit: add texts to",
             "// the catalog (docs/localization.md) and run `python3 scripts/l10n.py gen`.",
             "// swiftlint:disable all", "import Foundation", "", "public enum Strings {"]
    for space in sorted(spaces):
        lines.append(f"    public enum {space[:1].upper() + camel([space])[1:]} {{")
        for key, rest, record in sorted(spaces[space], key=lambda item: item[0]):
            english = texts(record, "en")
            source = english.get("") or english.get("other", "")
            comment = record.get("comment") or texts(record, "ru").get("") or texts(record, "ru").get("other", "")
            if comment:
                lines.append(f"        /// {' '.join(comment.split())}")
            arguments = specs(source)
            name = camel(rest)
            if not arguments:
                lines.append(f"        public static var {name}: String {{ Strings.text({swift_literal(key)}, {swift_literal(source)}) }}")
            else:
                params = ", ".join(f"_ p{i}: {t}" for i, t in enumerate(arguments, 1))
                values = ", ".join(f"String(describing: p{i})" if t.startswith("some") else f"p{i}" for i, t in enumerate(arguments, 1))
                lines.append(f"        public static func {name}({params}) -> String {{ Strings.format({swift_literal(key)}, {swift_literal(source)}, {values}) }}")
        lines.append("    }")
    lines.append("}")
    return "\n".join(lines) + "\n"


def write_generated(catalog: dict) -> None:
    GENERATED.parent.mkdir(parents=True, exist_ok=True)
    GENERATED.write_text(generate(catalog), encoding="utf-8")


def problems(catalog: dict) -> list:
    out = []
    for key, record in catalog["strings"].items():
        if not KEY.match(key):
            out.append(f"{key}: the key is not area.thing in lower snake case")
        english = texts(record, "en")
        reference = specs(english.get("") or english.get("other", ""))
        for lang in LANGUAGES:
            forms = texts(record, lang)
            if not forms:
                out.append(f"{key}: no {lang}")
                continue
            if "" not in forms:
                missing = [f for f in PLURALS[lang] if f not in forms]
                if missing:
                    out.append(f"{key}: {lang} lacks the plural forms {', '.join(missing)}")
            for form, text in forms.items():
                if not text.strip():
                    out.append(f"{key}: empty {lang} {form}".rstrip())
                # Xcode needs every plural form to show its number (a form without it fails the build).
                if specs(text) != reference:
                    out.append(f"{key}: {lang} {form or 'text'} has other arguments than English ({specs(text)} vs {reference})")
    return out


def infoplist_problems() -> list:
    """Each permission prompt has every language in InfoPlist.xcstrings, its English the same as project.yml's.
    A key without English made Xcode write the key itself into en.lproj (App Review rejected 1.0.0 (46), 5.1.1)."""
    out = []
    catalog = json.loads(INFOPLIST.read_text(encoding="utf-8"))
    project = PROJECT.read_text(encoding="utf-8")
    declared = dict(re.findall(r"^\s+(NS\w+UsageDescription): (.+)$", project, re.M))
    for key in sorted(set(declared) - set(catalog["strings"])):
        out.append(f"InfoPlist.xcstrings: {key} is missing")
    for key, record in catalog["strings"].items():
        locs = record.get("localizations", {})
        for lang in LANGUAGES:
            value = locs.get(lang, {}).get("stringUnit", {}).get("value", "").strip()
            if not value or value == key:
                out.append(f"InfoPlist.xcstrings: {key} has no {lang} text")
        english = locs.get("en", {}).get("stringUnit", {}).get("value", "").strip()
        if key in declared and english and english != declared[key].strip():
            out.append(f"InfoPlist.xcstrings: {key} en differs from project.yml")
    return out


def russian_counts() -> dict:
    counts = {}
    for root in SWIFT_ROOTS:
        for path in sorted((IOS / root).rglob("*.swift")):
            if path == GENERATED:
                continue
            n = len(RUSSIAN.findall(path.read_text(encoding="utf-8")))
            if n:
                counts[str(path.relative_to(IOS))] = n
    return counts


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    command = sys.argv[1]
    catalog = load()
    if command == "gen":
        write_generated(catalog)
        return 0
    if command == "merge":
        batch = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
        for key, item in batch.items():
            catalog["strings"][key] = entry(item)
        save(catalog)
        write_generated(catalog)
        print(f"merged {len(batch)} strings, {len(catalog['strings'])} in the catalog")
        return 0
    if command == "baseline":
        BASELINE.write_text(json.dumps(russian_counts(), ensure_ascii=False, indent=1, sort_keys=True) + "\n", encoding="utf-8")
        return 0
    if command == "check":
        failures = problems(catalog) + infoplist_problems()
        if GENERATED.exists() and GENERATED.read_text(encoding="utf-8") != generate(catalog):
            failures.append("Strings.swift is stale: run `python3 scripts/l10n.py gen`")
        allowed = json.loads(BASELINE.read_text(encoding="utf-8")) if BASELINE.exists() else {}
        # A text kept in a `static let` stays in the language of its first use: a language chosen later would not reach it.
        for root in SWIFT_ROOTS:
            for path in sorted((IOS / root).rglob("*.swift")):
                lines = path.read_text(encoding="utf-8").split("\n")
                for no, line in enumerate(lines, 1):
                    # the declaration's line, or the lines of a literal it opens with `= [` / `= (`
                    body = line + ("".join(lines[no:no + 6]) if re.search(r"\bstatic let\b.*=\s*[\[(]\s*$", line) else "")
                    if re.search(r"\bstatic let\b", line) and "Strings." in body.split("//")[0]:
                        failures.append(f"{path.relative_to(IOS)}:{no}: a text in a `static let` — make it a computed `static var`")
        for path, n in russian_counts().items():
            if n > allowed.get(path, 0):
                failures.append(f"{path}: {n} Russian literals, {allowed.get(path, 0)} allowed — put the text in the catalog")
        for failure in failures:
            print(failure)
        print(f"{len(catalog['strings'])} strings, {sum(russian_counts().values())} Russian literals left in Swift")
        return 1 if failures else 0
    print(__doc__)
    return 2


if __name__ == "__main__":
    sys.exit(main())
