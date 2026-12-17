#!/usr/bin/env python3
"""Builds the Ukrainian typing model and its sidecars for HEXKeyboard/TypingModel:

    python3 -I scripts/build-ukrainian-model.py <workdir> HEXKeyboard/TypingModel/uk.hextm

writes uk.hextm (HXTM v3, build-typing-model.py's write_model), uk.validb (packed by
pack-valid-words.py) and uk.capitals beside it. Needs `hunspell` on PATH (or HUNSPELL=<path>).

Ukrainian has no Google Books counts. Its words and word pairs come from six Leipzig Corpora
Collection downloads (UK_INPUTS: news 2022-2024, newscrawl 2018, web 2019, Wikipedia 2021, about
6M sentences; CC BY 4.0, the downloads only), kept only where LibreOffice's uk_UA Hunspell
dictionary (dict_uk, MPL 1.1) accepts the word in lowercase or with a capital, so Russian
sentences and typos in the news never become words. Every apostrophe between two letters (' ’ ‘ `
ʼ) is read as U+02BC, the letter iOS 27's Ukrainian keyboard types and the model spells
(\"мʼясо\", \"обʼєкт\"); the keyboard reads it as an apostrophe, never typed, as English's '.
A pair may span a comma (\"знаю, що\" is typed \"знаю що\"); a hyphenated token (\"будь-який\")
is no word and breaks pairs. ґ's base is г and ї's і, so both are read from those keys (before iOS
27 they are held there); й is its own key.

uk.capitals counts case in the same sentences, each sentence's first word left out, with
build-capitals.py's rules: a model word capitalised at least half of its 40 or more uses, held at
94% unless 98% or the dictionary lacks it in lowercase; a word outside the model capitalised 90% of
the time, three letters or more and once per million words, that the dictionary accepts
capitalised (\"Харків\", \"Тарас\"). uk.validb: the dictionary's other words the corpus uses twice.
Every input is pinned by size and SHA-256; every stage is cached in <workdir>.
"""
import collections, hashlib, math, multiprocessing, os, re, runpy, subprocess, sys, tarfile, unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
BUILDER = runpy.run_path(str(HERE / "build-typing-model.py"))
PACK = runpy.run_path(str(HERE / "pack-valid-words.py"))

LEIPZIG = "https://downloads.wortschatz-leipzig.de/corpora/"
DICT = "https://raw.githubusercontent.com/LibreOffice/dictionaries/589a31b2c7e8a592270012e111a51a80d0176f6e/uk_UA/"
# File in <workdir>: URL, bytes, SHA-256 (fetched 2026-12-17).
UK_INPUTS = {
    "ukr_news_2022_1M.tar.gz": (LEIPZIG + "ukr_news_2022_1M.tar.gz", 206003391,
                                "a70aa5d7a363e7fab70fd731090181a80476685c343a2dce4cb8a5ec778b9707"),
    "ukr_news_2023_1M.tar.gz": (LEIPZIG + "ukr_news_2023_1M.tar.gz", 211719056,
                                "0901bff8b3fdb3a8c657137754b4214b8ea6f241572d3ff9b2ae718487412383"),
    "ukr_news_2024_1M.tar.gz": (LEIPZIG + "ukr_news_2024_1M.tar.gz", 216049271,
                                "b3a5436a0f44c891f8beb71c1d7a2b0c038dafe25d4705b35fe378cb698fbb0d"),
    "ukr_newscrawl_2018_1M.tar.gz": (LEIPZIG + "ukr_newscrawl_2018_1M.tar.gz", 225919426,
                                     "f7ac7122a35fc287cb0d8cb550ac68dccc59de8d91d81518a36a19d14cf723bd"),
    "ukr-ua_web_2019_1M.tar.gz": (LEIPZIG + "ukr-ua_web_2019_1M.tar.gz", 238998905,
                                  "b3e5f2c6cc3cb5b5c0e13a380ef3694a68a259f440b9550edb453fb076db6d18"),
    "ukr_wikipedia_2021_1M.tar.gz": (LEIPZIG + "ukr_wikipedia_2021_1M.tar.gz", 217421678,
                                     "399f29325400856db24b596bf1b9c67189f0989244662f800cd77fb56afc7d80"),
}
DICT_INPUTS = {
    "uk_UA.dic": (DICT + "uk_UA.dic", 8919324, "2e5a9e67be63bdb089b3459addb5d71113319d13768e277bcae20f3cc1ad5a93"),
    "uk_UA.aff": (DICT + "uk_UA.aff", 211759, "2219dd15e9802adebc45722c60943b1472640260491af38dd3e43b07e75585e6"),
}
APOSTROPHE = "\u02bc"
LETTERS = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"
WORD = re.compile(f"[{LETTERS}]+(?:{APOSTROPHE}[{LETTERS}]+)*")
TOKEN = re.compile(r"[\w-]+|[^\w\s]")
APOSTROPHES = re.compile(r"(?<=[^\W\d_])['\u2019\u2018`\u02bc](?=[^\W\d_])")
MAX_WORDS = 150_000
MIN_PAIR = 5
# build-capitals.py's thresholds.
MIN_TOTAL, SOMETIMES, NAME_SHARE, NAME_PER_MILLION, ALWAYS_IN_MODEL, HELD = 40, 50, 90, 1, 98, 94


def fetched(name, work, table):
    url, size, digest = table[name]
    path = Path(work) / name
    BUILDER["fetch"](url, str(path))
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    if path.stat().st_size != size or h.hexdigest() != digest:
        sys.exit(f"{path}: {path.stat().st_size} bytes, SHA-256 {h.hexdigest()}; expected {size}, {digest}")
    return path


def sentences(path):
    with tarfile.open(path) as t:
        member = next(m for m in t.getmembers() if m.name.endswith("-sentences.txt"))
        for raw in t.extractfile(member):
            line = raw.decode("utf-8", "replace").rstrip("\n")
            text = line.split("\t", 1)[1] if "\t" in line else line
            yield APOSTROPHES.sub(APOSTROPHE, unicodedata.normalize("NFC", text))


def words_of(text):
    """The sentence's tokens as (lowercase word or None, as written): None for punctuation other
    than a comma after a word, and for tokens that are no plain word."""
    out = []
    for t in TOKEN.findall(text):
        if t == ",":
            if out and out[-1][0]:
                continue
            out.append((None, t))
            continue
        low = t.lower()
        out.append((low if WORD.fullmatch(low) else None, t))
    return out


def count_words(path):
    words, lower, capital = collections.Counter(), collections.Counter(), collections.Counter()
    for text in sentences(path):
        for k, (w, t) in enumerate(words_of(text)):
            if not w:
                continue
            words[w] += 1
            if k == 0:
                continue
            if t == w:
                lower[w] += 1
            elif t[0].isupper() and t[1:] == w[1:]:
                capital[w] += 1
    return words, lower, capital


VOCAB = {}


def init_vocab(words):
    global VOCAB
    VOCAB = {w: i for i, w in enumerate(words)}


def count_pairs(path):
    pairs = collections.Counter()
    for text in sentences(path):
        prev = None
        for w, _ in words_of(text):
            i = VOCAB.get(w) if w else None
            if i is not None and prev is not None:
                pairs[prev * 1_000_000 + i] += 1
            prev = i
    return pairs


def accepted(words, work):
    """The words Hunspell uk_UA accepts as given."""
    hunspell = os.environ.get("HUNSPELL", "hunspell")
    for name in DICT_INPUTS:
        fetched(name, work, DICT_INPUTS)
    out = subprocess.run([hunspell, "-d", str(Path(work) / "uk_UA"), "-G"], input="\n".join(words) + "\n",
                         capture_output=True, text=True, check=True).stdout
    return set(out.split("\n")) & set(words)


def capitalised(w):
    return w[:1].upper() + w[1:]


def main(work, out_path):
    work, out_path = Path(work), Path(out_path)
    work.mkdir(parents=True, exist_ok=True)
    paths = [fetched(name, work, UK_INPUTS) for name in UK_INPUTS]
    cache = work / "uk-words.tsv"
    if not cache.exists():
        with multiprocessing.Pool(len(paths)) as pool:
            parts = pool.map(count_words, paths)
        words, lower, capital = collections.Counter(), collections.Counter(), collections.Counter()
        for a, b, c in parts:
            words.update(a), lower.update(b), capital.update(c)
        with open(str(cache) + ".part", "w", encoding="utf-8") as f:
            for w in sorted(words):
                f.write(f"{w}\t{words[w]}\t{lower[w]}\t{capital[w]}\n")
        os.replace(str(cache) + ".part", cache)
    words, lower, capital = {}, {}, {}
    for line in open(cache, encoding="utf-8"):
        w, n, lo, ca = line.rstrip("\n").split("\t")
        words[w], lower[w], capital[w] = int(n), int(lo), int(ca)
    total = sum(words.values())
    seen = [w for w in words if words[w] >= 2]
    as_lower = accepted(seen, work)
    as_capital = {w.lower() for w in accepted([capitalised(w) for w in seen if w not in as_lower], work)}
    listed = {w: words[w] for w in seen if w in as_lower or w in as_capital}
    kept = sorted(listed, key=lambda w: (-listed[w], w))[:MAX_WORDS]
    vocab = {w: listed[w] for w in kept}
    print(f"uk: {total:,} words counted, {len(words):,} distinct, {len(listed):,} the dictionary accepts, "
          f"{len(kept):,} kept", flush=True)

    with multiprocessing.Pool(len(paths), initializer=init_vocab, initargs=(kept,)) as pool:
        parts = pool.map(count_pairs, paths)
    pairs = collections.Counter()
    for p in parts:
        pairs.update(p)
    by_text = {(kept[k // 1_000_000] + " " + kept[k % 1_000_000]).encode("utf-8"): c for k, c in pairs.items()}
    # ґ and ї are read from г and і (NFD gives ї's); й, whose NFD is и and a breve, has its own key.
    BUILDER["BASES"].update({"ґ": "г", "й": "й"})
    BUILDER["write_model"]("uk", vocab, total, by_text, str(out_path), MIN_PAIR)

    stem = out_path.with_suffix("")
    valid = sorted((w for w in listed if w not in vocab), key=lambda w: w.encode("utf-8"))
    data = PACK["pack"]([w.encode("utf-8") for w in valid])
    assert PACK["unpack"](data) == [w.encode("utf-8") for w in valid]
    stem.with_suffix(".validb").write_bytes(data)
    print(f"{stem}.validb: {len(valid):,} words outside the model, {len(data):,} bytes")

    rows = []
    for w in words:
        lo, ca = lower[w], capital[w]
        n = lo + ca
        if len(w) < 2 or n < MIN_TOTAL:
            continue
        share = (200 * ca + n) // (2 * n)
        if w in vocab:
            if share < SOMETIMES:
                continue
            if share < ALWAYS_IN_MODEL:
                share = min(share, HELD)
        elif len(w) < 3 or share < NAME_SHARE or n * 1_000_000 < NAME_PER_MILLION * total or w not in as_capital:
            continue
        if w in as_lower:
            share = min(share, HELD)
        rows.append((w, share))
    rows.sort(key=lambda r: r[0].encode("utf-8"))
    text = "".join(f"{w}\t{s}\n" for w, s in rows).encode("utf-8")
    stem.with_suffix(".capitals").write_bytes(text)
    inside = sum(w in vocab for w, _ in rows)
    print(f"{stem}.capitals: {len(rows):,} words ({inside:,} in the model, {len(rows) - inside:,} names outside it), "
          f"{len(text):,} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
