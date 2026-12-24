#!/usr/bin/env python3
"""Builds the Ukrainian typing model and its sidecars for HEXKeyboard/TypingModel:

    python3 -m venv /tmp/venv && /tmp/venv/bin/pip install pyarrow numpy
    /tmp/venv/bin/python -I scripts/build-ukrainian-model.py <workdir> HEXKeyboard/TypingModel/uk.hextm

writes uk.hextm (HXTM v3, build-typing-model.py's write_model), uk.validb (packed by
pack-valid-words.py) and uk.capitals beside it. Needs `hunspell` on PATH (or HUNSPELL=<path>),
about 5 GB in <workdir> and 12 GB of memory with six WORKERS.

Ukrainian has no Google Books counts. Its words and word pairs come from one pinned shard of
FineWeb-2's Ukrainian web text (SHARD, about 690M words; ODC-By 1.0), kept only where LibreOffice's
uk_UA Hunspell dictionary (dict_uk, MPL 1.1) accepts the word in lowercase or with a capital, so
Russian sentences and typos never become words, or where uk-extra-words.tsv beside this script lists
it: everyday words that dictionary leaves out. Lines where people talk to each other (one word in 20
or more is "я", "ти" or a form of them) count TALK_WEIGHT times: a keyboard types messages, not news.
Pages of tatoeba.org are skipped, as the typing replays are made of its sentences.

Every apostrophe between two letters (' ’ ‘ ` ʼ) is read as U+02BC, the letter iOS 27's Ukrainian
keyboard types and the model spells ("мʼясо", "обʼєкт"); the keyboard reads it as an apostrophe,
never typed, as English's '. A pair may span a comma ("знаю, що" is typed "знаю що"); a hyphenated
token ("будь-який") is no word and breaks pairs. ґ's base is г and ї's і, so both are read from
those keys (before iOS 27 they are held there); й is its own key.

uk.hextm keeps the MAX_WORDS likeliest words, and less likely ones used MIN_HELD times that are
spelled with ʼ, ї or ґ: typed without holding a key they are no word, so only the model can fix them
("підіжджаю" is "підʼїжджаю"). Its word pairs fill the rest of MAX_BYTES.

uk.capitals counts case in the same text, each sentence's first word left out, with
build-capitals.py's rules: a model word capitalised at least half of its MIN_TOTAL or more uses, held
at 94% unless 98%, or 90% where the dictionary has it only with a capital; a word outside the model capitalised 90%
of the time, three letters or more, that the dictionary accepts capitalised
("Харків", "Тарас"). uk.validb: the other accepted words the text uses twice, and those of
the first uk.validb (EARLIER; six Leipzig Corpora Collection downloads, CC BY 4.0, the same
dictionary), so no word Hex once knew is lost.
Every input is pinned by size and SHA-256; the counts are cached in <workdir>.
"""
import array, collections, hashlib, math, multiprocessing, os, pickle, re, runpy, subprocess, sys, unicodedata
from pathlib import Path

HERE = Path(__file__).resolve().parent
BUILDER = runpy.run_path(str(HERE / "build-typing-model.py"))
PACK = runpy.run_path(str(HERE / "pack-valid-words.py"))

SHARD = "fineweb2-ukr_Cyrl-004_00003.parquet"
DICT = "https://raw.githubusercontent.com/LibreOffice/dictionaries/589a31b2c7e8a592270012e111a51a80d0176f6e/uk_UA/"
EARLIER = "uk-leipzig.validb"
# File in <workdir>: URL, bytes, SHA-256 (fetched 2026-12-24; the dictionary 2026-12-17).
UK_INPUTS = {
    SHARD: ("https://huggingface.co/datasets/HuggingFaceFW/fineweb-2/resolve/"
            "af9c13333eb981300149d5ca60a8e9d659b276b9/data/ukr_Cyrl/train/004_00003.parquet", 3282311288,
            "7f6ba920c0ec17115f98f07ef878be10beecce3fc274faecdf51625d9851083b"),
    EARLIER: ("https://raw.githubusercontent.com/oleksandr-oksenenko/hex/17429c27d6a864c9d3682bd1882b0ea5b9d14692/"
              "ios/HEXKeyboard/TypingModel/uk.validb", 965138,
              "a73fced5d990042fb1a84ffa68a9630edca2185a7fd20affeb226036fa34b7f1"),
}
DICT_INPUTS = {
    "uk_UA.dic": (DICT + "uk_UA.dic", 8919324, "2e5a9e67be63bdb089b3459addb5d71113319d13768e277bcae20f3cc1ad5a93"),
    "uk_UA.aff": (DICT + "uk_UA.aff", 211759, "2219dd15e9802adebc45722c60943b1472640260491af38dd3e43b07e75585e6"),
}
EXTRA_WORDS = HERE / "uk-extra-words.tsv"
TIER_COST = {**BUILDER["TIER_COST"], "4": 15.0}   # nats
APOSTROPHE = "ʼ"
HELD_LETTERS = set("ʼїґ")
LETTERS = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя"
WORD = re.compile(f"[{LETTERS}]+(?:{APOSTROPHE}[{LETTERS}]+)*")
TOKEN = re.compile(r"[\w-]+|[^\w\s]")
APOSTROPHES = re.compile(r"(?<=[^\W\d_])['’‘`ʼ](?=[^\W\d_])")
SENTENCE_END = re.compile(r"(?<=[.!?…])\s+")
TALK = set("я мене мені мною ти тебе тобі тобою твій твоя твоє твої".split())
TALK_WEIGHT = 10
WORKERS = int(os.environ.get("WORKERS", "6"))
ROW_GROUPS = 64            # of the shard per job
MAX_WORDS, MAX_BYTES = 200_000, 6_000_000
MIN_PAIR = MIN_HELD = 20
# build-capitals.py's thresholds, and the share from which Hex takes a word for a name
# (`HexOwnWords.nameShare`).
MIN_TOTAL, SOMETIMES, NAME_SHARE, ALWAYS_IN_MODEL, HELD, NAME = 40, 50, 90, 98, 94, 95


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


def lines(path, first, last):
    """Each line of the shard's row groups first..<last as (is talk, its sentences' tokens)."""
    import pyarrow.parquet as pq
    shard = pq.ParquetFile(path)
    for group in range(first, min(last, shard.num_row_groups)):
        table = shard.read_row_group(group, columns=["text", "url"])
        for text, url in zip(table.column("text").to_pylist(), table.column("url").to_pylist()):
            if "tatoeba." in url:
                continue
            # U+0301 marks stress in reference texts; no one types it.
            text = APOSTROPHES.sub(APOSTROPHE, unicodedata.normalize("NFC", text).replace("́", ""))
            for line in text.split("\n"):
                sentences = [t for t in map(TOKEN.findall, SENTENCE_END.split(line)) if len(t) >= 2]
                count = sum(map(len, sentences))
                if count:
                    talk = sum(t.lower() in TALK for s in sentences for t in s)
                    yield talk * 20 >= count, sentences


def count_words(job):
    """Pickles the job's tokens as written: [prose, talk] x [first in a sentence, later]."""
    path, first, out = job
    counts = [[collections.Counter(), collections.Counter()] for _ in range(2)]
    for talk, sentences in lines(path, first, first + ROW_GROUPS):
        for tokens in sentences:
            counts[talk][0][tokens[0]] += 1
            counts[talk][1].update(tokens[1:])
    with open(out, "wb") as f:
        pickle.dump(counts, f)
    return out


def word_counts(path, jobs, work):
    """word -> (uses in prose, in talk, lowercase and capitalised uses after a sentence's first word)."""
    cache = work / "uk-words.tsv"
    if not cache.exists():
        with multiprocessing.Pool(WORKERS, maxtasksperchild=2) as pool:
            parts = pool.map(count_words, [(path, first, str(work / f"words-{first:05d}.pkl")) for first in jobs], 1)
        rows = collections.defaultdict(lambda: [0, 0, 0, 0])
        for part in parts:
            with open(part, "rb") as f:
                counts = pickle.load(f)
            for talk in range(2):
                for later in range(2):
                    for token, n in counts[talk][later].items():
                        low = token.lower()
                        if not WORD.fullmatch(low):
                            continue
                        row = rows[low]
                        row[talk] += n
                        if later and token == low:
                            row[2] += n
                        elif later and token[0].isupper() and token[1:] == low[1:]:
                            row[3] += n
            os.remove(part)
        with open(str(cache) + ".part", "w", encoding="utf-8") as f:
            for w in sorted(rows):
                f.write(w + "\t" + "\t".join(map(str, rows[w])) + "\n")
        os.replace(str(cache) + ".part", cache)
    counts = {}
    for line in open(cache, encoding="utf-8"):
        w, *row = line.rstrip("\n").split("\t")
        counts[w] = tuple(map(int, row))
    return counts


VOCAB = {}


def init_vocab(words):
    global VOCAB
    VOCAB = {w: i for i, w in enumerate(words)}


def count_pairs(job):
    """Saves the job's pairs (first x MAX_WORDS x 2 + second), sorted, with their weighted counts."""
    import numpy as np
    path, first, out = job
    size = 2 * MAX_WORDS
    kinds = [array.array("q"), array.array("q")]
    for talk, sentences in lines(path, first, first + ROW_GROUPS):
        pairs = kinds[talk]
        for tokens in sentences:
            prev = None
            for t in tokens:
                if t == ",":
                    continue
                i = VOCAB.get(t.lower())
                if i is not None and prev is not None:
                    pairs.append(prev * size + i)
                prev = i
    keys, counts = [], []
    for talk, pairs in enumerate(kinds):
        k, n = np.unique(np.frombuffer(pairs, dtype=np.int64), return_counts=True)
        keys.append(k)
        counts.append(n * (TALK_WEIGHT if talk else 1))
    keys, at = np.unique(np.concatenate(keys), return_inverse=True)
    np.savez(out, keys=keys, counts=np.bincount(at, np.concatenate(counts), len(keys)).astype(np.int64))
    return out


def pair_counts(path, jobs, work, words):
    """"first second" (UTF-8) -> weighted count, for pairs of `words` counted MIN_PAIR times."""
    import numpy as np
    with multiprocessing.Pool(WORKERS, initializer=init_vocab, initargs=(words,)) as pool:
        parts = pool.map(count_pairs, [(path, first, str(work / f"pairs-{first:05d}.npz")) for first in jobs], 1)
    loaded = []
    for part in parts:
        with np.load(part) as f:
            loaded.append((f["keys"], f["counts"]))
        os.remove(part)
    size, pairs = 2 * MAX_WORDS, {}
    # A band of first words at a time, so the parts never have to be sorted together.
    bands = np.linspace(0, len(words), 17).astype(np.int64) * size
    for lo, hi in zip(bands, bands[1:]):
        cut = [(k[slice(*np.searchsorted(k, (lo, hi)))], n[slice(*np.searchsorted(k, (lo, hi)))]) for k, n in loaded]
        keys, at = np.unique(np.concatenate([k for k, _ in cut]), return_inverse=True)
        counts = np.bincount(at, np.concatenate([n for _, n in cut]), len(keys)).astype(np.int64)
        often = counts >= MIN_PAIR
        for k, n in zip(keys[often].tolist(), counts[often].tolist()):
            pairs[f"{words[k // size]} {words[k % size]}".encode("utf-8")] = n
    return pairs


def hunspell(job):
    words, dictionary = job
    out = subprocess.run([os.environ.get("HUNSPELL", "hunspell"), "-d", dictionary, "-G"], input="\n".join(words) + "\n",
                         capture_output=True, text=True, check=True).stdout
    return set(out.split("\n")) & set(words)


def accepted(words, work):
    """The words Hunspell uk_UA accepts as given."""
    with multiprocessing.Pool(WORKERS) as pool:
        return set().union(*pool.map(hunspell, [(words[i::WORKERS], str(work / "uk_UA")) for i in range(WORKERS)]))


def extra_words():
    """uk-extra-words.tsv: word -> its tier's cost in nats, or None to count it as the text does."""
    words = {}
    for line in open(EXTRA_WORDS, encoding="utf-8"):
        line = line.rstrip("\n")
        if line and not line.startswith("#"):
            word, _, tier = line.partition("\t")
            assert WORD.fullmatch(word) and word not in words, line
            words[word] = TIER_COST[tier] if tier else None
    return words


def capitalised(w):
    return w[:1].upper() + w[1:]


def main(work, out_path):
    work, out_path = Path(work).resolve(), Path(out_path)
    work.mkdir(parents=True, exist_ok=True)
    for table in (UK_INPUTS, DICT_INPUTS):
        for name in table:
            fetched(name, work, table)
    import pyarrow.parquet as pq
    shard = str(work / SHARD)
    jobs = range(0, pq.ParquetFile(shard).num_row_groups, ROW_GROUPS)
    counts = word_counts(shard, jobs, work)
    weighted = {w: prose + TALK_WEIGHT * talk for w, (prose, talk, _, _) in counts.items()}
    total, plain_total = sum(weighted.values()), sum(c[0] + c[1] for c in counts.values())

    seen = [w for w, c in counts.items() if c[0] + c[1] >= 2]
    as_lower = accepted(seen, work)
    as_capital = {w.lower() for w in accepted([capitalised(w) for w in seen if w not in as_lower], work)}
    listed = {w: weighted[w] for w in seen if w in as_lower or w in as_capital}
    known = len(listed)
    extra = extra_words()
    for w, tier in extra.items():
        listed[w] = max(weighted.get(w, 1), round(total * math.exp(-tier)) if tier else 1)
        as_lower.add(w)
    ranked = sorted(listed, key=lambda w: (-listed[w], w))
    kept = ranked[:MAX_WORDS] + [w for w in ranked[MAX_WORDS:] if listed[w] >= MIN_HELD and not HELD_LETTERS.isdisjoint(w)]
    vocab = {w: listed[w] for w in kept}
    print(f"uk: {plain_total:,} words counted ({total:,} with talk x{TALK_WEIGHT}), {len(counts):,} distinct, "
          f"{known:,} the dictionary accepts, {len(extra):,} extra, {len(kept):,} kept", flush=True)

    pairs = pair_counts(shard, jobs, work, kept)
    # ґ and ї are read from г and і (NFD gives ї's); й, whose NFD is и and a breve, has its own key.
    BUILDER["BASES"].update({"ґ": "г", "й": "й"})
    BUILDER["write_model"].__globals__["MAX_BYTES"] = MAX_BYTES
    BUILDER["write_model"]("uk", vocab, total, pairs, str(out_path), MIN_PAIR)

    stem = out_path.with_suffix("")
    earlier = {w.decode("utf-8") for w in PACK["unpack"]((work / EARLIER).read_bytes())}
    valid = sorted(w.encode("utf-8") for w in listed.keys() | earlier if w not in vocab)
    data = PACK["pack"](valid)
    assert PACK["unpack"](data) == valid
    stem.with_suffix(".validb").write_bytes(data)
    print(f"{stem}.validb: {len(valid):,} words outside the model, {len(data):,} bytes")

    rows = []
    for w, (_, _, lo, ca) in counts.items():
        n = lo + ca
        if len(w) < 2 or n < MIN_TOTAL:
            continue
        share = (200 * ca + n) // (2 * n)
        if w in vocab:
            if share < SOMETIMES:
                continue
            if w in as_capital and share >= NAME_SHARE:
                share = max(share, NAME)  # The web often leaves a name's capital out.
            elif share < ALWAYS_IN_MODEL:
                share = min(share, HELD)
        elif len(w) < 3 or share < NAME_SHARE or w not in as_capital:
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
