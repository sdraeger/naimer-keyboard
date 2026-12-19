# Typing slips on the home row (a key once too often or too few, a neighbour's key): the noise model's shared parts.
import random
import sys
from homerow import keymap as _KM
from homerow.keymap import HOME_KEYS
ROW = 'asetgynioh'
INDEX_PAIRS = {frozenset('tg'), frozenset('yn')}
CROSS_PAIRS = {frozenset('gy')}
KINDS = (('short', 0.5), ('long', 0.2), ('near', 0.15), ('missed', 0.08), ('swapped', 0.07))
SPACE_KINDS = ('joined', 'moved')
MOVED_LATE = 0.8
NEAR_WEIGHT = {'index': 3.0, 'adjacent': 1.0, 'cross': 0.3}

def pair_kind(a, b):
    pair = frozenset((a, b))
    if pair in INDEX_PAIRS:
        return 'index'
    if pair in CROSS_PAIRS:
        return 'cross'
    return 'adjacent'
NEIGHBOURS = {k: [ROW[j] for j in (i - 1, i + 1) if 0 <= j < len(ROW)] for i, k in enumerate(ROW)}
if getattr(_KM, 'HAND', ''):
    from homerow import hands as _H
    NEIGHBOURS = {k: [] for k in HOME_KEYS}
    NEIGHBOURS.update(_H.neighbours([k for k in HOME_KEYS if _KM.CANDIDATES[k]]))
    INDEX_PAIRS = INDEX_PAIRS | {frozenset((_H.NAMES[r][a], _H.NAMES[r][b])) for r in range(3) for a, b in ((3, 4), (5, 6))}
    ROW = HOME_KEYS
assert set(ROW) == set(HOME_KEYS)

def _options(word):
    pos = [i for i, c in enumerate(word) if c in NEIGHBOURS]
    if not pos:
        return {}
    run = lambda i: i > 0 and word[i - 1] == word[i] or (i + 1 < len(word) and word[i + 1] == word[i])
    out = {'short': [word[:i] + word[i + 1:] for i in pos if run(i) and (i == 0 or word[i - 1] != word[i])], 'long': [word[:i + 1] + word[i] + word[i + 1:] for i in pos], 'near': [word[:i] + nb + word[i + 1:] for i in pos for nb in NEIGHBOURS[word[i]]], 'missed': [word[:i] + word[i + 1:] for i in pos if not run(i)] if len(word) > 1 else [], 'swapped': [word[:i] + word[i + 1] + word[i] + word[i + 2:] for i in pos if i + 1 < len(word) and word[i + 1] in NEIGHBOURS and (word[i + 1] != word[i])], 'extra': [word[:i] + k + word[i:] for i in range(len(word) + 1) for k in ROW if (i == 0 or word[i - 1] != k) and (i == len(word) or word[i] != k)], 'two': [word[:i] + word[i + 1:j] + word[j + 1:] for i in pos for j in pos if i < j and (run(i) or run(j))] if len(word) >= 4 else [], 'two-missed': [word[:i] + word[i + 1:j] + word[j + 1:] for i in pos for j in pos if i < j and (not run(i)) and (not run(j))] if len(word) >= 4 else []}
    return {k: v for k, v in out.items() if v}

def slip(word, rng, kind=None):
    options = _options(word)
    if not options:
        return (word, None)
    if kind not in options:
        kinds = [(k, share) for k, share in KINDS if k in options]
        kind = rng.choices([k for k, _ in kinds], [share for _, share in kinds])[0]
    if kind == 'near':
        pos = [i for i, c in enumerate(word) if c in NEIGHBOURS]
        i = rng.choice(pos)
        nbs = NEIGHBOURS[word[i]]
        nb = rng.choices(nbs, [NEAR_WEIGHT[pair_kind(word[i], o)] for o in nbs])[0]
        return (word[:i] + nb + word[i + 1:], kind)
    return (rng.choice(options[kind]), kind)

def slip_word(word, rng, kind=None):
    return slip(word, rng, kind)[0]

def inject(typed, rate, seed=0, record=None, kind=None):
    if kind in SPACE_KINDS:
        return _inject_spaces(typed, rate, seed, record, kind)
    out = []
    for line in typed.split('\n'):
        rng = random.Random(f'{seed}\t{line}')
        parts = line.split(' ')
        kinds = {}
        n = 0
        for j, word in enumerate(parts):
            if not word:
                continue
            if rng.random() < rate and (kind is None or kind in _options(word)):
                new, k = slip(word, rng, kind)
                if k:
                    parts[j] = new
                    kinds[n] = 'short-end' if k == 'short' and new == word[:-1] else k
            n += 1
        out.append(' '.join(parts))
        if record is not None:
            record.append(kinds)
    return '\n'.join(out)

def _inject_spaces(typed, rate, seed, record, kind):
    out = []
    for line in typed.split('\n'):
        rng = random.Random(f'{seed}\t{kind}\t{line}')
        parts = line.split(' ')
        res, kinds = ([], {})
        n, j = (0, 0)
        while j < len(parts):
            word = parts[j]
            nxt = parts[j + 1] if j + 1 < len(parts) else ''
            if word and nxt and (rng.random() < rate):
                if kind == 'joined':
                    res.append(word + nxt)
                    kinds[n] = kinds[n + 1] = 'joined'
                    n, j = (n + 2, j + 2)
                    continue
                late = rng.random() < MOVED_LATE
                if late and len(nxt) > 1 and (nxt[0] in HOME_KEYS):
                    a, b = (word + nxt[0], nxt[1:])
                elif not late and len(word) > 1 and (word[-1] in HOME_KEYS):
                    a, b = (word[:-1], word[-1] + nxt)
                else:
                    a = None
                if a is not None:
                    res += [a, b]
                    kinds[n] = kinds[n + 1] = 'moved'
                    n, j = (n + 2, j + 2)
                    continue
            res.append(word)
            n += bool(word)
            j += 1
        out.append(' '.join(res))
        if record is not None:
            record.append(kinds)
    return '\n'.join(out)
if __name__ == '__main__':
    rate = float(sys.argv[1]) if len(sys.argv) > 1 else 0.025
    sys.stdout.write(inject(sys.stdin.read(), rate))
