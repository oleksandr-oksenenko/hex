#!/usr/bin/env python3
"""Builds HEXKeyboard/TypingModel/uk.forms, how a Ukrainian word Hex doesn't know inflects:

    python3 -I scripts/build-ukrainian-forms.py <workdir> HEXKeyboard/TypingModel/uk.forms

Input: LibreOffice's uk_UA Hunspell dictionary (dict_uk, MPL 1.1) at the commit and SHA-256
build-ukrainian-model.py pins; nothing else. Each entry expands into its forms ("стіл/0wy" ->
"стіл", "стола", "столу", …), and every form votes, under each of its last one to seven letters,
for the rules that turn it into its other forms: "take off іл, add ола". An entry's basic form
counts BASIC_WEIGHT times, as it is the one people add most. An ending with fewer than MIN_VOTES
is left to the ending one letter shorter, whose votes also smooth its own, and a rule is kept
where at least THRESHOLD of the votes agree. Words written with a capital vote apart: surnames
and places inflect their own way. A lowercase word that may be an adverb by its ending (ADVERB)
gets no rules: 40% of the forms made for adverbs held out of the input were wrong.

The file holds an ending only where its rules differ from those of the longest shorter ending
kept, little-endian:

    "HXUF", u32 version (1), u32 endings, sets, rules, set entries, letters, 0
    u64 per ending, ascending: top byte 0 (lowercase) or 1 (capital), then the ending's letters
        from the last one back, 1 + the letter's place in LETTERS each, then zeros
    u32 per set and one more: where its rules start among the set entries
    u32 per rule and one more: where its letters start
    u16 per ending: its set
    u16 per set entry: a rule
    u8 per rule: how many letters it takes off
    u8 per letter of what the rules add: 1 + its place in LETTERS

`UkrainianWordForms` (HEXShared) reads it: the longest ending a word has decides.
"""
import bisect, collections, re, runpy, struct, sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
LETTERS = "абвгґдеєжзиіїйклмнопрстуфхцчшщьюя'"
CODE = {c: i + 1 for i, c in enumerate(LETTERS)}
WORD = re.compile("[абвгґдеєжзиіїйклмнопрстуфхцчшщьюя]+(?:'[абвгґдеєжзиіїйклмнопрстуфхцчшщьюя]+)*")
DEPTH = 7
BASIC_WEIGHT = 12
SMOOTHING = 2.0
THRESHOLD = 0.9
# "крінжово", "крінжовіше", "крінжовіш", but no adverb ends in -ство or -цтво.
ADVERB = re.compile("(?!.*[сц]тво$).*(?:о|ше|іш)$")
MIN_VOTES = 20


def suffix_rules(aff):
    """Hunspell's SFX lines: flag -> letters taken off -> [(letters added, condition)]."""
    rules = collections.defaultdict(lambda: collections.defaultdict(list))
    for line in open(aff, encoding="utf-8"):
        p = line.split()
        if len(p) < 5 or p[0] != "SFX":
            continue
        strip, add = ("" if x == "0" else x for x in p[2:4])
        rules[p[1]][strip].append((add, None if p[4] == "." else re.compile(f"(?:{p[4]})$")))
    return rules


def paradigms(dic, aff):
    """(entry, its forms, the entry among them) for every plain word of the dictionary."""
    rules = suffix_rules(aff)
    out = []
    with open(dic, encoding="utf-8") as f:
        next(f)
        for line in f:
            word, _, flags = line.strip().split("\t")[0].partition("/")
            if not word or not WORD.fullmatch(word[0].lower() + word[1:]):
                continue
            forms = {word}
            for flag in flags:
                for strip, adds in rules.get(flag, {}).items():
                    if word.endswith(strip):
                        stem = word[:len(word) - len(strip)]
                        forms.update(stem + add for add, when in adds if when is None or when.search(word))
            out.append((word, sorted(forms)))
    return out


def common(a, b):
    n = 0
    while n < min(len(a), len(b)) and a[n] == b[n]:
        n += 1
    return n


def endings(entries, adverb=None):
    """{ending from its last letter back: ((letters taken off, letters added), …)} for `entries`."""
    ids, evidence, votes = {}, [], []
    for word, forms in entries:
        stem = common(forms[0], forms[-1])
        tails = tuple(f[stem:] for f in forms)
        for form, tail in zip(forms, tails):
            key = (tails, tail, form == word)
            if key not in ids:
                ids[key] = len(evidence)
                others = {(len(tail) - common(tail, t), t[common(tail, t):]) for t in tails if t != tail}
                evidence.append((BASIC_WEIGHT if form == word else 1, sorted(others)))
            votes.append((form[-DEPTH:][::-1], ids[key]))
    votes.sort()
    names, ballots = [v[0] for v in votes], [v[1] for v in votes]
    del votes, ids
    kept = {}

    def visit(lo, hi, ending, above, inherited):
        """The endings that start (from the word's end) with `ending`: names[lo:hi]."""
        counts = collections.Counter(ballots[lo:hi])
        if ending:
            total, shares = 0, collections.defaultdict(float)
            for e, n in counts.items():
                weight, rules = evidence[e]
                total += n * weight
                for rule in rules:
                    if rule[0] <= len(ending):
                        shares[rule] += n * weight
            if total < MIN_VOTES:
                return
            for rule, share in above.items():
                shares[rule] += SMOOTHING * share
            above = {rule: s / (total + SMOOTHING) for rule, s in shares.items()}
            rules = tuple(sorted(rule for rule, share in above.items() if share >= THRESHOLD))
            if adverb and adverb.fullmatch(ending[::-1]):
                rules = ()
            if rules != inherited:
                kept[ending] = inherited = rules
        depth = len(ending)
        if depth == DEPTH:
            return
        while lo < hi and len(names[lo]) == depth:
            lo += 1
        while lo < hi:
            longer = ending + names[lo][depth]
            end = bisect.bisect_left(names, longer + "\U0010ffff", lo, hi)
            visit(lo, end, longer, above, inherited)
            lo = end

    visit(0, len(names), "", {}, ())
    return kept


def pack(lower, capital):
    keys = {}
    for kind, table in enumerate((lower, capital)):
        for ending, rules in table.items():
            keys[int.from_bytes(bytes([kind] + [CODE[c] for c in ending]).ljust(8, b"\0"), "big")] = rules
    order = sorted(keys)
    sets = sorted(set(keys.values()))
    rules = sorted({r for s in sets for r in s})
    set_index, rule_index = {s: i for i, s in enumerate(sets)}, {r: i for i, r in enumerate(rules)}
    assert len(sets) < 65536 and len(rules) < 65536
    set_starts, rule_starts = [0], [0]
    for s in sets:
        set_starts.append(set_starts[-1] + len(s))
    for r in rules:
        rule_starts.append(rule_starts[-1] + len(r[1]))
    out = b"HXUF" + struct.pack("<7I", 1, len(order), len(sets), len(rules), set_starts[-1], rule_starts[-1], 0)
    out += struct.pack(f"<{len(order)}Q", *order)
    out += struct.pack(f"<{len(set_starts)}I", *set_starts) + struct.pack(f"<{len(rule_starts)}I", *rule_starts)
    out += struct.pack(f"<{len(order)}H", *(set_index[keys[k]] for k in order))
    out += struct.pack(f"<{set_starts[-1]}H", *(rule_index[r] for s in sets for r in s))
    out += bytes(r[0] for r in rules) + bytes(CODE[c] for r in rules for c in r[1])
    return out


def build(entries):
    """The file for `entries`. A form listed again on its own says nothing about inflection."""
    covered = {f for _, forms in entries if len(forms) > 1 for f in forms}
    entries = [e for e in entries if len(e[1]) > 1 or e[0] not in covered]
    del covered
    lower = endings([e for e in entries if e[0][0].islower()], ADVERB)
    capital = endings([(w[0].lower() + w[1:], sorted(f[0].lower() + f[1:] for f in forms))
                       for w, forms in entries if w[0].isupper()])
    return pack(lower, capital)


def main(work, out_path):
    model = runpy.run_path(str(HERE / "build-ukrainian-model.py"))
    Path(work).mkdir(parents=True, exist_ok=True)
    dic, aff = (model["fetched"](name, work, model["DICT_INPUTS"]) for name in ("uk_UA.dic", "uk_UA.aff"))
    data = build(paradigms(dic, aff))
    Path(out_path).write_bytes(data)
    _, count, sets, rules = struct.unpack_from("<4I", data, 4)
    print(f"{out_path}: {count:,} endings, {sets:,} sets of {rules:,} rules, {len(data):,} bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
