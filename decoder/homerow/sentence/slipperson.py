# Your own slip rates, learned as you type: a multiplier on each of the public table's rates, its Gamma-Poisson
# posterior mean.
import copy
import math
import os
import zlib
from array import array
import numpy as np
from homerow.sentence.sliptab import KINDS, ctx_at
from homerow.sentence.slipcount import ALL, COL, HOME, beside, name, one_slip
from homerow.sentence.slipctxtab import rel
from homerow.sentence.slipspace import Own as Spaces
from homerow.sentence.slipstay import Catch, after
KC = {k: str(i) for i, k in enumerate(KINDS)}
COLLECTED = {'near': '0', 'far': '1', 'missed': '2', 'double': '3', 'doubled': '4', 'stray': '5', 'strayfar': '6', 'swapped': '7'}
START = 's'
OTHER = 'o'
LEVELS = 6
VERSION = 1
STILL = 100000.0
ON = 0.5

def say(score):
    return 1.0 / (1.0 + np.exp(-np.clip(np.asarray(score) + math.log(ON / (1.0 - ON)), -500.0, 500.0)))

class Which:

    def __init__(self, pub, d=1.0):
        self.pub, self.d = (pub, d)
        self.q, self.a = (np.array(pub.q), np.array(pub.a))
        self.inv = np.where(self.q > 0, 1.0 / np.where(self.q > 0, self.q, 1.0), 0.0)
        self.n, self.score = (np.zeros((4, 10, 10)), np.zeros((4, 10)))
        self.seeded = False
        self.m2 = np.ones((2, 10))
        self._at = None
        self.publish(self.m2, 0.0)

    def tick(self):
        if self.d < 1.0:
            self.n *= self.d
            self.score *= self.d

    def _on(self):
        return (self.a[:, None, None] + self.n * self.inv) / (self.a[:, None, None] + self.n.sum(2, keepdims=True))

    def _extra(self, g, nb, n, m2, w):
        pub, K, q, al = (self.pub.ins(g, nb), self.pub.K[g], self.pub.q[g], self.pub.a[g])
        m, up = (m2[g - 2].tolist(), {})
        for a in nb:
            c, p = (n[g, a].tolist(), {b: q[a][b] * m[b] for b in K[a]})
            t, N, k, y = (sum(p.values()), sum(c), len(K[a]), w[a])
            for b, x in p.items():
                up.setdefault(b, []).append(((1.0 - y) * x / t * k + y * (al * x / t + c[b]) / (al + N) * k, x / t * k))
        f = {b: sum((x for x, _ in up[b])) / sum((y for _, y in up[b])) if b in up else 1.0 for b in pub}
        t = sum((x * m[b] for b, x in pub.items()))
        z = sum((x * m[b] * f[b] for b, x in pub.items()))
        return {b: x * t / z for b, x in f.items()}

    def gains(self, ev):
        g, a, b = ev
        if g < 2:
            return {a: math.log((self.a[g] + self.n[g, a, b] * self.inv[g, a, b]) / (self.a[g] + self.n[g, a].sum()))}
        w, out = (say(self.score[g]).tolist(), {})
        for x in a:
            if self.q[g, x, b] > 0:
                on, off = (self._extra(g, a, self.n, self.m2, w[:x] + [y] + w[x + 1:])[b] for y in (1.0, 0.0))
                out[x] = math.log(on / off)
        return out

    def slip(self, ev, w=1.0):
        g, _, b = ev
        G = self.gains(ev)
        for x, v in G.items():
            self.score[g, x] += w * v
            self.n[g, x, b] += w / len(G)

    def seed(self, slips):
        self.n, self.score, self.seeded = (np.zeros((4, 10, 10)), np.zeros((4, 10)), True)
        for k, v in sorted(slips.items()):
            f = k.split(' ')
            if len(f) < 7 or not f[3].isdigit():
                continue
            b = int(f[3])
            if f[1] in ('near', 'far') and f[2].isdigit() and (int(f[2]) != b):
                a = int(f[2])
                ev = (0 if rel(a, b) == 0 else 1, a, b)
            elif f[1] in ('stray', 'strayfar') and f[6][-1:].isdigit():
                a = int(f[6][-1])
                ev = (2 if f[1] == 'stray' else 3, (a,), b)
                if a == b or rel(a, b) != (0 if f[1] == 'stray' else 2):
                    continue
            else:
                continue
            for _ in range(int(v)):
                self.slip(ev)
        return float(self.n.sum())

    def publish(self, m2, eps):
        self.m2 = m2
        w = say(self.score)
        f = 1.0 - w[:, :, None] + w[:, :, None] * self._on()
        x = np.log(f)
        if self._at is not None and eps > 0 and (np.abs(x - self._at).max() <= eps):
            return False
        self._at, self._w, self._n, self._m = (x, w.tolist(), self.n.copy(), m2.copy())
        P = self.pub.share
        f = f.tolist()
        self.share = [[P[a][b] * f[b not in self.pub.K[0][a]][a][b] for b in range(10)] for a in range(10)]
        self.fm = [f[1][a][9 - a] for a in range(10)]
        self.ff = [sum((self.share[a][b] for b in self.pub.K[3][a])) for a in range(10)]
        self._ins = {}
        return True

    def ins(self, g, nb):
        s = self._ins.get((g, nb))
        if s is None:
            f = self._extra(g, nb, self._n, self._m, self._w[g])
            s = self._ins[g, nb] = {b: q * f[b] for b, q in self.pub.ins(g, nb).items()}
        return s

    def dump(self):
        num = lambda A, i: {''.join(map(str, k)): float('%.6g' % A[k]) for k in zip(*(x.tolist() for x in np.nonzero(np.abs(A) > i)))}
        return {'table': self.pub.id, 'seeded': self.seeded, 'n': num(self.n, 1e-06), 'score': num(self.score, 1e-06)}

    def load(self, d):
        if not isinstance(d, dict) or d.get('table') != self.pub.id:
            return False
        n, s = (np.zeros((4, 10, 10)), np.zeros((4, 10)))
        for k, v in d['n'].items():
            g, a, b = (int(c) for c in k)
            if not self.q[g, a, b] > 0 or not 0 <= float(v) < 1000000000.0:
                raise ValueError('a damaged count')
            n[g, a, b] = float(v)
        for k, v in d['score'].items():
            g, a = (int(c) for c in k)
            if not abs(float(v)) < 1000000000.0:
                raise ValueError('a damaged score')
            s[g, a] = float(v)
        self.n, self.score, self.seeded = (n, s, d.get('seeded') is True)
        return True

def letters_sym(keys):
    return ''.join((name(COL[c]) if c in COL else OTHER for c in keys))

def _rel(a, b):
    return (0 if beside(a, b) else 2) if ALL else rel(a, b)

def chain(kc, ctx):
    return ['', kc[0]] + [kc + ctx[:j] for j in range(len(ctx) + 1)]

class Person:
    A = (2.69, (2.35, 1.68, 4.5, 11.8, 3.19, 2.98, 570000.0, 4.85), 1.22, 950000.0, 950000.0, 950000.0)
    E = 0.277

    def __init__(self, tab, a=None, half=10000.0, weights=None, eps=0.0, etab=None, which=False):
        self.tab = tab
        if isinstance(etab, str) and etab == 'decoder':
            etab = tab
        elif etab is None or isinstance(etab, (int, float)):
            st = getattr(tab, 'stay', None)
            sc = (self.E if st is None else st.cover) if etab is None else float(etab)
            if not sc > 0:
                raise ValueError('the scale E is counted at must be above 0')
            etab = copy.copy(tab)
            etab.scale = sc
            etab.table_id = tab.id_at(sc) if hasattr(tab, 'id_at') else '%s x%g far%d' % (tab.T.get('version', '?'), sc, int(tab.far))
        self.etab = etab
        self.rule = 'ctx' if getattr(tab, 'ctxd', False) else None
        a = list(a or self.A)
        self.kinds = getattr(getattr(tab, 'C', None), 'rel', None) is not None
        if self.kinds:
            a[2] = max(float(a[2]), 950000.0)
        self.a0 = float(a[0])
        self.a1 = tuple((float(x) for x in a[1])) if isinstance(a[1], (tuple, list)) else (float(a[1]),) * len(KINDS)
        self.aL = tuple((float(x) for x in a[2:]))
        if min((self.a0,) + self.a1 + self.aL) <= 0 or len(self.aL) != LEVELS - 2:
            raise ValueError('a prior strength for each level, each above 0')
        self.depth = next((L for L in range(2, LEVELS) if self.aL[L - 2] >= STILL), LEVELS)
        self.half = float(half or 0)
        self.d = 0.5 ** (1.0 / self.half) if self.half > 0 else 1.0
        st = getattr(tab, 'stay', None)
        self.stay = Catch(st, 0.5 ** (1.0 / self.half) if self.half > 0 else 1.0) if st is not None else None
        self.w = dict(retyped=1.0, kept=1.0, mid=0.0 if st is None else 1.0)
        self.w.update(weights or {})
        pub = getattr(tab, 'which', None)
        self.which = Which(pub, self.d) if which and pub is not None else None
        pub = getattr(tab, 'spaces', None)
        self.spaces = Spaces(pub, self.d) if pub is not None else None
        self.eps = float(eps)
        self.idx, self.lev, self.keys_ = ({}, [[] for _ in range(LEVELS)], [])
        self.S = np.zeros(256)
        self.O = np.zeros(256)
        self.par = np.zeros(256, np.int64)
        self.n = 0
        self.k = 1.0
        self.words = 0
        self.slips = 0.0
        self.M = [1.0]
        self.ver = 0
        self.tag = ' p%x.0' % id(self)
        self.memo = {}
        self.ledger = []
        self.frozen = False
        self._at = None
        self._deep = False
        self._lv = [(np.zeros(0, np.int64), np.zeros(0, np.int64), np.zeros(0)) for _ in range(LEVELS)]
        self._key('')
        self.M = [1.0]

    def _key(self, key):
        i = self.idx.get(key)
        if i is None:
            i = self.n
            if i >= len(self.S):
                m = 2 * len(self.S)
                self.S = np.concatenate([self.S, np.zeros(m - len(self.S))])
                self.O = np.concatenate([self.O, np.zeros(m - len(self.O))])
                self.par = np.concatenate([self.par, np.zeros(m - len(self.par), np.int64)])
            self.idx[key] = i
            self.keys_.append(key)
            if len(key) > 2:
                self._deep = True
            self.par[i] = self.idx[key[:-1]] if key else -1
            self.lev[len(key)].append(i)
            self.n = i + 1
        return i

    def _add(self, arr, acc):
        k = self.k
        for key in sorted(acc, key=len):
            i = self._key(key)
            (self.S if arr == 'S' else self.O)[i] += acc[key] * k

    def tick(self):
        self.words += 1
        for x in (self.which, self.spaces, self.stay):
            if x is not None:
                x.tick()
        if self.d < 1.0:
            self.k /= self.d
            if self.k > 1e+100:
                self.S[:self.n] /= self.k
                self.O[:self.n] /= self.k
                self.ledger = [(g, x / self.k) for g, x in self.ledger]
                self.k = 1.0

    def events(self, sym, pre=None, tau=None):
        T = self.etab
        if hasattr(T, 'person_events'):
            return T.person_events(sym, pre, tau)
        kid = [int(c) if c.isdigit() else -1 for c in sym]
        n, out = (len(kid), {})

        def put(kc, ctx, p):
            if p > 0:
                out[kc, ctx] = out.get((kc, ctx), 0.0) + p
        for i, a in enumerate(kid):
            if a < 0:
                continue
            pl = T._place(i, n)
            c = ctx_at(sym, i)
            r = i
            while r and kid[r - 1] == a:
                r -= 1
            cr = ctx_at(sym, r)
            near = far = 0.0
            for b in range(10):
                if b != a and (T.far or abs(a - b) == 1):
                    if abs(a - b) == 1:
                        near += T.sub[a][b]
                    else:
                        far += T.sub[a][b]
            put('0%d' % a, c, near * T.subpl[pl])
            put('1%d' % a, c, far * T.subpl[pl])
            put('4%d' % a, cr, T.dbl)
            two = i and kid[i - 1] == a or (i + 1 < n and kid[i + 1] == a)
            if n > 1 and (not two):
                put('2%d' % a, c, T.dl[a] * T.delpl[pl])
            if i + 1 < n and kid[i + 1] >= 0:
                if kid[i + 1] == a:
                    put('3%d' % a, cr, T.del_double)
                else:
                    put('7%d' % a, c, T.swap[a][kid[i + 1]])
        for j in range(n + 1):
            p = kid[j - 1] if j else None
            q = kid[j] if j < n else None
            if (p is not None and p < 0) and (q is not None and q < 0):
                continue
            near, far = T._gap_keys(p if p is None or p >= 0 else None, q if q is None or q >= 0 else None)
            c = ctx_at(sym, j)
            for b in near:
                put('5%d' % b, c, T.near / len(near))
            for b in far:
                put('6%d' % b, c, T.farr / len(far))
        return out

    def chances(self, sym, pre=None, tau=None):
        acc, sc, dp = ({}, self.etab.scale, self.depth)
        for (kc, ctx), p in self.events(sym, pre, tau).items():
            p *= sc
            for g in chain(kc, ctx)[:dp]:
                acc[g] = acc.get(g, 0.0) + p
        self._add('S', acc)

    def slip(self, kc, ctx, w=1.0, provisional=False):
        if w <= 0:
            return
        g = chain(kc, ctx)[:self.depth]
        self._add('O', {x: w for x in g})
        if provisional:
            self.ledger.append((g, w * self.k))
        else:
            self.slips += w

    def label(self, typed, meant, w=1.0, caught=None):
        if self.which is not None:
            ev = which_of(typed, meant)
            if ev is not None:
                self.which.slip(ev, w)
        if self.stay is not None:
            s, sl = (one_slip(typed, meant), slip_of(typed, meant, self.rule))
            if sl is not None:
                self.stay.slip(int(sl[0][0]), after(typed, s) if caught is None else caught, caught is not None, w)

    def caught(self, typed, word, pre=()):
        T, n, out = (self.tab, len(typed), {})
        if any((word[:j] == typed for j in range(len(word) + 1))):
            return []
        code = lambda k: bytes((T.KEY0 + 2 * COL[c] if c in COL else T.KNOWN + 31 for c in k))
        for j in (n - 1, n, n + 1):
            if 0 <= j <= len(word):
                f = typed + word[j:]
                s, sl = (one_slip(f, word), slip_of(f, word, self.rule))
                if sl is None:
                    continue
                p = T._one(code(f), pre or None).get(code(word), 0.0) if getattr(T, 'ctxd', False) else 1.0
                if p > out.get(sl[0], (0.0,))[0]:
                    out[sl[0]] = (p, f, sl, max(0, after(f, s) - (len(word) - j)))
        z = sum((x[0] for x in out.values()))
        return [(f, sl, b, p / z) for p, f, sl, b in out.values()] if z > 0 else []

    def settle(self):
        for g, x in self.ledger:
            for key in g:
                i = self.idx[key]
                self.O[i] = max(0.0, self.O[i] - x)
        self.ledger = []

    def word(self, meant, slip=None, w=1.0, provisional=False, pre=None, tau=None):
        self.tick()
        if meant:
            self.chances(meant, pre, tau)
        if slip is not None:
            self.slip(slip[0], slip[1], w, provisional)

    def refresh(self):
        n, k = (self.n, self.k)
        S, O = (self.S[:n] / k, self.O[:n] / k)
        M = np.ones(n)
        m = np.ones(n)
        m[0] = (O[0] + self.a0) / (S[0] + self.a0)
        M[0] = m[0]
        for L in range(1, self.depth):
            ii, pp, a = self._lv[L]
            if len(ii) < len(self.lev[L]):
                new = np.asarray(self.lev[L][len(ii):], np.int64)
                na = [self.a1[int(self.keys_[i][0])] for i in new.tolist()] if L == 1 else [self.aL[L - 2]] * len(new)
                ii, pp, a = (np.concatenate([ii, new]), np.concatenate([pp, self.par[new]]), np.concatenate([a, na]))
                self._lv[L] = (ii, pp, a)
            if not len(ii):
                continue
            mp = M[pp]
            mm = (O[ii] + a) / (S[ii] * mp + a)
            m[ii] = mm
            M[ii] = mp * mm
        self.m = m
        moved = True
        if self.eps > 0 and self._at is not None and (len(self._at) <= n):
            old, k0 = (self._at, len(self._at))
            used = []
            for i in range(k0, n):
                j = i
                while j >= k0:
                    j = int(self.par[j])
                used.append(old[j])
            moved = bool(np.any(np.abs(np.log(M[:k0] / old)) > self.eps)) or (k0 < n and bool(np.any(np.abs(np.log(M[k0:] / np.asarray(used))) > self.eps)))
        if moved:
            self.M = M.tolist()
            self._at = M.copy()
            self.memo = {}
        if self.which is not None:
            m2 = np.array([[self.factor('%d%d' % (g, b), '') for b in range(10)] for g in (5, 6)])
            moved = self.which.publish(m2, 0.0 if moved else self.eps) or moved
        if self.spaces is not None and (self.spaces.refresh(self.M[0]) > self.eps or moved):
            self.spaces.take()
            moved = True
        if self.stay is not None and (self.stay.refresh() > self.eps or moved):
            self.stay.take()
            moved = True
        if moved:
            self.ver += 1
            self.tag = ' p%x.%d' % (id(self), self.ver)
        return moved

    def factor(self, kc, ctx):
        if not self._deep:
            ctx = ''
        key = kc + ctx
        v = self.memo.get(key)
        if v is None:
            idx, M = (self.idx, self.M)
            for j in range(len(ctx), -1, -1):
                i = idx.get(kc + ctx[:j])
                if i is not None and i < len(M):
                    v = M[i]
                    break
            else:
                i = idx.get(kc[0])
                v = M[i] if i is not None and i < len(M) else M[0]
            self.memo[key] = v
        return v

    @property
    def m0(self):
        return self.M[0]

    def path(self):
        n, k = (self.n, self.k)
        S, O = (self.S[:n] / k, self.O[:n] / k)
        M = np.asarray(self.M + [1.0] * (n - len(self.M)))
        out = {}
        for key, i in self.idx.items():
            if len(key) <= 2:
                par = self.par[i]
                E = S[i] * (M[par] if par >= 0 else 1.0)
                name = 'all' if not key else KINDS[int(key[0])] + ('' if len(key) == 1 else ' col%s' % key[1])
                out[name] = (float(M[i] / (M[par] if par >= 0 else 1.0)), float(O[i]), float(E))
        return out

    def table(self):
        return zlib.crc32(str(getattr(self.etab, 'table_id', '')).encode())

    def dump(self):
        n, k = (self.n, self.k)
        S, O = ((self.S[:n] / k).tolist(), (self.O[:n] / k).tolist())
        keys = [None] * n
        for key, i in self.idx.items():
            keys[i] = key
        out = {'version': VERSION, 'table': self.table(), 'words': self.words, 'slipped': round(self.slips, 3), 'half': self.half, 'e': {keys[i]: float('%.6g' % S[i]) for i in range(n) if S[i] > 0 or O[i] > 0}, 'o': {keys[i]: float('%.6g' % O[i]) for i in range(n) if O[i] > 0}}
        if self.which is not None:
            out['which'] = self.which.dump()
        if self.spaces is not None:
            out['spaces'] = self.spaces.dump()
        if self.stay is not None:
            out['stay'] = self.stay.dump()
        return out

    def load(self, d):
        try:
            if isinstance(d, dict) and d.get('version') == VERSION and isinstance(d.get('fixed'), dict):
                fx = {str(k): float(v) for k, v in d['fixed'].items() if float(v) > 0}
                for key in sorted(fx, key=len):
                    for j in range(len(key) + 1):
                        self._key(key[:j])
                M = [1.0] * self.n
                for i in sorted(range(self.n), key=lambda i: len(self.keys_[i])):
                    key = self.keys_[i]
                    M[i] = fx.get(key, M[self.par[i]] if key else 1.0)
                self.M, self.memo = (M, {})
                self.ver += 1
                self.tag = ' p%x.%d' % (id(self), self.ver)
                return True
            if not isinstance(d, dict) or d.get('version') != VERSION or d.get('table') != self.table():
                return False
            S, O = (d.get('e') or {}, d.get('o') or {})
            ok = lambda key: isinstance(key, str) and len(key) < self.depth and (not key or (key[0] in '01234567' and (len(key) < 2 or key[1].isdigit()) and all((c.isdigit() or c in 'so' for c in key[2:]))))

            def num(v):
                v = float(v)
                if not np.isfinite(v) or v < 0:
                    raise ValueError('a damaged count')
                return v
            es = {key: num(v) for key, v in S.items() if ok(key)}
            os_ = {key: num(v) for key, v in O.items() if ok(key)}
            words, slips = (int(d.get('words', 0) or 0), num(d.get('slipped', 0) or 0))
            for key in sorted(set(es) | set(os_), key=len):
                for j in range(len(key)):
                    self._key(key[:j])
            self._add('S', {key: v for key, v in es.items() if v > 0})
            self._add('O', {key: v for key, v in os_.items() if v > 0})
            self.words, self.slips = (words, slips)
            if self.which is not None:
                try:
                    self.which.load(d.get('which'))
                except Exception:
                    self.which = Which(self.which.pub, self.d)
            if self.spaces is not None:
                try:
                    self.spaces.load(d.get('spaces'))
                except Exception:
                    self.spaces = Spaces(self.spaces.R, self.d)
            if self.stay is not None:
                try:
                    self.stay.load(d.get('stay'))
                except Exception:
                    self.stay = Catch(self.stay.S, self.d)
            self.refresh()
            return True
        except Exception:
            return False

    def rebuild(self, C, lines):
        if self.kinds:
            return False
        from homerow.keymap import encode
        W, n, S0, O0, k0 = (sum(C.words.values()), 0, self.S.copy(), self.O.copy(), self.k)
        ws = []
        for text in lines:
            L = encode(' '.join(text.split()).lower())
            at = 0
            for x in L.split(' '):
                if x:
                    ws.append((letters_sym(x), pre_letters(L, at) if self.rule == 'ctx' else None))
                at += len(x) + 1
        if not W or len(ws) < 0.2 * W:
            return False
        self.S[:], self.O[:], self.k, self.ledger = (0.0, 0.0, 1.0, [])
        for sym, pre in ws:
            self.chances(sym, pre)
        f = (1.0 - self.d ** W) / (W * (1.0 - self.d)) if self.d < 1.0 else 1.0
        if self.stay is not None:
            self.stay = Catch(self.stay.S, self.stay.d)
            for k, v in C.cells.items():
                self._collected_stay(k.split(' '), v * f)
        self.S *= f * W / len(ws)
        freq = [1 + sum((sym.count(str(c)) for sym, _ in ws)) for c in range(10)]
        O, total = ({}, 0.0)
        for k, v in C.slips.items():
            q = k.split(' ')
            x = self.w.get(q[0], 0.0) * v
            for kc, y in self._collected(q, freq) if len(q) == 7 and x > 0 else ():
                total += x * y
                for g in chain(kc, '')[:self.depth]:
                    O[g] = O.get(g, 0.0) + x * y * f
        self._add('O', O)
        self.words, self.slips = (W, total)
        self.refresh()
        return True

    def _collected_stay(self, q, v):
        if len(q) != 6 or q[0] not in ('retyped', 'kept', 'mid'):
            return
        if q[0] == 'mid':
            for k, x in self.stay.S.names.get(q[1], {}).items():
                self.stay.slip(int(k[0]), int(q[5].rstrip('+') or 0) if q[5][:1].isdigit() else 0, True, v * x)
            return
        at = {'1': 1, '2': 2, '3': 3, '4-5': 4.5, '6-8': 7, '9+': 10}.get(q[2], 1)
        n = {'1-4': 3.5, '5-7': 6, '8+': 9.5}.get(q[4], 4)
        kind = {'near': 0, 'far': 1}.get(q[1], COLLECTED.get(q[1]))
        self.stay.slip(int(kind), 0 if q[3] == '1' else max(1, int(round(n - at))), False, v)

    def _collected(self, q, freq):
        kind, a, b = (q[1], *(int(x) if x.isdigit() else None for x in q[2:4]))
        if q[0] == 'mid' and self.stay is not None:
            col = {'a': a, 'b': b}
            x = [(k[0] + str(col[k[1]]), v) for k, v in self.stay.S.names.get(kind, {}).items() if col.get(k[1]) is not None]
            z = sum((v for _, v in x))
            return [(kc, v / z) for kc, v in x]
        if kind in ('near', 'far') and a is not None and (b is not None):
            return [('%d%d' % (rel(a, b) != 0 if self.rule == 'ctx' else kind == 'far', a), 1.0)]
        if kind in ('missed', 'double', 'swapped') and a is not None:
            return [(COLLECTED[kind] + str(a), 1.0)]
        if kind not in ('doubled', 'stray', 'strayfar') or b is None:
            return []
        if kind == 'stray' and b in (4, 5) and (self.rule == 'ctx'):
            own, across, before = (3, 5, q[6][-1:]) if b == 4 else (6, 4, q[6][-1:])
            near = 1.0 if before == str(own) else freq[own] / sum(freq) if before == str(across) else freq[own] / (freq[own] + freq[across])
            return [('5%d' % b, near), ('6%d' % b, 1.0 - near)]
        return [(COLLECTED[kind] + str(b), 1.0)]

class View:
    __slots__ = ('idx', 'M', 'n', 'ver', 'tag', 'memo', '_deep', 'which', 'spaces', 'stay')

    def __init__(self, P):
        self.idx, self.M, self.n, self.ver, self._deep = (P.idx, array('d', P.M), P.n, P.ver, P._deep)
        self.tag = ' v%x.%d' % (id(P), P.words)
        self.memo = {}
        self.which = self.spaces = self.stay = None
    factor = Person.factor

def settings(env=None):
    env = os.environ if env is None else env
    out = {}
    a = env.get('HOMEROW_SLIPS_ONLINE_A', '').strip()
    if a:
        x = a.split(',')
        if len(x) != LEVELS:
            raise ValueError('HOMEROW_SLIPS_ONLINE_A needs %d numbers' % LEVELS)
        out['a'] = [float(v) if '/' not in v else tuple((float(y) for y in v.split('/'))) for v in x]
        if isinstance(out['a'][1], tuple) and len(out['a'][1]) != len(KINDS):
            raise ValueError('HOMEROW_SLIPS_ONLINE_A: %d kinds' % len(KINDS))
    h = env.get('HOMEROW_SLIPS_ONLINE_HALF', '').strip()
    if h:
        out['half'] = float(h)
    w = env.get('HOMEROW_SLIPS_ONLINE_W', '').strip()
    if w:
        out['weights'] = {k.strip(): float(v) for k, _, v in (x.partition('=') for x in w.split(',')) if k.strip()}
    e = env.get('HOMEROW_SLIPS_ONLINE_EPS', '').strip()
    if e:
        out['eps'] = float(e)
    if env.get('HOMEROW_SLIPS_ONLINE_WHICH', '').strip() not in ('', '0'):
        out['which'] = True
    p = env.get('HOMEROW_SLIPS_ONLINE_E', '').strip()
    if p == 'decoder':
        out['etab'] = 'decoder'
    elif p and _number(p):
        out['etab'] = float(p)
    elif p:
        import json
        from homerow.sentence.sliptab import Tab
        with open(os.path.expanduser(p), encoding='utf-8') as f:
            out['etab'] = Tab(json.load(f), scale=1.0)
    return out

def _number(x):
    try:
        float(x)
        return True
    except ValueError:
        return False

def pre_letters(line, s):
    from homerow.sentence.slipctxtab import OTHER, SPACE, START
    if ALL:
        SPACE, START, OTHER = (len(HOME) + 1, len(HOME) + 2, len(HOME) + 3)
    out = []
    for c in reversed(line[max(0, s - 3):s]):
        if c == '\n':
            out.append(START)
            break
        out.append(COL[c] if c in COL else SPACE if c == ' ' else OTHER)
    if len(out) < 3 and (not out or out[-1] != START) and (s - len(out) <= 0):
        out.append(START)
    return tuple(reversed(out[:3]))

def which_of(typed, meant):
    s = one_slip(typed, meant)
    if s is None:
        return None
    kind, a, b, i = s
    if kind in ('near', 'far'):
        return (0 if rel(a, b) == 0 else 1, a, b)
    if kind in ('doubled', 'stray', 'strayfar'):
        nb = tuple(sorted({COL[c] for c in (typed[i - 1] if i else '', typed[i + 1] if i + 1 < len(typed) else '') if c in COL}))
        if b in nb or not nb:
            return None
        r = {rel(q, b) for q in nb}
        return (2, nb, b) if 0 in r else None if 1 in r else (3, nb, b)
    return None

def slip_of(typed, meant, rule=None):
    s = one_slip(typed, meant)
    if s is None:
        return None
    kind, a, b, i = s
    if rule == 'ctx':
        if kind in ('near', 'far'):
            kind = 'near' if _rel(a, b) == 0 else 'far'
        elif kind in ('doubled', 'stray', 'strayfar'):
            nb = {COL[c] for c in (typed[i - 1] if i else '', typed[i + 1] if i + 1 < len(typed) else '') if c in COL}
            kind = 'doubled' if b in nb else 'stray' if any((_rel(b, q) == 0 for q in nb)) else 'strayfar'
    col = b if kind in ('doubled', 'stray', 'strayfar') else a
    return (COLLECTED[kind] + name(col), ctx_at(letters_sym(typed), i))
