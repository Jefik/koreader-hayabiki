# Design

A KOReader plugin that looks words up in Yomitan dictionaries (the original zips) and shows them in KOReader's own popup: common words first, frequency, pitch accent, working links.

## Files

The modules are in a folder of their own because `require` caches by name for all plugins, and names like `database` are common.

| File in `hayabiki.koplugin/hayabiki/` | Role |
|---|---|
| `importer.lua` | Yomitan zip to one SQLite file per dictionary |
| `database.lua` | Read-only queries on one of those files |
| `conjugation.lua` | Dictionary forms of a word with all their parts of speech |
| `renderer.lua` | HTML for the popup and for Anki, and the CSS |
| `lookup.lua` | Searches all dictionaries, groups by headword, sorts, caches |
| `memory.lua` | Gives the memory of closed popups back to the system |
| `manager.lua` | Menu, import job, downloads and updates |
| `headword.lua` | The title of the popup: furigana and tags, and the taps on them |
| `strokes.lua` | The large character of a kanji page: its stroke order, or plain |
| `furigana.lua` | Splits a reading over the kanji of a word |
| `updater.lua` | New versions of the plugin, from its GitHub repository |
| `autoupdate.lua` | When dictionaries are updated by themselves |
| `anki.lua` | Notes like Yomitan's in anki.koplugin |
| `../main.lua` | Plugin entry and the hooks into `ReaderDictionary` |

Every module except `manager.lua`, `autoupdate.lua`, `headword.lua`, `memory.lua` and `main.lua` works without KOReader's UI, so the specs can run it with KOReader's `luajit`. No globals, 4 spaces, LuaJIT (Lua 5.1), comments only for what the code cannot say.

## Constraints

- Kindle Paperwhite (11th generation): 512 MB of RAM shared with Amazon's software, slow ARMv7, FAT32 user storage (safe file names, no WAL). The import streams each bank and peaks at about 25 MB there (JMdict).
- The Kindle's user storage (FUSE) fails on files used after being deleted, which is what SQLite does with its temporary files. `importer.lua` replaces SQLite's `unlink` during the import and deletes them itself. Sorting in memory instead takes 93 MB with Jiten, and `/tmp` is a small RAM disk.
- lua-ljsqlite3: a blob read from a row is a raw pointer valid until the next `step`/`reset`; binding a blob **frees** the pointer passed in, so it must be malloc'd and not freed again. Integers come back as `int64_t` cdata: always `tonumber`.
- `ffi/zstd`: the caller frees the buffers of `zstd_compress` and `zstd_uncompress`.

## Data

`<koreader data>/data/hayabiki/` holds the zips the user drops and `db/*.db`. One database per dictionary, so deleting or updating one never touches the others. Built as `*.db.tmp` and renamed when complete.

### importer.lua

```lua
Importer.SCHEMA                                    -- integer; databases with another value are imported again
Importer.readIndex(zip_path)                       -- index.json as a table, or nil, err
Importer.import(zip_path, out_dir, progress)       -- db_path, or nil, err
-- progress(done, total) is called after each bank, and every 4 MB inside one (done is then fractional); returning false cancels (nil, "cancelled", nothing left behind)
Importer.baseTitle(title)                          -- without a date or version at its end
Importer.fileName(title)                           -- the database's name; the same title replaces it
```

A row without an expression takes its reading; one without either is skipped. Glossaries are stored as they come, in zstd blocks, and only parsed when shown. Eight old pitch dictionaries have a wrong CRC, which is let through.

Handles `term_bank_*` (v3, tolerating v1's plain glossaries), `term_meta_bank_*` (`freq` and `pitch`, skipping `ipa`), `kanji_bank_*` (readings, meanings, tags, strokes, grade, frequency and JLPT level) and the notes of `tag_bank_*`. Importing the same title again replaces it.

### database.lua

```lua
local db, err = Database.open(path)
db.info   -- { title, revision, schema, kinds = {term=bool, freq=bool, pitch=bool, kanji=bool}, has_rules = bool, counts = {term=, freq=, pitch=, kanji=},
          --   frequency_mode = "rank-based"|"occurrence-based"|nil, updatable = bool, index_url, download_url, author, attribution, description }
db:exists(term, rules)            -- true if a row has this expression or reading; rules is a bitmask, see below
db:rows(term, rules)              -- as find, without the glossaries: loadGlossary(row) reads one
db:find(term, rules)              -- rows matching by expression or reading, best score first:
    -- { expression, reading (= expression when the bank has ""), score, rules = "v5 vs", tags = "n uk", term_tags = "⭐ ichi",
    --   sequence, glossary = <decoded JSON array>, redirect = "挙句" or nil (row that is only "⟶ link") }
db:frequencies(expression, reading) -- { {value=12343, display="12343"}, {value=69748, display="69748㋕"} } in the bank's order; rows without a reading apply to all
db:pitches(expression, reading)   -- { {position=4, nasal={}, devoice={}, tags={}} }; position is a number, or the "HLLH" string when it has more than one drop
db:tags(names)                    -- { { name = "⭐", category = "popular", position = -10, notes = "high priority term" } }
db:kanji(character)               -- { on = "ビョウ", kun = "ねこ", tags = "jouyou", meanings = { "cat" }, stats = { strokes = 11, grade = 8, freq = 1702 } }, or nil
db:close()
```

Rules bitmask, as in japanese.koplugin's deinflector: v1 0x01, v5 0x02 (also v5x subtypes), vs 0x04, vk 0x08, vz 0x0A, adj-i 0x10. `rules` nil or 0 accepts every row; otherwise the row's own rules must share a bit, except in dictionaries that have no rules at all (`has_rules` false).

### renderer.lua

`page` is what `lookup.lua` builds: `expression`, `reading`, `frequencies` and `pitches` (`{ title, items }` per dictionary), `entries` (`{ title, rows }` per dictionary) and `target`, another page shown under the link when every row is a redirect. The page of a kanji has `kanji` (one item per dictionary) and no entries. Its parts follow Yomitan's order, but the meanings go beside the diagram, which would otherwise fill the first screen.

The diagrams come from the KanjiStrokeOrders font, which Yomitan bundles and the download menu fetches from a fixed commit of its repository to `<koreader data>/data/hayabiki/kanji-stroke-orders.ttf` (copying it there by hand works too). `strokes.lua` draws the one glyph with FreeType, which reads it from the file, and passes it to MuPDF as an image inside the HTML: naming the font in the CSS would load its 18 MB. Without the font, or for a character it lacks, KOReader's own text widget draws the plain character, in its Japanese form.

The popup shows the same HTML Anki gets, laid out as Yomitan's `display-generator.js` and `display.css` do: the title (`headword.lua`) has the word with furigana and the tags of its rows, then come a box per frequency dictionary, a line per pitch dictionary, and each definition under its tags. As with Yomitan's "compact tags", the part of speech appears only when it changes; the number of the sense, which JMdict also gives as a tag, is left to the list. Colours are Yomitan's on colour screens and one dark grey on the others, where they would be too light for the white text. The tags are links, `hayabiki:note?<text>`, to what the dictionary says of them. When the title has no furigana (option off) and no pitch line has the reading, it gets a line of its own. `Renderer.options` is the `popup` table of the settings; none of it changes the Anki notes. MuPDF draws it: basic CSS, no scripts, no flexbox, sizes in `em`. Inline text cannot have a background, so tags are table cells, wrapped by an estimate of their width. KOReader's bundled MuPDF loads the 16 MB CJK font again for each script on a page (kanji, hiragana, katakana, symbols) and for each language. `Renderer.nameFonts` puts every CJK text in a font named by `@font-face`, which loads it once: on a Kindle a popup went from about 110 to 20 MB and from 2.3 to 1 s. Symbols that neither bundled font has are replaced by similar ones, because looking for them loads the other fonts too.

Links (`?query=挙句&wildcards=off`) become `bword://挙句`, which KOReader follows as a lookup.

## Lookup

KOReader calls `ReaderDictionary:rawSdcv(words, dict_names)`; `words` are the selected text and its deinflections. The plugin answers for its own dictionary name, passes the other names to sdcv, and skips sdcv when there are none. Results stay aligned with `words`, `{}` for misses. When `dict_names` is nil the caller is japanese.koplugin choosing the longest word: only the last hit matters, so the search goes backwards and stops there.

After the pages of the word come those of the shorter ones it begins with (`Lookup:shorter`), as Yomitan's `_getAlgorithmDeinflections` does: the text loses its last character until none is left, and each part is deinflected and looked up. A word already found is not repeated, there are 32 pages at most, and the pages of single kanji are left out, since a tap on the kanji opens them. Only this plugin's dictionaries do it: sdcv would have to look every part up.

A word in kana can have dozens of pages, so a search reads only what sorts them. `Lookup:load` reads the glossaries, tags, frequencies and pitches of a page when it is shown or another plugin asks for them. On a Kindle the shorter words take 30 to 240 ms.

Order of the pages of one candidate: values of the chosen frequency dictionary (lowest first, then the next ones, missing last; highest first when occurrence-based), dictionary order, score, longer expression, more rows.

## Hooks

- `rawSdcv`: see Lookup. StarDict dictionaries with the same title as one of ours, dates aside, are left out, and ours take the place of the first one in the book's order. The part of speech of each deinflected word comes from recording the calls to japanese.koplugin's deinflector: the list KOReader looks up ends with its results, in order.
- `onCloseWidget` of the popup: `memory.lua` trims the heap half a second later, as malloctrim.koplugin does, and leaves it to that plugin when it is there.
- `deinflectVerbatim`: replaced by `conjugation.lua`. The original keeps one path per word, often with the wrong part of speech (来た as ichidan), and which one depends on the order of `pairs()`.
- `showDict`: pages are only rendered here, after KOReader's cleaning of the results.
- `changeDictionary`: puts the real dictionaries' names in the title bar.
- `DictQuickLookup.init` and `onTap`: `headword.lua` paints the title and shows the notes of its tags on a tap. The word is 1.8 times the text and its furigana half of that, placed by the em box of the kanji instead of the line height of the font. A word too wide for its line shrinks, and below 22 falls back to KOReader's `reading【word】`; the title is as high as the tallest word of the popup needs. Kanji with a page have a dashed underline, as in Yomitan. The page of a kanji has only its tags in the title, since the drawing below shows it larger.
- `onHtmlDictionaryLinkTapped`: `hayabiki:note?` links show their text.
- `AnkiNote.load_extensions` of anki.koplugin: adds `anki.lua` after the extensions the user enabled. It leaves the notes of other dictionaries alone.
- A stub `.ifo` with no index in `data/dict/hayabiki/`, written after the first import and put first in KOReader's saved order: sdcv skips it and KOReader lists it, so order, switch and per-book settings work as for any dictionary.

Results carry a `hayabiki` field for other plugins: `{ dictionary, expression, reading, frequencies, pitches, conjugation, glossary() }`. `frequencies` and `pitches` are read on first use, so `pairs()` does not list them.

## Updates

Dictionaries update by themselves (`autoupdate.lua`), unless `auto_update` is false. It tries a few seconds after a book is opened or closed (the plugin starts again), KOReader's `NetworkConnected`, and waking up, when Wi-Fi may come back without that event; it stops at once if there is no connection, on mobile data, below 20% of battery or 300 MB of space. Each enabled dictionary is checked every 14 days (`settings.checked`), since JMdict has a new version almost every day and takes 16 MB and 162 s on a Kindle. The zip goes to `updates/` at once, because Wi-Fi is often on for a few minutes only, and waits in `settings.pending` until no book is open, or three days. It is imported in `updates/` too and moved over the old database with no popup open and the files closed. A failed check is repeated after an hour, a failed download after a day, and a lost connection the next time there is one. The plugin itself is never updated without asking.

`Check for updates` reads `version` from `_meta.lua` in the main branch and, when it is newer, downloads the branch's zip, checks that every Lua file of `hayabiki.koplugin` parses, and swaps the folders. So a push reaches users only when it raises that version. KOReader does not verify HTTPS certificates, in its own updates either.
