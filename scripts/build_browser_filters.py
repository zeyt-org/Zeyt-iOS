#!/usr/bin/env python3
"""Downloads EasyList, EasyPrivacy, and RU AdList and converts WebKit-compatible
rules into a compact `WKContentRuleList` JSON bundle for Zeyt Browser.

Sources & Licenses:
  - EasyList & EasyPrivacy (https://easylist.to/) — Dual-licensed CC BY-SA 3.0 / GPLv3
  - RU AdList (https://forums.lanik.us/viewforum.php?f=102) — CC BY 3.0

Usage:
  python3 scripts/build_browser_filters.py
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import sys
import urllib.request
import zlib
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
OUT_DIR = ROOT / "PairxChat" / "Resources" / "PairxBrowser"
OUT_ZLIB = OUT_DIR / "protection-rules.zlib"
OUT_MANIFEST = OUT_DIR / "manifest.json"
OUT_ATTRIBUTION = OUT_DIR / "ATTRIBUTION.md"
REMOTE_RULES_URL = "https://zeyt.org/browser/filters/protection-rules.zlib"

# In order of importance: what does not fit under MAX_TOTAL_RULES is cut from the end.
SOURCES = [
    (
        "EasyList",
        "https://easylist.to/easylist/easylist.txt",
        "CC BY-SA 3.0",
        "https://easylist.to/",
    ),
    (
        "RU AdList",
        "https://easylist-downloads.adblockplus.org/advblock.txt",
        "CC BY 3.0",
        "https://github.com/easylist/ruadlist",
    ),
    (
        "EasyPrivacy",
        "https://easylist.to/easylist/easyprivacy.txt",
        "CC BY-SA 3.0",
        "https://easylist.to/",
    ),
]

# Cross-site domains whose cookies are blocked on third-party requests while
# first-party logins remain intact.
THIRD_PARTY_COOKIE_DOMAINS = [
    "facebook.com",
    "instagram.com",
    "tiktok.com",
    "twitter.com",
    "x.com",
    "linkedin.com",
    "pinterest.com",
    "vk.com",
    "ok.ru",
    "doubleclick.net",
    "googlesyndication.com",
    "criteo.com",
    "adsrvr.org",
    "adnxs.com",
    "scorecardresearch.com",
    "quantserve.com",
    "mc.yandex.ru",
]

# ABP option name -> WebKit resource-type
RESOURCE_TYPE_MAP = {
    "script": "script",
    "image": "image",
    "stylesheet": "style-sheet",
    "css": "style-sheet",
    "xmlhttprequest": "raw",
    "xhr": "raw",
    "fetch": "fetch",
    "subdocument": "document",
    "frame": "document",
    "font": "font",
    "media": "media",
    "popup": "popup",
    "ping": "ping",
    "websocket": "websocket",
}

UNSUPPORTED_OPTIONS = {
    "csp",
    "redirect",
    "redirect-rule",
    "removeparam",
    "generichide",
    "ghide",
    "elemhide",
    "ehide",
    "genericblock",
    "document",
    "doc",
    "badfilter",
    "replace",
    "rewrite",
    "header",
    "permissions",
    "webrtc",
    "object",
    "object-subrequest",
    "other",
    "denyallow",
    "from",
    "to",
    "method",
    "ipaddress",
    "strict1p",
    "strict3p",
    "all",
    "popunder",
    "cname",
    "empty",
    "mp4",
    "inline-script",
    "inline-font",
    "sitekey",
    "specifichide",
    "shide",
    "urltransform",
}

PROCEDURAL_MARKERS = (
    ":has-text",
    ":-abp-",
    ":xpath",
    ":upward",
    ":matches-",
    ":min-text-length",
    ":watch-attr",
    ":style(",
    ":remove(",
    ":remove-attr",
    ":remove-class",
    ":not(:has(",
    ":is(",
    ":where(",
    ":has(",
    "+js(",
    "##^",
    "#$#",
    "#%#",
    "#@#",
    "\\",
)

DOMAIN_RE = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$")
# A shorter answer is an error page or a broken download, not a filter list: the bundle in the repository stays as it is.
MIN_LIST_LINES = 5000
# WebKit takes 150,000, but compiling them all peaks at about 650 MB of memory; this many stay under 600 (measured on a Mac).
MAX_TOTAL_RULES = 100000
MAX_DOMAIN_COSMETIC_GROUPS = 6000
MAX_GLOBAL_COSMETIC_SELECTORS = 10000
GLOBAL_COSMETIC_BATCH = 40
DOMAIN_COSMETIC_BATCH = 20


def is_ascii(text: str) -> bool:
    return all(32 <= ord(ch) < 127 for ch in text)


def normalize_domain(raw: str) -> str | None:
    d = raw.strip().lower().lstrip(".")
    if not d:
        return None
    if not is_ascii(d):
        try:
            d = d.encode("idna").decode("ascii")
        except UnicodeError:
            return None
    if not DOMAIN_RE.match(d):
        return None
    return d


def escape_webkit_literal(text: str) -> str:
    out: list[str] = []
    for ch in text:
        if ch in ".+?()[]{}^$\\|":
            out.append("\\" + ch)
        else:
            out.append(ch)
    return "".join(out)


def pattern_to_webkit_regex(pattern: str) -> str | None:
    """Converts a subset of ABP URL patterns into WebKit Content Blocker regexes.

    WebKit's regex subset does NOT allow alternation (`|`), `{n,m}` quantifiers,
    backreferences, lookarounds, or non-ASCII characters.
    """
    if not pattern or len(pattern) > 180 or not is_ascii(pattern):
        return None
    # Skip raw regex ABP rules (`/regex/`): many use constructs unsupported by WebKit.
    if len(pattern) >= 2 and pattern.startswith("/") and pattern.endswith("/"):
        return None

    is_domain_anchor = pattern.startswith("||")
    if is_domain_anchor:
        body = pattern[2:]
    elif pattern.startswith("|"):
        body = pattern[1:]
    else:
        body = pattern

    end_anchor = False
    if body.endswith("|") and not body.endswith("||"):
        end_anchor = True
        body = body[:-1]

    if "|" in body:
        return None
    if not body:
        return None

    # Fast path for pure domain anchor: `||example.com^` or `||example.com^...`
    if is_domain_anchor:
        if body.endswith("^") and "^" not in body[:-1] and "*" not in body and "/" not in body:
            dom = normalize_domain(body[:-1])
            if not dom:
                return None
            escaped = dom.replace(".", "\\.")
            return f"^https?://([^/]+\\.)?{escaped}[:/]"

        # Domain anchor with path/query: `||example.com/ads/*`
        parts: list[str] = ["^https?://([^/]+\\.)?"]
        for idx, ch in enumerate(body):
            if ch == "*":
                if not parts[-1].endswith(".*"):
                    parts.append(".*")
            elif ch == "^":
                parts.append("[:/?#&=]")
            else:
                parts.append(escape_webkit_literal(ch))
        if end_anchor:
            parts.append("$")
        regex = "".join(parts)
    else:
        parts = ["^"] if pattern.startswith("|") else []
        for ch in body:
            if ch == "*":
                if not parts or not parts[-1].endswith(".*"):
                    parts.append(".*")
            elif ch == "^":
                parts.append("[:/?#&=]")
            else:
                parts.append(escape_webkit_literal(ch))
        if end_anchor:
            parts.append("$")
        regex = "".join(parts)

    # Reject overly broad or invalid WebKit patterns.
    if not regex or regex in (".*", "^.*", "^https?://", "^https?://.*"):
        return None
    if len(regex) > 240:
        return None
    if "|" in regex:
        return None
    # Reject leading wildcard-only patterns that match huge swaths indiscriminately.
    stripped_core = regex.replace(".*", "").replace("^", "").replace("$", "")
    if len(stripped_core) < 4:
        return None
    return regex


def parse_network_rule(line: str) -> tuple[bool, dict] | None:
    is_exception = line.startswith("@@")
    body = line[2:] if is_exception else line
    if not body:
        return None

    options_str = ""
    if "$" in body:
        # Split on last '$' only if it looks like an options block (not URL query containing $).
        idx = body.rfind("$")
        candidate_pattern = body[:idx]
        candidate_opts = body[idx + 1 :]
        if candidate_pattern and candidate_opts and "/" not in candidate_opts:
            body = candidate_pattern
            options_str = candidate_opts

    url_filter = pattern_to_webkit_regex(body)
    if not url_filter:
        return None

    trigger: dict = {"url-filter": url_filter}
    resource_types: list[str] = []
    excluded_types: list[str] = []
    load_type: str | None = None
    if_domains: list[str] = []
    unless_domains: list[str] = []

    if options_str:
        for raw_opt in options_str.split(","):
            opt = raw_opt.strip().lower()
            if not opt:
                continue
            if opt in ("third-party", "3p"):
                load_type = "third-party"
                continue
            if opt in ("~third-party", "first-party", "1p"):
                load_type = "first-party"
                continue
            if opt == "match-case":
                trigger["url-filter-is-case-sensitive"] = True
                continue
            if opt == "important":
                # Ignore modifier, keep blocking rule.
                continue
            if opt.startswith("domain="):
                for raw_dom in opt[7:].split("|"):
                    if not raw_dom:
                        continue
                    if raw_dom.startswith("~"):
                        d = normalize_domain(raw_dom[1:])
                        if not d:
                            return None
                        unless_domains.append("*" + d)
                    else:
                        d = normalize_domain(raw_dom)
                        if not d:
                            return None
                        if_domains.append("*" + d)
                continue

            neg = opt.startswith("~")
            key = opt[1:] if neg else opt
            base_key = key.split("=", 1)[0]
            if base_key in UNSUPPORTED_OPTIONS:
                return None
            if key in RESOURCE_TYPE_MAP:
                mapped = RESOURCE_TYPE_MAP[key]
                if neg:
                    excluded_types.append(mapped)
                else:
                    resource_types.append(mapped)
                continue
            # Unknown ABP option: skip rule conservatively rather than over-blocking.
            return None

    if if_domains and unless_domains:
        # WebKit forbids specifying both if-domain and unless-domain in one trigger.
        return None
    if excluded_types and not resource_types:
        # WebKit does not support negated resource-type directly without listing all others;
        # skip negated-only resource-type rules to stay concise and safe.
        return None

    if load_type:
        trigger["load-type"] = [load_type]
    if resource_types:
        trigger["resource-type"] = sorted(set(resource_types))
        # `subdocument` is a frame in a page; WebKit's `document` is also the page a person opens.
        if set(resource_types) == {"document"}:
            trigger["load-context"] = ["child-frame"]
    if if_domains:
        trigger["if-domain"] = sorted(set(if_domains))
    elif unless_domains:
        trigger["unless-domain"] = sorted(set(unless_domains))

    # Avoid blocking top-level first-party navigation documents for generic rules.
    if not is_exception and "load-type" not in trigger and "resource-type" not in trigger:
        if not body.startswith("||"):
            trigger["load-type"] = ["third-party"]

    action = {"type": "ignore-previous-rules"} if is_exception else {"type": "block"}
    return is_exception, {"trigger": trigger, "action": action}


def is_safe_css_selector(selector: str) -> bool:
    sel = selector.strip()
    if not sel or len(sel) > 140 or not is_ascii(sel):
        return False
    lower = sel.lower()
    for marker in PROCEDURAL_MARKERS:
        if marker in lower:
            return False
    # Reject unbalanced brackets/quotes or overly generic tags.
    if sel.count("[") != sel.count("]") or sel.count("(") != sel.count(")"):
        return False
    if sel.count('"') % 2 != 0 or sel.count("'") % 2 != 0:
        return False
    if sel in ("*", "body", "html", "div", "span", "p", "a", "img", "iframe", "section", "header", "footer"):
        return False
    return True


def fetch_list(name: str, url: str) -> list[str]:
    print(f"Downloading {name} from {url}...", flush=True)
    req = urllib.request.Request(url, headers={"User-Agent": "ZeytFilterBuilder/1.0"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        raw = resp.read().decode("utf-8", errors="ignore")
    lines = raw.splitlines()
    print(f"  {name}: {len(lines):,} raw lines", flush=True)
    if len(lines) < MIN_LIST_LINES or not lines[0].startswith("[Adblock"):
        raise SystemExit(f"{name} does not look like a filter list ({len(lines)} lines); nothing was written")
    return lines


def build_rules() -> tuple[list[dict], dict[str, int]]:
    block_rules: list[dict] = []
    exception_rules: list[dict] = []
    seen_network: set[str] = set()

    global_cosmetic: list[str] = []
    seen_global_cosmetic: set[str] = set()
    domain_cosmetic: dict[tuple[str, ...], list[str]] = defaultdict(list)
    seen_domain_cosmetic: set[tuple[tuple[str, ...], str]] = set()
    cosmetic_exceptions: set[str] = set()

    stats = {
        "raw_lines": 0,
        "block_rules": 0,
        "exception_rules": 0,
        "cookie_rules": 0,
        "cosmetic_rules": 0,
    }

    all_lines: list[str] = []
    for name, url, _, _ in SOURCES:
        all_lines.extend(fetch_list(name, url))
    stats["raw_lines"] = len(all_lines)

    # First pass: collect cosmetic exceptions (`#@#selector`) so we skip globally excepted selectors.
    for raw_line in all_lines:
        line = raw_line.strip()
        if "#@#" in line:
            _, sel = line.split("#@#", 1)
            cosmetic_exceptions.add(sel.strip())

    # Second pass: convert network & cosmetic rules.
    for raw_line in all_lines:
        line = raw_line.strip()
        if not line or line.startswith("!") or line.startswith("[Adblock"):
            continue

        # Cosmetic / element-hiding rules
        if "#@#" in line or "#?#" in line or "#$#" in line or "#%#" in line:
            continue
        if "##" in line:
            domains_part, selector = line.split("##", 1)
            selector = selector.strip()
            if selector in cosmetic_exceptions or not is_safe_css_selector(selector):
                continue
            if not domains_part:
                if selector not in seen_global_cosmetic and len(global_cosmetic) < MAX_GLOBAL_COSMETIC_SELECTORS:
                    seen_global_cosmetic.add(selector)
                    global_cosmetic.append(selector)
            else:
                if "~" in domains_part:
                    # Skip mixed negated cosmetic domain rules to avoid huge triggers.
                    continue
                doms: list[str] = []
                valid = True
                for raw_d in domains_part.split(","):
                    d = normalize_domain(raw_d)
                    if not d:
                        valid = False
                        break
                    doms.append("*" + d)
                if not valid or not doms or len(doms) > 12:
                    continue
                key = tuple(sorted(set(doms)))
                dedup_key = (key, selector)
                if dedup_key not in seen_domain_cosmetic:
                    seen_domain_cosmetic.add(dedup_key)
                    domain_cosmetic[key].append(selector)
            continue

        # Network blocking & exception rules
        parsed = parse_network_rule(line)
        if not parsed:
            continue
        is_exc, rule = parsed
        sig = json.dumps(rule, sort_keys=True, separators=(",", ":"))
        if sig in seen_network:
            continue
        seen_network.add(sig)
        if is_exc:
            exception_rules.append(rule)
        else:
            block_rules.append(rule)

    # Third-party cookie blocking rules (Privacy Badger style).
    cookie_rules: list[dict] = []
    for dom in THIRD_PARTY_COOKIE_DOMAINS:
        escaped = dom.replace(".", "\\.")
        cookie_rules.append(
            {
                "trigger": {
                    "url-filter": f"^https?://([^/]+\\.)?{escaped}[:/]",
                    "load-type": ["third-party"],
                },
                "action": {"type": "block-cookies"},
            }
        )

    # Batch cosmetic rules so WebKit compiles thousands of selectors in a few hundred rules.
    cosmetic_rules: list[dict] = []
    for i in range(0, len(global_cosmetic), GLOBAL_COSMETIC_BATCH):
        chunk = global_cosmetic[i : i + GLOBAL_COSMETIC_BATCH]
        cosmetic_rules.append(
            {
                "trigger": {"url-filter": "^https?://"},
                "action": {"type": "css-display-none", "selector": ", ".join(chunk)},
            }
        )

    for dom_tuple, selectors in list(domain_cosmetic.items())[:MAX_DOMAIN_COSMETIC_GROUPS]:
        for i in range(0, len(selectors), DOMAIN_COSMETIC_BATCH):
            chunk = selectors[i : i + DOMAIN_COSMETIC_BATCH]
            cosmetic_rules.append(
                {
                    "trigger": {"url-filter": "^https?://", "if-domain": list(dom_tuple)},
                    "action": {"type": "css-display-none", "selector": ", ".join(chunk)},
                }
            )

    # Assemble in WebKit evaluation order: block -> cookies -> cosmetic -> exceptions (last!).
    # Cap block rules if needed to stay within MAX_TOTAL_RULES.
    reserved = len(cookie_rules) + len(cosmetic_rules) + min(len(exception_rules), 8000)
    max_blocks = max(20000, MAX_TOTAL_RULES - reserved)
    trimmed_blocks = block_rules[:max_blocks]
    trimmed_exceptions = exception_rules[:8000]

    final_rules = trimmed_blocks + cookie_rules + cosmetic_rules + trimmed_exceptions
    stats["block_rules"] = len(trimmed_blocks)
    stats["cookie_rules"] = len(cookie_rules)
    stats["cosmetic_rules"] = len(cosmetic_rules)
    stats["exception_rules"] = len(trimmed_exceptions)
    return final_rules, stats


def write_outputs(rules: list[dict], stats: dict[str, int]) -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    # Remove any legacy uncompressed file if present.
    legacy_json = OUT_DIR / "protection-rules.json"
    if legacy_json.exists():
        legacy_json.unlink()

    payload_bytes = json.dumps(rules, ensure_ascii=True, separators=(",", ":")).encode("utf-8")
    # Raw deflate stream (wbits=-15) matches Apple NSData.CompressionAlgorithm.zlib directly.
    compressor = zlib.compressobj(level=9, method=zlib.DEFLATED, wbits=-15)
    compressed = compressor.compress(payload_bytes) + compressor.flush()
    OUT_ZLIB.write_bytes(compressed)

    compressed_sha256 = hashlib.sha256(compressed).hexdigest()
    digest = compressed_sha256[:12]
    raw_kb = len(payload_bytes) / 1024.0
    comp_kb = len(compressed) / 1024.0
    now_iso = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    today = now_iso[:10]

    manifest = {
        "version": 1,
        "sha256": compressed_sha256,
        "rules_count": len(rules),
        "updated_at": now_iso,
        "url": REMOTE_RULES_URL,
    }
    OUT_MANIFEST.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    attribution = f"""# Zeyt Browser Protection Filter Lists — Attribution & Licenses

`protection-rules.zlib` (raw-deflate compressed WebKit Content Blocker JSON) was automatically generated on {today} (SHA-256 prefix `{digest}`, {len(rules):,} rules) from the following open filter lists:

- **EasyList** & **EasyPrivacy** — The EasyList authors (<https://easylist.to/>)
  - License: [Creative Commons Attribution-ShareAlike 3.0 Unported (CC BY-SA 3.0)](https://creativecommons.org/licenses/by-sa/3.0/) (dual-licensed with GPLv3; used here under CC BY-SA 3.0).
  - Modifications: Converted from Adblock Plus filter syntax to Apple WebKit `WKContentRuleList` JSON format; WebKit-incompatible rules skipped; cosmetic selectors batched; compressed with raw deflate.
- **RU AdList** — The RU AdList authors (<https://github.com/easylist/ruadlist>)
  - License: [Creative Commons Attribution 3.0 Unported (CC BY 3.0)](https://creativecommons.org/licenses/by/3.0/).
  - Modifications: Converted from Adblock Plus filter syntax to Apple WebKit `WKContentRuleList` JSON format.

The converted `protection-rules.zlib` data file itself is redistributed under **CC BY-SA 3.0** in compliance with EasyList/EasyPrivacy's ShareAlike requirement. Zeyt's own Swift source code is separate and unaffected.

To regenerate this file from upstream lists:
```sh
python3 scripts/build_browser_filters.py
```
"""
    OUT_ATTRIBUTION.write_text(attribution, encoding="utf-8")
    print(
        f"Wrote {OUT_ZLIB.relative_to(ROOT)} ({len(rules):,} rules, {comp_kb:.1f} KB compressed / {raw_kb:.1f} KB raw, sha256={digest})\n"
        f"  block={stats['block_rules']:,}, cookies={stats['cookie_rules']:,}, "
        f"cosmetic={stats['cosmetic_rules']:,}, exceptions={stats['exception_rules']:,}",
        flush=True,
    )


def main() -> int:
    rules, stats = build_rules()
    write_outputs(rules, stats)
    return 0


if __name__ == "__main__":
    sys.exit(main())
