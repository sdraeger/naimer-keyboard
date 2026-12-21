# Slips of the space bar (a space missed, typed late or early, or one too many), by the public's counts (slipspace.json).
import json
import math
import os
import zlib
KINDS = ('missed', 'extra', 'moved')
HERE = os.path.dirname(os.path.abspath(__file__))

class Rates:

    def __init__(self, path=None, buckets=None):
        with open(path or os.path.join(HERE, 'slipspace.json'), 'rb') as f:
            raw = f.read()
        self.id = zlib.crc32(raw)
        d = json.loads(raw.decode('utf-8'))
        self.missed, self.late = (tuple((float(x) for x in d[k])) for k in ('missed', 'late'))
        self.early, self.extra = (float(d['early']), float(d['extra']))
        self.gap = {k: tuple((float(x) for x in d['gap'][k])) + (1.0,) for k in ('missed', 'late', 'early', 'extra')}
        self.share, self.a = (tuple((float(d[k][x]) for x in KINDS)) for k in ('labels', 'strength'))
        n = {len(v) for v in self.gap.values()}
        if len(self.missed) != 3 or len(self.late) != 3 or len(n) != 1 or (buckets is not None and n != {buckets + 1}) or (not (0 < self.early < 1 and 0 < self.extra < 1 and (min(self.missed + self.late + self.a + self.share) > 0))):
            raise ValueError('slipspace.json is not as written')

    def after(self, n):
        i = min(n, 3) - 1
        return (self.missed[i], self.late[i] + (self.early if n > 1 else 0.0))

class Own:

    def __init__(self, R, d=1.0):
        self.R, self.d = (R, d)
        self.O, self.E, self.M = ([0.0] * 3, [0.0] * 3, (1.0,) * 3)

    def tick(self):
        if self.d < 1.0:
            self.O, self.E = ([x * self.d for x in self.O], [x * self.d for x in self.E])

    def line(self, lengths):
        for i, n in enumerate(lengths):
            if n > 0:
                m, v = self.R.after(n) if i + 1 < len(lengths) else (0.0, 0.0)
                for k, x in enumerate((m, self.R.extra * (n - 1), v)):
                    self.E[k] += x * self.R.share[k]

    def slip(self, kind, w=1.0):
        self.O[KINDS.index(kind)] += w

    def refresh(self, m0):
        M = tuple((m0 * (o + a) / (e * m0 + a) for o, e, a in zip(self.O, self.E, self.R.a)))
        moved = max((abs(math.log(x / y)) for x, y in zip(M, self.M)))
        self._new = M
        return moved

    def take(self):
        self.M = self._new

    def dump(self):
        return {'table': self.R.id, 'o': [float('%.6g' % x) for x in self.O], 'e': [float('%.6g' % x) for x in self.E]}

    def load(self, d):
        if not isinstance(d, dict) or d.get('table') != self.R.id:
            return False
        o, e = ([float(x) for x in d[k]] for k in ('o', 'e'))
        if len(o) != 3 or len(e) != 3 or (not all((0 <= x < 1000000000.0 for x in o + e))):
            raise ValueError('a damaged count')
        self.O, self.E = (o, e)
        return True
