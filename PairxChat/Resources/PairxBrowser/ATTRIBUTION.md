# Zeyt Browser Protection Filter Lists — Attribution & Licenses

`protection-rules.zlib` (raw-deflate compressed WebKit Content Blocker JSON) was automatically generated on 2026-12-12 (SHA-256 prefix `03d459a78089`, 100,000 rules) from the following open filter lists:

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
