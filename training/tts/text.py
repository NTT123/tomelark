"""The tokenizer: text -> numbers, for any language that is written with letters. `App/Voice/Tokenizer.swift` must give
exactly the same ones.

Every letter is a token of its own, and the network learns from the recordings how letters are spoken together. A
sentence becomes "^" (the silence before it), its letters with "_" between two words, and a mark at its end (the silence
after it). "_" and the marks hold the pauses. Digits are no letters: write numbers as words, the way they are spoken.

In some languages the spelling doesn't tell enough. With a dictionary, the words in it become sounds instead of letters:
"yacht" is "/Y", "/AA1", "/T". The training reads every other one of them by its letters, so that the voice also learns
to read words that are in no dictionary (as in Deep Voice 3, Ping et al. 2018).
"""

import collections
import json
import re
import unicodedata

START, GAP, MARKS = "^", "_", [",", ".", "?"]  # the stronger mark later
SILENT = ["<pad>", START, GAP, *MARKS]
ID = {token: i for i, token in enumerate(SILENT)}
FIRST_LETTER = len(SILENT)  # the tokens before this one are silence or pauses
OFTEN = 20  # how many times a word has to occur to be learned by its letters
MARK_OF = {
    c: mark for mark, signs in {",": ",;:()[]–—…、，；：،؛", ".": ".!。！۔।", "?": "?？؟"}.items() for c in signs
}
# Letters that are read like others if the voice doesn't know them
LIKE = {"æ": "ae", "œ": "oe", "ø": "o", "ł": "l", "ß": "ss", "đ": "d", "ð": "th", "þ": "th", "ı": "i"}


def in_word(c):
    """Letters, the accents that some scripts put on them, and digits."""
    kind = unicodedata.category(c)
    return kind[0] in "LM" or kind == "Nd"


def plain(c):
    """What stands for a letter that the voice doesn't know: the same without its accent, or others."""
    return LIKE.get(c) or "".join(x for x in unicodedata.normalize("NFKD", c) if not unicodedata.combining(x))


def split(text):
    """-> its words in small letters, and the marks , . ? between them"""
    items, word = [], ""
    text = "".join(c for c in text if unicodedata.category(c) != "Cf")  # invisible, such as soft hyphens
    text = re.sub(r"\.{2,}|\s-+\s", "…", unicodedata.normalize("NFC", text))
    for before, c, after in zip(" " + text, text + " ", text[1:] + "  "):
        inside = in_word(before) and in_word(after)
        if in_word(c) or (inside and c in "'’"):
            word += "'" if c == "’" else c.lower()
            continue
        if word:
            items.append(word)
            word = ""
        if c in MARK_OF and items and not (inside and c == "."):
            if items[-1] in MARKS:
                items[-1] = max(items[-1], MARK_OF[c], key=MARKS.index)
            else:
                items.append(MARK_OF[c])
    return items[:-1] if items and items[-1] == "," else items


def read_dictionary(path):
    """A file such as CMUdict, with a word and its sounds in every line -> {word: [its pronunciations]}"""
    found = collections.defaultdict(list)
    for line in path.read_text(encoding="utf-8").splitlines():
        word, *sounds = line.split("#")[0].split() or [""]
        word = re.sub(r"\(\d+\)$", "", word).lower()  # "read(2)" is another way to say "read"
        if sounds and split(word) == [word] and sounds not in found[word]:
            found[word].append(sounds)
    return found


class Tokenizer:
    """What a voice can read: its language (a code such as en-US), its letters, and the sounds of some words."""

    def __init__(self, language, letters, sounds=(), words=None):
        self.language, self.letters, self.sounds, self.words = language, letters, sounds, words or {}
        self.id = {token: i for i, token in enumerate([*SILENT, *letters, *("/" + sound for sound in sounds)])}

    @classmethod
    def of(cls, language, texts, dictionary=None, start=None):
        """All letters in the texts, except those that hardly ever occur, and the words of the dictionary.

        A word with several pronunciations, such as "read", stays letters if the texts have it often: then the voice
        learns from the sentences which one is right. Otherwise the first one counts.

        start: the tokenizer of the voice that the training starts from. It hands on its letters and, if the language is
        the same, its dictionary."""
        texts, start = [split(text) for text in texts], start or cls(language, [])
        if start.language.split("-")[0] != language.split("-")[0]:
            start = cls(language, start.letters)
        count = collections.Counter(c for words in texts for c in set("".join(words)) - set(MARKS))
        new = [c for c, n in count.items() if c not in start.letters and not c.isdigit() and n >= len(texts) / 1000]
        # In a few hundred texts, a single "é" is better read as "e".
        letters = [*start.letters, *sorted(c for c in new if count[c] >= 5 or plain(c) == c)]
        often = collections.Counter(word for words in texts for word in words)
        words = {
            word: ways[0]
            for word, ways in (dictionary or {}).items()
            if len(ways) == 1 or (often[word] < OFTEN and not start.words)  # `start` has learned which is right
        }
        sounds = {sound for sounds in words.values() for sound in sounds}.difference(start.sounds)
        return cls(language, letters, [*start.sounds, *sorted(sounds)], start.words | words)

    @classmethod
    def load(cls, path):
        return cls(**json.loads(path.read_text(encoding="utf-8")))

    def about(self):
        return dict(language=self.language, letters=self.letters, sounds=self.sounds, words=self.words)

    def save(self, path):
        path.write_text(json.dumps(self.about(), ensure_ascii=False), encoding="utf-8")

    def fits(self, text):
        """Whether there are words, and the voice can read all of them. Other clips are left out of the training."""
        letters = [c for item in split(text) if item not in MARKS for c in item]
        return bool(letters) and all(c in self.id or all(x in self.id for x in plain(c)) for c in letters)

    def spell(self, word, rng=None):
        """-> its sounds if they are known, otherwise its letters. "Yacht's" are the sounds of "yacht", and "'s".

        An unknown letter is read without its accent or like others, see `plain`, or not at all."""
        letters = "".join(c if c in self.id else plain(c) for c in word)
        word = "".join(c for c in letters if c in self.id)
        stem = word if word in self.words else word[: max(0, word.rfind("'"))]
        if stem in self.words and (stem == word or len(stem) > 1) and (rng is None or rng.random() < 0.5):
            return ["/" + sound for sound in self.words[stem]] + list(word[len(stem) :])
        return list(word)

    def tokens(self, text, rng=None):
        """-> (tokens, as numbers; how many letters of the text each of them stands for).

        rng: random numbers for the training, which reads every other word of the dictionary by its letters."""
        names, letters = [START], [0]
        for item in split(text):
            if item in MARKS:
                if names[-1] == GAP:
                    names[-1] = item
            elif spelled := self.spell(item, rng):
                names += [*spelled, GAP]
                letters += [len(item) / len(spelled)] * len(spelled) + [0]
        if names[-1] == GAP:
            names[-1] = "."
        return [self.id[name] for name in names], letters

    def encode(self, text):
        return self.tokens(text)[0]
