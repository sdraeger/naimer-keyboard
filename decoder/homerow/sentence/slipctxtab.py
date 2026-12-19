# The decoder's slip readings with the slip model by context in place of the table's rates by column.
import math
import os
import zlib
import numpy as np
from homerow.sentence import slipctx as SC
from homerow.sentence import sliptab as ST
from homerow.sentence.sliptab import DELK, SUBK, ctx_at
SUBN, SUBM, SUBF, DEL, DELD, SWAP, INSD, INSSC, INSN, INSM, INSF = range(11)
PK = '01123744566'
END, SAME, SPACE, START, OTHER, UNKNOWN = (SC.END, SC.SAME, SC.SPACE, SC.START, SC.OTHER, SC.UNKNOWN)
NC, NPL, NP, NT = (SC.NC, SC.NPL, SC.NP, SC.NT)
ONE = (1.0,) * 11

def rel(a, b):
    if abs(a - b) == 1 and (a < 5) == (b < 5):
        return 0
    return 1 if a + b == 9 else 2
NEAR = tuple((tuple((b for b in range(10) if b != a and rel(a, b) == 0)) for a in range(10)))

def place(i, n):
    return 3 if n == 1 else 0 if i == 0 else 2 if i == n - 1 else 1

def ins_sets(nb):
    D = frozenset(nb)
    N = frozenset((k for q in nb for k in NEAR[q])) - D
    M = frozenset((9 - q for q in nb)) - D - N
    F = frozenset(range(10)) - D - N - M
    return (D, N, M, F)
INS = {}

def _ins(nb):
    k = tuple(sorted(nb))
    s = INS.get(k)
    if s is None:
        s = INS[k] = ins_sets(nb)
    return s

class Ctx:

    def __init__(self, path=None):
        path = path or os.path.join(SC.HERE, 'slipctx.npz')
        with open(path, 'rb') as f:
            self.version = '%08x' % zlib.crc32(f.read())
        z = np.load(path)
        P = int(z['places']) if 'places' in z.files else 10
        self.nplaces, self.nc, self.np = (P, P + 1, P + 4)
        self.end = self.same = P
        self.space, self.start, self.other = (P + 1, P + 2, P + 3)
        self.cols = str(z['cols']) if 'cols' in z.files else None
        self.rel = None
        if 'rel' in z.files:
            self.rel = tuple((tuple((int(x) for x in row)) for row in z['rel']))
            self.near = tuple((tuple((b for b in range(P) if b != a and self.rel[a][b] == 0)) for a in range(P)))
            self.mirror = tuple((tuple((b for b in range(P) if b != a and self.rel[a][b] == 1)) for a in range(P)))
            self._ins = {}
        NP_ = self.np
        N4 = z['N4'].astype(np.float64)
        a = [float(x) for x in z['alpha']]
        up = lambda N: N.reshape(-1, NP_, SC.NK).sum(1)
        N3 = up(N4)
        N2 = up(N3)
        N1 = up(N2)
        d1 = np.arange(SC.ND * self.nc * NPL)
        grp = d1 // (self.nc * NPL) * 2 + (d1 // NPL % self.nc == self.end)
        N0 = np.stack([N1[grp == r].sum(0) for r in range(4)])
        P0 = (N0 + 0.5) / (N0 + 0.5).sum(1, keepdims=True)
        P1 = (N1 + a[1] * P0[grp]) / (N1.sum(1, keepdims=True) + a[1])
        P2 = (N2 + a[2] * np.repeat(P1, NP_, 0)) / (N2.sum(1, keepdims=True) + a[2])
        P3 = (N3 + a[3] * np.repeat(P2, NP_, 0)) / (N3.sum(1, keepdims=True) + a[3])
        P4 = (N4 + a[4] * np.repeat(P3, NP_, 0)) / (N4.sum(1, keepdims=True) + a[4])
        self.P = [P1[:, 1:].astype(np.float32), P2[:, 1:].astype(np.float32), P3[:, 1:].astype(np.float32), P4[:, 1:].astype(np.float32)]
        self.g1 = [tuple((float(x) for x in z['g1'][t, 1:])) for t in range(NT)]

    def relation(self, a, b):
        return rel(a, b) if self.rel is None else self.rel[a][b]

    def ins(self, nb):
        if self.rel is None:
            return _ins(nb)
        k = tuple(sorted(nb))
        s = self._ins.get(k)
        if s is None:
            D = frozenset(nb)
            N = frozenset((b for q in nb for b in self.near[q])) - D
            M = frozenset((b for q in nb for b in self.mirror[q])) - D - N
            s = self._ins[k] = (D, N, M, frozenset(range(self.nplaces)) - D - N - M)
        return s
_CTX = {}

def load(path=None):
    k = path or ''
    if k not in _CTX:
        _CTX[k] = Ctx(path)
    return _CTX[k]

class CtxTab(ST.Tab):
    ctxd = True

    def __init__(self, T, ctx=None, scale=1.0, timing=True, sc=False, **kw):
        super().__init__(T, scale=scale, **kw)
        self.C = ctx if ctx is not None else load()
        self.timing, self.sc = (bool(timing), bool(sc))
        self.table_id = self.id_at(self.scale)
        self._version = self.table_id
        self._rows = {}
        self.g1 = self.C.g1
        C = self.C
        self.places = range(C.nplaces)
        self.relf = rel if C.rel is None else C.relation
        self.insf = _ins if C.rel is None else C.ins
        self.marks = (7, 8, 9)
        sub = self.sub
        P = C.nplaces
        self.share = [[0.0] * P for _ in range(P)]
        for a in range(P):
            for k in (0, 2):
                bs = [b for b in range(P) if b != a and self.relf(a, b) == k]
                t = sum((sub[a][b] for b in bs))
                for b in bs:
                    self.share[a][b] = sub[a][b] / t if t > 0 else 1.0 / len(bs)
            if C.rel is None:
                self.share[a][9 - a] = 1.0
            else:
                for b in C.mirror[a]:
                    self.share[a][b] = 1.0 / len(C.mirror[a])

    def id_at(self, s):
        return '%s ctx-%s x%g far%d sc%d' % (self.T.get('version', '?'), self.C.version, s, int(self.far), int(self.sc))

    def _row(self, dn, col, pl, B, j, padded):
        C = self.C
        if j >= 3 or padded:
            p1 = B[j - 1] if j >= 1 else C.start
            p2 = B[j - 2] if j >= 2 else C.start
            p3 = B[j - 3] if j >= 3 else C.start
            d = 3
        else:
            d = j
            p1 = B[j - 1] if j >= 1 else None
            p2 = B[j - 2] if j >= 2 else None
            p3 = None
        if col != C.end and p1 == col:
            p1 = C.same
        i = (dn * C.nc + col) * NPL + pl
        if d >= 1:
            i = i * C.np + p1
            if d >= 2:
                i = i * C.np + p2
                if d >= 3:
                    i = i * C.np + p3
        key = i * 4 + d
        r = self._rows.get(key)
        if r is None:
            if len(self._rows) > 400000:
                self._rows.clear()
            r = self._rows[key] = tuple((float(x) for x in self.C.P[d][i]))
        return r

    def _places(self, B, L, padded, n):
        out = []
        NP_, START_, SAME_ = (self.C.np, self.C.start, self.C.same)
        for i in range(n + 1):
            j = L + i
            if j >= 3 or padded:
                p1 = B[j - 1] if j >= 1 else START_
                p2 = B[j - 2] if j >= 2 else START_
                p3 = B[j - 3] if j >= 3 else START_
                out.append((3, NP_ * NP_ * NP_, (p1 * NP_ + p2) * NP_ + p3, (SAME_ * NP_ + p2) * NP_ + p3, p1))
            elif j == 2:
                out.append((2, NP_ * NP_, B[1] * NP_ + B[0], SAME_ * NP_ + B[0], B[1]))
            elif j == 1:
                out.append((1, NP_, B[0], SAME_, B[0]))
            else:
                out.append((0, 1, 0, 0, None))
        return out

    def _rp(self, dn, col, pl, ps):
        d, mult, tail, ts, p1 = ps
        i = ((dn * self.C.nc + col) * NPL + pl) * mult + (ts if col == p1 else tail)
        key = i * 4 + d
        r = self._rows.get(key)
        if r is None:
            if len(self._rows) > 400000:
                self._rows.clear()
            r = self._rows[key] = tuple((float(x) for x in self.C.P[d][i]))
        return r

    def _setup(self, it, pre, tau):
        kid = self._kid(it)
        OTHER_ = self.C.other
        S = [OTHER_ if v == 111 else v - 48 for v in it.translate(self.symtab)]
        if pre is not None:
            pre = [int(x) for x in pre][-3:]
        B = (pre or []) + S
        L = len(pre) if pre is not None else 0
        padded = pre is not None and (L >= 3 or (L > 0 and pre[0] == self.C.start))
        if self.timing and tau is not None:
            g1 = self.g1
            F = [g1[UNKNOWN if j >= len(tau) or tau[j] is None else int(tau[j])] for j in range(len(it))]
            fend = g1[UNKNOWN]
        else:
            F, fend = (None, None)
        return (kid, B, L, padded, F, fend)

    def _exact(self, it, kid, B, L, padded, F, fend):
        n = len(it)
        out = []
        sc = self.sc
        PS = self._places(B, L, padded, n)
        for i, a in enumerate(kid):
            if a < 0:
                continue
            f = F[i] if F is not None else ONE
            dn = 1 if i + 1 < n and kid[i + 1] == a else 0
            r = self._rp(dn, a, place(i, n), PS[i])
            ca = str(a)
            out.append((i, '0' + ca, r[SUBN] * f[SUBN]))
            out.append((i, '1' + ca, r[SUBM] * f[SUBM] + r[SUBF] * f[SUBF]))
            if n > 1:
                out.append((i, '2' + ca, r[DEL] * f[DEL]))
                out.append((i, '3' + ca, r[DELD] * f[DELD]))
            if i + 1 < n and kid[i + 1] >= 0 and (kid[i + 1] != a):
                out.append((i, '7' + ca, r[SWAP] * f[SWAP]))
            nb = {a}
            if i and kid[i - 1] >= 0:
                nb.add(kid[i - 1])
            self._ins_events(out, i, r, f, nb, sc)
        if n:
            r = self._rp(0, self.C.end, 4, PS[n])
            self._ins_events(out, n, r, fend or ONE, {kid[n - 1]} if kid[n - 1] >= 0 else set(), sc)
        return out

    def _ins_events(self, out, i, r, f, nb, sc):
        D, N, M, F_ = self.insf(nb)
        x = r[INSD] * f[INSD] + (r[INSSC] * f[INSSC] if sc else 0.0)
        for b in D:
            out.append((i, '4%d' % b, x / len(D)))
        if N:
            x = r[INSN] * f[INSN] / len(N)
            for b in N:
                out.append((i, '5%d' % b, x))
        if M:
            x = r[INSM] * f[INSM] / len(M)
            for b in M:
                out.append((i, '6%d' % b, x))
        if F_:
            x = r[INSF] * f[INSF] / len(F_)
            for b in F_:
                out.append((i, '6%d' % b, x))

    def mass(self, it, pre=None, tau=None):
        it = bytes(it)
        kid, B, L, padded, F, fend = self._setup(it, pre, tau)
        ev = self._exact(it, kid, B, L, padded, F, fend)
        P = self._on()
        if P is None:
            m = sum((p for _, _, p in ev))
        else:
            f = P.factor
            sym = it.translate(self.symtab).decode('latin-1')
            cx = [ctx_at(sym, i) for i in range(len(it) + 1)]
            m = sum((p * f(kc, cx[i]) for i, kc, p in ev))
        return min(0.9, m * self.scale)

    def person_events(self, sym, pre=None, tau=None):
        it = bytes((self.KEY0 + 2 * int(c) if c.isdigit() else self.KNOWN + 31 for c in sym))
        kid, B, L, padded, F, fend = self._setup(it, pre, tau)
        out = {}
        for i, kc, p in self._exact(it, kid, B, L, padded, F, fend):
            if p > 0:
                k = (kc, ctx_at(sym, i))
                out[k] = out.get(k, 0.0) + p
        return out

    def _one(self, it, pre=None, tau=None):
        K0 = self.KEY0
        it = bytes(it)
        n, s = (len(it), self.scale)
        kid, B, L, padded, F, fend = self._setup(it, pre, tau)
        PS = self._places(B, L, padded, n)
        rp = self._rp
        P = self._on()
        if P is not None:
            pf, memo = (P.factor, P.memo)
            sym = it.translate(self.symtab).decode('latin-1')
            cx = [ctx_at(sym, i) for i in range(n + 1)]
        out = {}
        sc = self.sc
        places, relf, insf, END_ = (self.places, self.relf, self.insf, self.C.end)

        def add(code, p):
            if p > 0:
                out[code] = out.get(code, 0.0) + p
        caps = any((k >= 0 and (t - K0) % 2 for t, k in zip(it, kid)))
        for i in range(n):
            b = kid[i]
            if b < 0:
                continue
            sh = (it[i] - K0) % 2
            f = F[i] if F is not None else ONE
            pl = place(i, n)
            nxt = kid[i + 1] if i + 1 < n else -2
            for a in places:
                if a == b:
                    continue
                k = relf(a, b)
                if not self.far and k:
                    continue
                r = rp(1 if nxt == a else 0, a, pl, PS[i])
                kd = SUBN + k
                q = r[kd] * f[kd] * self.share[a][b]
                if P is not None:
                    kc = SUBK[k == 0][a]
                    v = memo.get(kc + cx[i])
                    q *= v if v is not None else pf(kc, cx[i])
                add(it[:i] + bytes([K0 + 2 * a + sh]) + it[i + 1:], s * q)
            if nxt >= 0 and nxt != b:
                r = rp(0, nxt, pl, PS[i])
                q = r[SWAP] * f[SWAP]
                if P is not None:
                    q *= pf('7%d' % nxt, cx[i])
                add(it[:i] + bytes([it[i + 1], it[i]]) + it[i + 2:], s * q)
            if n > 1:
                if i and kid[i - 1] == b:
                    continue
                nm = n - 1
                if nxt == b:
                    dn = 1 if i + 2 < n and kid[i + 2] == b else 0
                    r = rp(dn, b, place(i, nm), PS[i])
                    nb = {b} | ({kid[i - 1]} if i and kid[i - 1] >= 0 else set())
                    q = (r[INSD] * f[INSD] + (r[INSSC] * f[INSSC] if sc else 0.0)) / len(nb)
                    if P is not None:
                        q *= pf('4%d' % b, cx[i])
                else:
                    if nxt >= 0:
                        col, pl2 = (nxt, place(i, nm))
                        dn = 1 if i + 2 < n and kid[i + 2] == nxt else 0
                    else:
                        col, pl2, dn = (END_, 4, 0)
                    r = rp(dn, col, pl2, PS[i])
                    nb = {x for x in (kid[i - 1] if i else -1, nxt) if x >= 0}
                    D, N, M, F_ = insf(nb)
                    if b in N:
                        q, kc = (r[INSN] * f[INSN] / len(N), '5%d' % b)
                    elif b in M:
                        q, kc = (r[INSM] * f[INSM] / len(M), '6%d' % b)
                    elif b in F_:
                        q, kc = (r[INSF] * f[INSF] / len(F_), '6%d' % b)
                    else:
                        q, kc = (0.0, None)
                    if P is not None and kc is not None:
                        q *= pf(kc, cx[i])
                add(it[:i] + it[i + 1:], s * q)
        nm = n + 1
        for j in range(n + 1):
            left = kid[j - 1] if j else -2
            right = kid[j] if j < n else -2
            f = (F[j] if j < n else fend) if F is not None else ONE
            pl = place(j, nm)
            for k in places:
                if left == k:
                    continue
                if right == k:
                    kd, dn = (DELD, 1)
                else:
                    kd, dn = (DEL, 0)
                r = rp(dn, k, pl, PS[j])
                p = r[kd] * f[kd]
                if P is not None:
                    kc = DELK[kd == DELD][k]
                    v = memo.get(kc + cx[j])
                    p *= v if v is not None else pf(kc, cx[j])
                p *= s
                for sh in (0, 1) if caps or j == 0 else (0,):
                    add(it[:j] + bytes([K0 + 2 * k + sh]) + it[j:], p)
        for m in range(min(4, n) if self.spell else 0):
            if m and kid[n - m] not in self.marks:
                break
            for code, rr in self.spell.get(bytes((k if k >= 0 else 255 for k in kid[:n - m])), ()):
                c = bytearray(code)
                if kid[0] >= 0 and K0 <= c[0] < self.KNOWN:
                    c[0] += (it[0] - K0) % 2
                add(bytes(c) + it[n - m:], rr)
        out.pop(it, None)
        return out

    def readings(self, it, slip=None, maxslip=None, exact=False, pre=None, tau=None):
        pre = pre if pre is not None else getattr(it, 'pre', None)
        tau = tau if tau is not None else getattr(it, 'tau', None)
        it = bytes(it)
        n = len(it)
        off = self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0)
        if off or not 0 < n <= (maxslip or self.maxslip) or (not any((k >= 0 for k in self._kid(it)))):
            return [(it, 0.0)]
        e = math.log1p(-self.mass(it, pre, tau))
        if exact:
            return [(it, e)]
        return [(it, e)] + [(c, math.log(p)) for c, p in self._one(it, pre, tau).items()]

    def rare_readings(self, it, slip=None, pre=None, tau=None):
        g = self.rare_parts(it, slip, pre, tau)
        while True:
            try:
                next(g)
            except StopIteration as e:
                return e.value

    def rare_parts(self, it, slip=None, pre=None, tau=None):
        pre = pre if pre is not None else getattr(it, 'pre', None)
        tau = tau if tau is not None else getattr(it, 'tau', None)
        it = bytes(it)
        n = len(it)
        if self.scale <= 0 or (slip is not None and slip.get('rate', 1) <= 0) or (not 3 <= n <= 14):
            return []
        one = self._one(it, pre, tau)
        best = {}
        l2 = math.log(self.second)
        for k, (code, p) in enumerate(one.items(), 1):
            if k % ST.PART == 0:
                yield
            if len(code) > n and n < 5:
                continue
            two = self._one(code, pre, None)
            z = sum(two.values())
            if z <= 0:
                continue
            c1 = math.log(p) + l2 - math.log(z)
            for code2, p2 in two.items():
                if len(code2) > n + 1 or (len(code) > n and len(code2) > n):
                    continue
                c = c1 + math.log(p2)
                if best.get(code2, -1e+30) < c:
                    best[code2] = c
        best.pop(it, None)
        for code in one:
            best.pop(code, None)
        return list(best.items())

def pre_of(words, b, symtab, tab=None):
    C = getattr(tab, 'C', None)
    START_, SPACE_, OTHER_ = (START, SPACE, OTHER) if C is None else (C.start, C.space, C.other)
    out = []
    i = b
    while len(out) < 3:
        if words[i][0] != ' ':
            out.append(START_)
            break
        out.append(SPACE_)
        i -= 1
        if i < 0:
            out.append(START_)
            break
        for t in reversed(bytes(words[i][1])):
            if len(out) >= 3:
                break
            v = symtab[t]
            out.append(OTHER_ if v == 111 else v - 48)
    return tuple(reversed(out[:3]))
