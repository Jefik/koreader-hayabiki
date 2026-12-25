# koreader-hayabiki

Hayabiki (早引き, quick lookup) is a KOReader plugin that looks words up in Yomitan dictionaries, straight from their zips. It uses KOReader's own dictionary popup, with a layout inspired by Yomitan's: furigana, tags, frequency and pitch accent.

The same entry, 煮る, after holding 煮て in a book, in the JMdict that KOReader offers and in Hayabiki with JMdict, Jiten and a pitch accent dictionary:

| Without Hayabiki | With Hayabiki |
|---|---|
| <img src="docs/images/without.png" alt="KOReader's popup for 煮る, plain text" width="400"> | <img src="docs/images/with.png" alt="Hayabiki's popup for 煮る, with furigana, tags, frequency, pitch accent and links" width="400"> |

- **Common words first:** 幼馴染 opens on おさななじみ, not on おさなじみ. The order is Yomitan's: frequency (from the dictionary you choose), then the dictionary's own score.
- **Shorter words too:** after 部屋番号 come 部屋 and 部, as in Yomitan, without selecting again.
- **Tags as in Yomitan:** ★ for common words, part of speech, dictionary. In colour on colour screens.
- **Links work:** tapping a reference opens it, and an entry that only points to another one shows that one's definition too.
- **Conjugated words** are checked against the part of speech, so fewer wrong matches, and the conjugation is named under the word, as in Yomitan: 考えられない is "potential or passive « negative".
- **Kanji:** a tap on a kanji of the word at the top opens its page: the kanji in large, with its stroke order if you download it, meanings, readings and statistics. Selecting a single kanji in the book adds it as a last page.
- **Anki notes like Yomitan's**, with nothing else to install (see below).
- **Light:** it reads a database instead of starting `sdcv` for each word, and loads the Japanese font once. On a Kindle Paperwhite (11th generation) a popup takes about 1 s and 20 MB, instead of about 2 s and up to 100 MB. The memory goes back to the system when the popup closes, whatever the dictionary; for that it changes two of glibc's malloc settings for the whole of KOReader.

Tap the tags to see what they mean:

<img src="docs/images/note.png" alt="Notes of the tags of 猫" width="420">

The page of a kanji, with KANJIDIC and `Stroke order` downloaded:

<img src="docs/images/kanji.png" alt="Page of 憶 with its stroke order, meanings and readings" width="420">

It is made for Japanese and tested with it. Dictionaries of other languages in the same format should work, without conjugation.

## Install

1. Copy `hayabiki.koplugin` to `koreader/plugins/` (`/mnt/us/koreader/plugins/` on a Kindle) and restart KOReader.
2. In the search menu (magnifying glass), open `Japanese dictionary (Hayabiki)`, at the end, then `Dictionaries`:
   - `Download` lists them by type: JMdict and Jitendex (words), JMnedict (names), KANJIDIC and stroke order (kanji), Jiten and JPDB (frequency) and Wadoku (pitch accent), each from its own site. JMdict and Jiten are enough to start.
   - Or use a Yomitan zip you already have: copy it to `koreader/data/hayabiki/` and choose `Import dictionaries`, or pick it from any folder with `Choose file`.

Keep KOReader's Japanese support plugin on: it finds the word under your finger and undoes conjugations. Your StarDict dictionaries keep working, after these. One that you also have here (JMdict, JMnedict) is skipped, so nothing appears twice.

Holding a dictionary in that list shows its details and deletes it. `Stroke order` is deleted by tapping it again in `Download`.

## Options

Also in `Japanese dictionary (Hayabiki)`:

- `Popup`: furigana, tags, frequency, pitch accent (line and number, number, or off), JMdict's table of other forms, and compact definitions (the translations of a sense in one line). Hold one for an explanation.
- `Sort by frequency`: which frequency dictionary puts common words first.
- `Check for updates`: of the dictionaries, from the address in each zip, and of the plugin, from this repo.
- `Update dictionaries automatically`, on by default: every two weeks, only when Wi-Fi is already on (it never turns it on, nor uses mobile data). New versions are downloaded in the background and imported once the book is closed, or after three days with it open.

<img src="docs/images/options.png" alt="Options of the popup" width="420">

## Anki

With [anki.koplugin](https://github.com/Ajatt-Tools/anki.koplugin) installed, `Add to Anki` makes the same notes as Yomitan: furigana, glossary, and the sentence of the book even after following a link go to the fields of that plugin's profile, and the rest to `Reading`, `Sort` (dictionary form), `Query` (text in the book) and `Pitch`. Hold `Anki notes like Yomitan's` in the menu to change those names, or turn it off.

Other plugins can read the same data from the `hayabiki` field of a dictionary result.

## Development

`KOREADER_DIR=<KOReader's folder> spec/run.sh` runs the tests with KOReader's own `luajit`. How it works: [docs/DESIGN.md](docs/DESIGN.md).

## Licence

AGPL-3.0, as KOReader. No dictionary or font is included; the download menu shows the source and licence of each.
