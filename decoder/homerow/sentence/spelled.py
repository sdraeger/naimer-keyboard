# Your earlier lines as they were meant to be spelled (the public's list of common misspellings), for the text the
# model reads before a line.
import re
TOKEN = re.compile('\\S+')
WORD = re.compile("[^\\W\\d_]+(?:['\\u2019][^\\W\\d_]+)*")
WORDS_TOO = frozenset('its lets ill id were well hell shell shed wed'.split())
OFTEN = 3

def core(token):
    a, b = (0, len(token))
    while a < b and (not token[a].isalnum()):
        a += 1
    while b > a and (not token[b - 1].isalnum()):
        b -= 1
    return (token[:a], token[a:b], token[b:]) if WORD.fullmatch(token[a:b]) else (token, '', '')

class Spelled:

    def __init__(self, spell, contractions, real=(), names=()):
        self.names = {w.lower() for w in names}
        self.to = {m: max(q, key=lambda x: x[1])[0] for m, q in spell.items() if q and m not in real and (len(q) == 1 or max((r for _, r in q)) > 0)}
        self.to.update(((m, w) for m, w in contractions.items() if m not in real))
        for m in WORDS_TOO:
            self.to.pop(m, None)
        self.n, self.capital = (dict.fromkeys(self.to.values(), 0), set())

    def count(self, text):
        for line in text.split('\n'):
            end = ''
            for m in TOKEN.finditer(line):
                w = core(m.group())[1]
                low = w.lower().replace('’', "'")
                if low in self.to:
                    self.n[low] = self.n.get(low, 0) + 1
                    if w[:1].isupper() and (not (w.isupper() and len(w) > 1)) and end and (end not in '.?!:'):
                        self.capital.add(low)
                elif low in self.n:
                    self.n[low] += 1
                end = m.group()[-1]

    def word(self, w):
        low = w.lower().replace('’', "'")
        r = self.to.get(low)
        if r is None or low in self.names or low in self.capital:
            return w
        n = self.n.get(low, 0)
        if n >= OFTEN and n >= self.n.get(r, 0):
            return w
        if w.isupper() and len(w) > 1:
            return r.upper()
        return r[:1].upper() + r[1:] if w[:1].isupper() else r

    def right(self, text):

        def one(m):
            a, w, b = core(m.group())
            return a + self.word(w) + b if w else m.group()
        return TOKEN.sub(one, text)

def load(here, names=()):
    import os
    from homerow.sentence import sliptab as ST
    short = {}
    with open(os.path.join(here, 'contractions.tsv'), encoding='utf-8') as f:
        for ln in f:
            if not ln.startswith('#'):
                m, w, _ = ln.rstrip('\n').split('\t')
                short[m] = w
    return Spelled(ST.misspelled(os.path.join(here, 'misspelled.tsv')), short, ST.dictionary(os.path.join(here, 'dictionary.txt')), names)
