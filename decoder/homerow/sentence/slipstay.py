# How many slips are still there once a word is finished, by the public's counts (slipstay.json): a slip people
# usually catch themselves is read as rarer there.
import json
import math
import os
import zlib
HERE = os.path.dirname(os.path.abspath(__file__))

class Stay:

    def __init__(self, path=None):
        with open(path or os.path.join(HERE, 'slipstay.json'), 'rb') as f:
            raw = f.read()
        self.id = zlib.crc32(raw)
        d = json.loads(raw.decode('utf-8'))
        self.share = [[float(x) for x in r] for r in d['share']]
        self.space = {k: [float(x) for x in d['space'][k]] for k in ('missed', 'late', 'extra')}
        self.cover, self.a, self.names = (float(d['cover']), float(d['strength']), d['names'])
        rows = self.share + list(self.space.values())
        if len(self.share) != 8 or len({len(r) for r in self.share}) != 1 or (not 0 < self.cover <= 1) or (not self.a > 0) or any((not 0 < x <= 1 for r in rows for x in r)) or any((x < y for r in rows for x, y in zip(r, r[1:]))):
            raise ValueError('slipstay.json is not as written')
        self.n, e = (len(self.share[0]), float(d['expected']))
        self.step = [[e * (math.log(r[i - 1] if i else 1.0) - math.log(r[i])) for i in range(self.n)] for r in self.share]
STEPS = 4

class Catch:

    def __init__(self, S, d=1.0):
        self.S, self.d = (S, d)
        self.C, self.X = ([[0.0] * S.n for _ in range(8)] for _ in range(2))
        self.eta, self.share, self.space = (1.0, S.share, S.space)
        self._new = (1.0, S.share)

    def tick(self):
        if self.d < 1.0:
            for A in (self.C, self.X):
                for r in A:
                    for i, x in enumerate(r):
                        if x:
                            r[i] = x * self.d

    def slip(self, kind, after, caught, w=1.0):
        c, x, st, n = (self.C[kind], self.X[kind], self.S.step[kind], min(after, self.S.n - 1))
        for i in range(n + 1):
            x[i] += w * st[i] * (0.5 if caught and i == n else 1.0)
        if caught:
            c[n] += w

    def refresh(self):
        a, St, n = (self.S.a, self.S.step, self.S.n)
        g = [min(i, STEPS - 1) for i in range(n)]
        sums = lambda A, k: [sum((A[k][i] for i in range(n) if g[i] == j)) for j in range(STEPS)]
        C, X = ([sums(self.C, k) for k in range(8)], [sums(self.X, k) for k in range(8)])
        m0 = (sum(map(sum, C)) + a) / (sum(map(sum, X)) + a)
        m1 = [m0 * (sum((c[j] for c in C)) + a) / (m0 * sum((x[j] for x in X)) + a) for j in range(STEPS)]
        m2 = [[m1[j] * (C[k][j] + a) / (m1[j] * X[k][j] + a) for j in range(STEPS)] for k in range(8)]
        share = []
        for k in range(8):
            h, r = (0.0, [])
            for i in range(n):
                h += St[k][i] * m2[k][g[i]]
                r.append(math.exp(-h))
            share.append(r)
        self._new = (m0, share)
        return max((abs(math.log(x / y)) for r, q in zip(share, self.share) for x, y in zip(r, q)))

    def take(self):
        self.eta, self.share = self._new
        self.space = {k: [x ** self.eta for x in r] for k, r in self.S.space.items()}

    def dump(self):
        num = lambda A: {'%d%d' % (k, i): float('%.6g' % x) for k, r in enumerate(A) for i, x in enumerate(r) if x > 0}
        return {'table': self.S.id, 'caught': num(self.C), 'expected': num(self.X)}

    def load(self, d):
        if not isinstance(d, dict) or d.get('table') != self.S.id:
            return False
        out = []
        for name in ('caught', 'expected'):
            A = [[0.0] * self.S.n for _ in range(8)]
            for k, v in d[name].items():
                v = float(v)
                if not 0 <= v < 1000000000.0:
                    raise ValueError('a damaged count')
                A[int(k[0])][int(k[1:])] = v
            out.append(A)
        self.C, self.X = out
        return True

def after(typed, slip):
    return max(0, len(typed) - slip[3] - {'missed': 0, 'double': 0, 'swapped': 2}.get(slip[0], 1))
