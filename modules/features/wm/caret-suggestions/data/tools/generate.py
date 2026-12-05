"""Generate prediction indexes from the pinned inputs listed in SOURCES.md."""

import argparse
import ast
import csv
import re
from collections import Counter, defaultdict
from pathlib import Path

DATA = Path(__file__).resolve().parents[1]
WORD = re.compile(r"[a-z]+(?:'[a-z]+)?", re.ASCII)


def roman_words(sentence):
    for raw in sentence.lower().split():
        if not any(char in raw for char in "@/#0123456789"):
            word = raw.strip(".,!?;:()[]'\"")
            if len(word) <= 32 and WORD.fullmatch(word):
                yield word
                continue
        yield None


def add_sentence(words, counts, pairs, triples):
    for index, word in enumerate(words):
        if word is None:
            continue
        counts[word] += 1
        if index and words[index - 1] is not None:
            pairs[words[index - 1], word] += 1
            if index >= 2 and words[index - 2] is not None:
                triples[words[index - 2], words[index - 1], word] += 1


def hinglish(phinc, comi):
    counts, hindi, english, pairs, triples = (Counter() for _ in range(5))
    with phinc.open(encoding="utf-8-sig", newline="") as source:
        for row in csv.DictReader(source):
            add_sentence(list(roman_words(row["Sentence"])), counts, pairs, triples)

    with comi.open(encoding="utf-8-sig", newline="") as source:
        for row in csv.DictReader(source):
            sentence = row["Sentences"]
            if not sentence or not sentence.isascii():
                continue
            add_sentence(list(roman_words(sentence)), counts, pairs, triples)
            # Each sentence can be repeated for several annotators. Use the labeled
            # tokens only to distinguish Hindi from common English spellings.
            for column, value in row.items():
                if not column.startswith("Annotated by:") or not value:
                    continue
                try:
                    tags = ast.literal_eval(value)
                except (ValueError, SyntaxError):
                    continue
                if not isinstance(tags, list):
                    continue
                for tag in tags:
                    word = tag.get("key", "").lower()
                    if WORD.fullmatch(word):
                        if tag.get("value") == "hi":
                            hindi[word] += 1
                        elif tag.get("value") == "en":
                            english[word] += 1

    en = {}
    for line in (DATA / "en_words.txt").read_text(encoding="utf-8-sig").splitlines():
        word, _, count = line.partition(" ")
        if count.isdigit():
            en[word] = int(count)
    terms = {
        word: count
        for word, count in counts.items()
        if len(word) > 1
        and (
            hindi[word] > english[word]
            or en.get(word, 0) < 100_000
            and english[word] == 0
        )
        and (count >= 2 or len(word) >= 4)
    }
    with (DATA / "hinglish.txt").open("w") as out:
        for word, count in sorted(terms.items()):
            print(word, count, file=out)

    contexts = defaultdict(Counter)
    for (first, second), count in pairs.items():
        if count >= 3 and (first in terms or second in terms):
            contexts[first][second] = count
    for (first, second, third), count in triples.items():
        if count >= 3 and any(word in terms for word in (first, second, third)):
            contexts[f"{first} {second}"][third] = count
            contexts[first][f"{second} {third}"] = count
    with (DATA / "hinglish_phrases.txt").open("w") as out:
        for context, continuations in sorted(contexts.items()):
            for phrase, count in sorted(
                continuations.items(), key=lambda item: (-item[1], item[0])
            )[:32]:
                print(context, phrase, count, sep="\t", file=out)


def symbols(ucd):
    with ucd.open(encoding="utf-8") as source, (DATA / "symbols.tsv").open("w") as out:
        for line in source:
            code, name, category, *_ = line.split(";")
            if category[0] in "SP" and not name.startswith("<"):
                alias = re.sub(r"[^a-z0-9]+", "_", name.lower()).strip("_")
                print(f":{alias}", chr(int(code, 16)), sep="\t", file=out)


parser = argparse.ArgumentParser()
parser.add_argument("phinc", type=Path)
parser.add_argument("comi", type=Path)
parser.add_argument("unicode_data", type=Path)
args = parser.parse_args()
hinglish(args.phinc, args.comi)
symbols(args.unicode_data)
