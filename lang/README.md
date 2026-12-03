# Languages / Bahasa

Each file in this folder is one interface language: `<code>.json` (for example `en.json`, `id.json`, `ja.json`, `pt-BR.json`).
TalkCraft scans this folder, so a new language appears in the language menu (top right) after you press the rescan button
(or restart the app). Default language: **English**. The choice is remembered in `data\settings.json`.

## Add a language
1. Copy `en.json` to `<code>.json` (the code is a 2-3 letter language code, optionally with a region: `fr`, `es`, `pt-BR`).
2. Edit the `_meta` block: `name` (English name), `native` (name shown in the menu), `dir` (`ltr` or `rtl`).
3. Translate the values only. Never change the keys (left side).
4. Press the rescan button in the app. Missing keys automatically fall back to English.

## Rules
- Keep placeholders such as `{name}`, `{err}`, `{sec}` exactly as written (you may move them inside the sentence).
- Some values contain simple HTML (`<b>`, `<code>`, `<br>`). Keep the tags.
- Save as UTF-8. Invalid JSON files are skipped and logged in `data\logs\server.log`.
- `chat.sysDefault` is the default system prompt (the persona) for that language; it is only applied if you have not edited the prompt box.
- Messages that come straight from the server or from llama.cpp (some error details) are not translated.
