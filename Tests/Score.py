# SPDX-License-Identifier: Apache-2.0
"""Summarize AudioBench TSV output, ignoring the non-tabular build and unit-test log."""

import collections
import re
import sys


def key(phrase):
    name = re.sub("[^a-z]", "", phrase.lower()).replace("skydiving", "sky").replace("skydive", "sky")
    return {
        "skyonme": "onMe",
        "skystanddown": "standDown",
        "skystart": "start",
        "skystop": "stop",
        "hisky": "hi",
        "tomemysky": "summon",
        "skybyebye": "byeBye",
        "goodbyesky": "goodbye",
    }.get(name, "negative")


def summarize(filename):
    stats = collections.defaultdict(collections.Counter)
    confusions = []
    misses = 0
    correct = 0
    with open(filename, encoding="utf-8") as source:
        for line in source:
            if line.count("\t") != 3:
                continue
            path, phrase, heard, trace = line.rstrip("\n").split("\t")
            expected = key(phrase)
            stats[expected][heard or "silence"] += 1
            if heard and heard != expected:
                confusions.append((path, phrase, heard, trace))
            elif not heard and expected != "negative":
                misses += 1
            else:
                correct += 1
    if not stats:
        raise SystemExit("No tab-separated samples in " + filename)
    print(filename)
    for name, row in sorted(stats.items()):
        print(name, dict(row))
    print(
        "Correct (including rejected negatives)",
        correct,
        "Missed",
        misses,
        "Confusions",
        len(confusions),
    )
    for path, phrase, heard, trace in confusions:
        print(path.rsplit("/", 1)[-1], phrase, heard, trace, sep="\t")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Use Score.py results.tsv [...]")
    for path in sys.argv[1:]:
        summarize(path)
