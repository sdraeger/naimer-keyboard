# Both hands' keys beside the ten home keys, so that one line can hold keys typed by one hand alone and by both.
import bisect
import json
import os
import numpy as np
from homerow import hands as H
from homerow import keymap as KM
from homerow.sentence import rows as R
from homerow.sentence import search as SD
LEFT0, RIGHT0 = (223, 73)
HELD0, HELD1 = (SD.KNOWN, SD.KNOWN + 95)
PLAIN4 = (99, 103)
HANDS = ('left', 'right')
MOST_WAYS = 4096

def layout():
    return getattr(KM, 'LAYOUT', '') or 'norman'

class Pre(tuple):
    pass

class HandTokens(SD.Tokens):

    def __init__(self, ten, code_of, unknown):
        self.unknown = unknown
        self._index(ten.S, code_of)
        self.NL = ten.NL

    def goes_on(self, s, p):
        return p.translate(self.unknown) in self.more[s]

    def get(self, s, code):
        a = self.by[s].get(code.translate(self.unknown))
        held = [(j + s, chr(b - HELD0 + 32)) for j, b in enumerate(code) if HELD0 <= b < HELD1]
        if a is None or not held:
            return a
        a = a[[all((self.S[i][j] == c for j, c in held)) for i in a]]
        return a if len(a) else None

class Hand:

    def __init__(self, hand, base, ten, tab):
        self.name, self.base, self.end, self.tab = (hand, base, base + 30, tab)
        t = H.map_tables(layout(), hand)
        self.names, self.key_of = (t['HOME_KEYS'], t['KEY_OF'])
        self.idx = {k: i for i, k in enumerate(self.names)}
        plain, up = (H.unshifted(t), H.shifts(t))
        self.cands = {}
        for k, p in self.idx.items():
            self.cands[p, 0], self.cands[p, 1] = (plain[k], up[k])
        self.unshifted = {k: frozenset(v) for k, v in plain.items()}
        self.shifts = {k: frozenset(v) for k, v in up.items()}
        self.CODE = coding(t, self.idx, base)
        self.UNKNOWN = bytes((self.CODE[chr(b - HELD0 + 32)] if HELD0 <= b < HELD1 else b for b in range(256)))
        self.T = HandTokens(ten, self.code_of, self.UNKNOWN)
        self.idx_ways = []
        for s in (0, 1):
            d = {c: v for c, v in self.T.by[s].items() if not (s == 0 and c[:1] == bytes([SD.SP]))}
            codes = sorted(d)
            self.idx_ways.append((codes, [d[c] for c in codes]))

    def code_of(self, s):
        try:
            return bytes((self.CODE[c] for c in s))
        except KeyError:
            return None

    def has(self, t):
        return self.base <= t < self.end

    def held(self, t):
        p, s = divmod(t - self.base, 2)
        return [HELD0 + ord(c) - 32 for c in self.cands[p, s]]

def coding(t, idx, base):
    code = {chr(o): R.CHAR0 + o - 32 for o in range(32, 127)}
    for o in range(*PLAIN4):
        code[chr(o - R.CHAR0 + 32)] = HELD0 + o - R.CHAR0
    for c, k in t['KEY_OF'].items():
        code[c] = base + 2 * idx[k] + int(c.isupper() or c in t['SHIFTED'])
    return code

class MixTokens:

    def __init__(self, u):
        self.u = u
        ten = u.ten
        self.S, self.space, self.NL, self.unknown = (ten.S, ten.space, ten.NL, ten.unknown)
        self._memo = {}

    def ways(self, s, p, whole):
        k = (s, p, whole)
        r = self._memo.get(k)
        if r is not None:
            return r
        if len(self._memo) > 50000:
            self._memo.clear()
        u = self.u
        best = None
        for T, alts in ((u.ten, u.alts_ten), (u.left.T, u.alts_left), (u.right.T, u.alts_right)):
            n = 1
            for t in p:
                n *= len(alts(t))
            if best is None or n < best[0]:
                best = (n, T, alts)
        _, T, alts = best
        more, by, U = (T.more[s], T.by[s], T.unknown)
        ways = [b'']
        for i, t in enumerate(p):
            last = i == len(p) - 1
            nxt = []
            for w in ways:
                for a in alts(t):
                    x = w + bytes([a])
                    nx = x.translate(U)
                    if nx in more or (last and (whole or nx in by)):
                        nxt.append(x)
            ways = nxt[:MOST_WAYS]
            if not ways:
                break
        r = self._memo[k] = [(T, x) for x in ways]
        return r

    def goes_on(self, s, p):
        return any((T.goes_on(s, x) for T, x in self.ways(s, p, True)))

    def get(self, s, code):
        out = [a for a in (T.get(s, x) for T, x in self.ways(s, code, False)) if a is not None]
        if not out:
            return None
        if len(out) == 1:
            return out[0]
        a = np.concatenate(out)
        _, first = np.unique(a, return_index=True)
        return a[np.sort(first)]

class Union:

    def __init__(self, ten, tabs):
        self.ten = ten
        self.left = Hand('left', LEFT0, ten, tabs['left'])
        self.right = Hand('right', RIGHT0, ten, tabs['right'])
        self.mix = MixTokens(self)
        st, shk, cols = (bytearray(SD.STAND), bytearray(SD.SHK), bytearray(SD.COLS))
        for h in (self.left, self.right):
            for k in range(h.base, h.end):
                st[k] = shk[k] = (k - h.base) % 2
                cols[k] = k - (k - h.base) % 2
        st = bytes(st)
        self.codes = SD.Codes(st, bytes((st[k] | SD.MARK[k] for k in range(256))), SD.HELD, SD.HELD_M, bytes(shk), bytes(cols))
        self.odd = frozenset((R.CHAR0 + ord(c) - 32 for c in KM.KEY_OF if 32 < ord(c) < 127 and (not (c in self.left.key_of and c in self.right.key_of))))

    @staticmethod
    def held(c, h):
        return HELD0 + ord(c) - 32 if c in h.key_of else h.CODE.get(c)

    def remap(self, codes):
        lo, hi = PLAIN4
        if not any((lo <= t < hi for t in codes)):
            return codes
        return [t + HELD0 - R.CHAR0 if lo <= t < hi else t for t in codes]

    def hand_of(self, t):
        return self.left if self.left.has(t) else self.right if self.right.has(t) else None

    def maps(self, it):
        out = set()
        for t in it:
            if R.KEY0 <= t < HELD0:
                out.add('t')
            elif self.left.has(t):
                out.add('l')
            elif self.right.has(t):
                out.add('r')
            elif t in self.odd:
                out.add('o')
        return out

    def owns(self, a, b=None):
        m = self.maps(bytes(a) + (bytes(b) if b is not None else b''))
        return bool(m - {'t'})

    def one(self, it):
        m = self.maps(it)
        if m <= {'l', 'o'} and 'l' in m:
            return self.left
        if m <= {'r', 'o'} and 'r' in m:
            return self.right
        return None

    def alts_ten(self, t):
        h = self.hand_of(t)
        if h is not None:
            return h.held(t)
        if t in self.odd:
            return [HELD0 + t - R.CHAR0]
        return [t]

    def _ten_held(self, t):
        k, s = divmod(t - R.KEY0, 2)
        return [HELD0 + ord(c) - 32 for c in R.CANDS[KM.HOME_KEYS[k], s]] or [t]

    def alts_left(self, t):
        if R.KEY0 <= t < HELD0:
            return self._ten_held(t)
        if self.right.has(t):
            return self.right.held(t)
        return [t]

    def alts_right(self, t):
        if R.KEY0 <= t < HELD0:
            return self._ten_held(t)
        if self.left.has(t):
            return self.left.held(t)
        return [t]

    def tokens(self, a):
        h = self.one(a)
        return h.T if h is not None else self.mix

    def pre(self, words, b):
        from homerow.sentence.slipctxtab import pre_of
        pt = pre_of(words, b, SD.TAB.symtab, SD.TAB)
        if not self.owns(words[b][1]):
            return pt
        return Pre((pt, pre_of(words, b, self.left.tab.symtab, self.left.tab), pre_of(words, b, self.right.tab.symtab, self.right.tab)))

    @staticmethod
    def _rd(tab, it, slip, exact, pre, tau):
        if SD._ctxd():
            return tab.readings(it, slip, exact=exact, pre=pre, tau=tau)
        return tab.readings(it, slip, exact=exact)

    def readings(self, it, slip, exact=False, pre=None, tau=None):
        it = bytes(it)
        pt, pl, pr = pre if isinstance(pre, Pre) else (None, None, None)
        h = self.one(it)
        if h is not None:
            return self._rd(h.tab, it, slip, exact, pl if h is self.left else pr, tau)
        m = self.maps(it)
        parts = [self._rd(SD.TAB, it, slip, exact, pt, tau)] if 't' in m else []
        if 'l' in m:
            parts.append(self._rd(self.left.tab, it, slip, exact, pl, tau))
        if 'r' in m:
            parts.append(self._rd(self.right.tab, it, slip, exact, pr, tau))
        if not parts:
            return [(it, 0.0)]
        x0 = sum((p[0][1] for p in parts))
        out = {}
        for p in parts:
            others = x0 - p[0][1]
            for c, y in p[1:]:
                v = y + others
                out[c] = v if c not in out else float(np.logaddexp(out[c], v))
        out.pop(it, None)
        return [(it, x0)] + list(out.items())

    def rare_readings(self, it, slip, pre=None, tau=None):
        h = self.one(it)
        if h is None:
            return []
        p = (pre[1] if h is self.left else pre[2]) if isinstance(pre, Pre) else None
        return h.tab.rare_readings(it, slip, p, tau) if SD._ctxd() else h.tab.rare_readings(it, slip)

    def taker(self, it):
        return SD.taker(it, self.codes)

    @staticmethod
    def _key(a, b, rare, pre, tau):
        if SD._ctxd():
            return ('marks', a, b, rare, pre, None if tau is None else tuple(tau))
        return ('marks', a, b, rare)

    def word(self, o, a, b=None, rare=False, pre=None, tau=None):
        a, b, W = (bytes(a), None if b is None else bytes(b), o._trees())
        k = self._key(a, b, rare, pre, tau)
        if k not in W:
            h = self.one(a if b is None else a + b)
            if rare == 'exact':
                rd = self.readings(a, o.slip, exact=True, pre=pre, tau=tau)[:1]
            elif rare:
                rd = self.rare_readings(a, o.slip, pre, tau)
            elif b is not None:
                rd = h.tab.joined_readings(a, b, o.slip) if h is not None else []
            else:
                rd = self.readings(a, o.slip, pre=pre, tau=tau)
                h = self.one(a)
                if o.joined and h is not None:
                    rd = rd + h.tab.split_readings(a, o.slip)
            if SD.TAKES and b is None and (rare != 'exact'):
                rd = [z for z, x in zip(rd, self.taker(a).many([c for c, _ in rd])) if x]
            W[k] = SD.Word(rd, o, T=self.tokens(a if b is None else a + b)) if rd else None
        return W[k]

    def rare(self, o, a, pre=None, tau=None):
        a = bytes(a)
        k = self._key(a, None, True, pre, tau)
        if k in o._trees():
            return
        rd, h = ([], self.one(a))
        if h is not None:
            p = (pre[1] if h is self.left else pre[2]) if isinstance(pre, Pre) else None
            rd = (yield from (h.tab.rare_parts(a, o.slip, p, tau) if SD._ctxd() else h.tab.rare_parts(a, o.slip)))
            if SD.TAKES:
                yield
                rd = [z for z, x in zip(rd, self.taker(a).many([c for c, _ in rd])) if x]
        o._trees()[k] = SD.Word(rd, o, T=self.tokens(a)) if rd else None

    def ways(self, live, s, c):
        key = ('marks', s, c)
        r = live._wc.get(key)
        if r is not None:
            return r
        if len(live._wc) > 20000:
            live._wc.clear()
        h = self.one(c)
        if h is not None:
            looks = [(h.idx_ways[s], h.UNKNOWN, c)]
        else:
            looks = []
            for T, x in self.mix.ways(s, c, True):
                h = self.left if T is self.left.T else self.right if T is self.right.T else None
                looks.append((live._idx[s] if h is None else h.idx_ways[s], T.unknown, x))
        got, seen = ([], set())
        for (codes, ids_by), U, x in looks:
            cp = x.translate(U)
            lo, hi = (bisect.bisect_left(codes, cp), bisect.bisect_left(codes, cp + b'\xff'))
            ids = np.concatenate(ids_by[lo:hi]) if hi > lo else np.zeros(0, np.int64)
            held = [(j, chr(b - HELD0 + 32)) for j, b in enumerate(x) if HELD0 <= b < HELD1]
            for t in ids.tolist():
                if t in seen:
                    continue
                y = self.ten.S[t][s:]
                if all((j < len(y) and y[j] == ch for j, ch in held)):
                    seen.add(t)
                    got.append(t)
        ids = np.array(got, np.int64)
        letters_ = [self.ten.S[t][s:] for t in got]
        n, groups = (len(c), {})
        inv = np.array([groups.setdefault(x[:n], len(groups)) for x in letters_], np.int64)
        exact = np.array([len(x) == n for x in letters_], bool)
        r = live._wc[key] = (ids, inv, list(groups), exact)
        return r

    def letters(self, keys):
        out = []
        for b in keys:
            h = self.hand_of(b)
            if h is not None:
                p, s = divmod(b - h.base, 2)
                out.append(h.names[p].upper() if s else h.names[p])
            elif HELD0 <= b < HELD1:
                out.append(chr(b - HELD0 + 32))
            elif b >= R.KEY0:
                k = KM.HOME_KEYS[(b - R.KEY0) // 2]
                out.append(k.upper() if (b - R.KEY0) % 2 else k)
            elif b >= R.CHAR0:
                out.append(chr(b - R.CHAR0 + 32))
        return ''.join(out)

    def stand(self):
        return self.codes.STAND_M if SD.MARKS else self.codes.STAND

    def same_keys(self, w, c):
        if w is None or len(w) != len(c):
            return False
        for ch, t in zip(w, c):
            h = self.hand_of(t)
            if h is not None:
                ok = h.CODE.get(ch) == t
            elif R.KEY0 <= t < HELD0:
                ok = SD.CODE.get(ch) == t
            elif HELD0 <= t < HELD1:
                ok = False
            else:
                ok = ' ' <= ch <= '~' and R.CHAR0 + ord(ch) - 32 == t
            if not ok:
                return False
        return True

    def chars(self, t):
        h = self.hand_of(t)
        if h is not None:
            p = (t - h.base) // 2
            return h.cands[p, 0] + h.cands[p, 1]
        if R.KEY0 <= t < HELD0:
            k = KM.HOME_KEYS[(t - R.KEY0) // 2]
            return R.CANDS[k, 0] + R.CANDS[k, 1]
        return None

    def edge_mark(self, keys, w):
        a = next((i for i, c in enumerate(w) if c.isalnum()), len(w))
        b = len(w) - next((i for i, c in enumerate(reversed(w)) if c.isalnum()), len(w))
        edge = [p for p in range(len(w)) if p < a or p >= b]
        if not edge or not all((' ' <= c <= '~' for c in w)):
            return False
        most = SD.SLIP_MAX_DISTANCE + 2
        keys = bytes(keys)
        d = self._slips(keys, w, most)
        return 0 < d <= most and any((self._slips(keys, w[:p] + w[p + 1:], most) < d for p in edge))

    def _slips(self, keys, w, most):
        held = [HELD0 <= k < HELD1 for k in keys]
        own = [chr(k - HELD0 + 32) if h else chr(k - R.CHAR0 + 32) if R.CHAR0 <= k < R.KEY0 and self.hand_of(k) is None else None for k, h in zip(keys, held)]
        ch = [self.chars(k) for k in keys]

        def hit(i, x):
            return x in ch[i] if ch[i] is not None else x == own[i]
        m, big = (len(w), most + 1)
        before, prev = (None, [min(j, big) for j in range(m + 1)])
        for i in range(1, len(keys) + 1):
            cur = [big if held[i - 1] else min(prev[0] + 1, big)] + [big] * m
            for j in range(1, m + 1):
                if held[i - 1]:
                    v = prev[j - 1] if w[j - 1] == own[i - 1] else big
                else:
                    v = min(prev[j] + 1, prev[j - 1] + (not hit(i - 1, w[j - 1])))
                    if i > 1 and j > 1 and (not held[i - 2]) and hit(i - 1, w[j - 2]) and hit(i - 2, w[j - 1]):
                        v = min(v, before[j - 2] + 1)
                cur[j] = min(v, cur[j - 1] + 1, big)
            before, prev = (prev, cur)
        return prev[m]

def hand_table(hand, base, here, scale, cscale, spell, data=None):
    if scale <= 0:
        return None
    from homerow.sentence import sliptab as ST, slipctxtab as SCT
    t = H.map_tables(layout(), hand)
    key_of = t['KEY_OF']
    idx = {k: i for i, k in enumerate(t['HOME_KEYS'])}
    T, C = data if data is not None else (json.load(open(os.path.join(here, 'sliptab-%s.json' % hand))), SCT.load(os.path.join(here, 'slipctx-%s.npz' % hand)) if cscale > 0 else None)
    if cscale > 0:
        tab = SCT.CtxTab(T, scale=cscale, KEY0=base, KNOWN=base + 30, SP=SD.SP, timing=os.environ.get('HOMEROW_SENT_SLIPCTX_TIMING', '').strip() not in ('', '0', 'space'), sc=os.environ.get('HOMEROW_SENT_SLIPCTX_SC', '').strip() not in ('', '0'), ctx=C)
        tab.space_scale = scale
    else:
        tab = ST.Tab(T, scale=scale, KEY0=base, KNOWN=base + 30, SP=SD.SP)
    tab.marks = tuple(sorted({idx[key_of[c]] for c in ',.?\'"' if c in key_of}))
    if spell:
        tab.spelling(ST.contracted(spell, os.path.join(here, 'contractions.tsv')), {c: idx[k] for c, k in key_of.items() if c.isalpha() and c.islower()}, apos=HELD0 + ord("'") - 32 if "'" in key_of else coding(t, idx, base).get("'"))
    return tab

def can_setup(here, scale, cscale):
    if getattr(KM, 'HAND', '') or SD.TAB is None or scale <= 0:
        return False
    names = ['sliptab-%s.json' % h for h in HANDS] + (['slipctx-%s.npz' % h for h in HANDS] if cscale > 0 else [])
    return all((os.path.isfile(os.path.join(here, n)) for n in names))

def setup(live, here, scale, cscale, spell):
    if getattr(KM, 'HAND', '') or SD.TAB is None or scale <= 0:
        return None
    try:
        tabs = {h: hand_table(h, b, here, scale, cscale, spell) for h, b in (('left', LEFT0), ('right', RIGHT0))}
    except (OSError, ValueError, KeyError):
        return None
    if any((v is None for v in tabs.values())):
        return None
    return Union(live.T, tabs)
