# Words you wrote recently, expected again: a mixture at the level of words beside the model.
import math
import mlx.core as mx
import numpy as np
from homerow.sentence.words import words_in
STRIP = '`*_()[]{}<>"\'.,;:!?|=…“”‘’—–-/\\#~'

def parse(setting):
    return [(float(t), float(x)) for t, x in (p.split(':') for p in setting.split(',') if p.strip())]

class Expect:

    def __init__(self, strings, encode, lists, common, rare=2000, lower=0.5, least=1e-09):
        self.encode, self.common, self.rare, self.lower, self.least = (encode, common, rare, lower, least)
        self.taus, self.wts = ([t for t, _ in lists], [x for _, x in lists])
        self.sp = np.array([bool(s) and s[0] == ' ' for s in strings], np.float32)
        bd = np.array([not s or not (s[0].isalnum() or s[0] in "'’") for s in strings], np.float32)
        self.SP, self.BD = (mx.array(self.sp), mx.array(bd))
        self.n = 0.0
        self.index, self.B, self.A, self.uses = ({}, [], [[] for _ in lists], [])
        self.form, self.fword, self.flow, self.fcount, self.fend = ({}, [], [], [], [])
        self.pn, self.pf = ([], [])
        self.child, self.first_ids, self.first_nodes = ([{}], [], [])
        self.mass, self.end = ([0.0], [0.0])
        self.known, self.lam, self.on, self.KEEP = (set(), 0.0, False, None)
        self._np, self._dw, self._df = ({}, set(), set())
        self.X, self.heardwords = (None, set())

    def feed(self, text):
        for w in text.split():
            self.n += 1
            w = w.strip(STRIP)
            if not (2 <= len(w) <= 40 and w.isascii() and any((ch.isalpha() for ch in w))):
                continue
            low = w.lower()
            if self.common.get(low, 10 ** 9) < self.rare:
                continue
            i = self.index.get(low)
            if i is None:
                i = self._word(low, 1.0)
                self.known |= words_in(low)
            else:
                for A, tau in zip(self.A, self.taus):
                    A[i] = A[i] * math.exp((self.B[i] - self.n) / tau) + 1.0
                self.B[i] = self.n
            j = self.form.get(w)
            if j is None:
                j = self._form(w, i)
            self.fcount[j] += 1
            self.uses[i] += 1
            self._dw.add(i)
            self._df.add(j)

    def _word(self, low, a):
        i = self.index[low] = len(self.B)
        self.B.append(self.n)
        for A in self.A:
            A.append(a)
        self.uses.append(0)
        self._form(low, i)
        return i

    def place(self, words, L=None):
        L = L or ([], [], [], set())
        for w, x in words:
            low = w.lower()
            i = self.index.get(low)
            if i is None:
                i = self._word(low, 0.0)
            j = self.form.get(w)
            if j is None:
                j = self._form(w, i)
            L[0].append(i)
            L[1].append(j)
            L[2].append(x)
            L[3].update(words_in(low))
        return L

    @staticmethod
    def placed(L):
        return (np.array(L[0], np.int64), np.array(L[1], np.int64), np.array(L[2], np.float64), L[3])

    def heard(self, lists):
        lists = [L for L in lists if L is not None and len(L[0])]
        for L in lists:
            if not L[3] <= self.heardwords:
                self.heardwords |= L[3]
                self.known |= L[3]
        self.X = tuple((np.concatenate([L[k] for L in lists]) for k in range(3))) if lists else None

    def _form(self, f, i):
        j = self.form[f] = len(self.fword)
        self.fword.append(i)
        self.flow.append(1.0 if f == f.lower() else 0.0)
        self.fcount.append(0)
        nd, child = (0, self.child)
        for t in self.encode(' ' + f):
            c = child[nd].get(t)
            if c is None:
                c = child[nd][t] = len(child)
                child.append({})
                self.mass.append(0.0)
                self.end.append(0.0)
                if nd == 0:
                    self.first_ids.append(t)
                    self.first_nodes.append(c)
            nd = c
            self.pn.append(nd)
            self.pf.append(j)
        self.fend.append(nd)
        return j

    def use(self, text):
        self.feed(text)
        self.make()

    def _array(self, name, kind=np.int64):
        lst, arr = (getattr(self, name), self._np.get(name))
        if arr is None or len(arr) < len(lst):
            new = np.array(lst[0 if arr is None else len(arr):], kind)
            arr = self._np[name] = new if arr is None else np.concatenate([arr, new])
        return arr

    def _update(self, name, lst, changed):
        arr = self._np.get(name)
        if arr is None or len(arr) < len(lst):
            new = np.array(lst[0 if arr is None else len(arr):], np.float64)
            arr = self._np[name] = new if arr is None else np.concatenate([arr, new])
        if changed:
            ix = [i for i in changed if i < len(arr)]
            arr[ix] = [lst[i] for i in ix]
        return arr

    def make(self):
        N, nodes = (len(self.B), len(self.child))
        if not N:
            self.on = False
            return
        dw, df, self._dw, self._df = (self._dw, self._df, set(), set())
        B, uses, fc = (self._update('B', self.B, dw), self._update('uses', self.uses, dw), self._update('fc', self.fcount, df))
        x, lam = (np.zeros(N), 0.0)
        for k, (tau, wt) in enumerate(zip(self.taus, self.wts)):
            v = self._update('A%d' % k, self.A[k], dw) * np.exp((B - self.n) / tau)
            z = v.sum()
            if z > 0:
                x += wt * (v / z)
                lam += wt
        kept = x > self.least
        if self.X is not None:
            lam += float(self.X[2].sum())
            more = np.bincount(self.X[0], weights=self.X[2], minlength=N)
        if not kept.any() and self.X is None:
            self.on = False
            return
        x = np.where(kept, x, 0.0)
        fw = self._array('fword')
        wf = x[fw] * (self.lower * self._array('flow', np.float64) + (1 - self.lower) * fc / np.maximum(uses[fw], 1))
        if self.X is not None:
            wf += self.lower * more[fw] * self._array('flow', np.float64)
            wf += (1 - self.lower) * np.bincount(self.X[1], weights=self.X[2], minlength=len(wf))
            kept = kept | (more > 0)
        mass = np.bincount(self._array('pn'), weights=wf[self._array('pf')], minlength=nodes)
        mass[0] = wf.sum()
        end = np.bincount(self._array('fend'), weights=wf, minlength=nodes)
        vf = np.zeros(len(self.sp), np.float32)
        vf[self._array('first_ids')] = mass[self._array('first_nodes')] / mass[0]
        if self.KEEP is None or lam != self.lam:
            self.KEEP = mx.array(1 - np.float32(lam) * self.sp)
        self.VF, self.lam, self.size, self.on = (mx.array(vf), lam, int(kept.sum()), bool(kept.any()))
        self.mass, self.end = (mass.tolist(), end.tolist())
        kept = kept | (uses == 0)
        if not kept.all():
            self.known = set().union(*(words_in(w) for w, i in self.index.items() if kept[i] and uses[i]), self.heardwords)

    def mix(self, LP, nodes, LR):
        P = mx.exp(LP.astype(mx.float32))
        k = [i for i, n in enumerate(nodes) if n is not None]
        if k:
            R, child, mass, end = (len(nodes), self.child, self.mass, self.end)
            e, h = (np.zeros(R, np.float32), np.zeros(R, np.float32))
            a, t, v = ([], [], [])
            for i in k:
                n = nodes[i]
                e[i], h[i] = (end[n] / mass[n], 1.0)
                for x, c in child[n].items():
                    a.append(i)
                    t.append(x)
                    v.append(mass[c] / mass[n])
            s = len(a)
            up = mx.array(np.concatenate([e, h, np.array(a, np.float32), np.array(t, np.float32), np.array(v, np.float32)]))
            r = mx.exp(mx.minimum(LR, 30.0)) * up[R:2 * R]
            b = mx.maximum((P * self.BD).sum(1), 1e-09)
            Q = P * (1 + (r * up[:R] / b)[:, None] * self.BD)
            if s:
                ai = up[2 * R:2 * R + s].astype(mx.int32)
                Q = Q.at[ai, up[2 * R + s:2 * R + 2 * s].astype(mx.int32)].add(r[ai] * up[2 * R + 2 * s:])
            P = Q / (1 + r)[:, None]
        m = (P * self.SP).sum(1)
        P = P * self.KEEP + (self.lam * m)[:, None] * self.VF
        out = mx.log(mx.maximum(P, 1e-30))
        return (out.astype(LP.dtype) if LP.dtype != mx.float32 else out, m)

    def next(self, LP, m, LR, nodes, at):
        child, mass, first = (self.child, self.mass, self.child[0])
        out, kind, q = ([], [], [])
        for r, t in at:
            c = first.get(t)
            if c is not None and mass[c] > 0:
                out.append(c)
                kind.append(0.0)
                q.append(mass[c] / mass[0])
                continue
            n = nodes[r]
            c = child[n].get(t) if n is not None else None
            if c is not None and (not mass[c] > 0):
                c = None
            out.append(c)
            kind.append(2.0 if c is None else 1.0)
            q.append(0.0 if c is None else mass[c] / mass[n])
        N = len(at)
        if all((x == 2.0 for x in kind)):
            return (out, mx.zeros(N))
        up = mx.array(np.array([[r for r, _ in at], [t for _, t in at], kind, q], np.float32).reshape(-1))
        ri, ti, kd, qq = (up[:N].astype(mx.int32), up[N:2 * N].astype(mx.int32), up[2 * N:3 * N], up[3 * N:])
        p = mx.exp(LP[ri, ti].astype(mx.float32))
        rr = mx.exp(mx.minimum(LR[ri], 30.0))
        a = mx.where(kd == 0, self.lam * m[ri] * qq, rr * qq / (1 + rr))
        lr = mx.log(mx.maximum(a, 1e-30)) - mx.log(mx.maximum(p - a, 1e-30))
        return (out, mx.where(kd == 2, 0.0, lr))
