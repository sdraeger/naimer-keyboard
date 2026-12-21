# Keys typed by one hand alone (three quick taps of one Shift key, or one hand recognised by itself): each read as that
# hand's key, with the rules of the server's other requests.
from homerow import hands as H
from homerow import keymap as KM
HANDS = ('left', 'right')
PUT_IN = frozenset("'")
NAME0 = 57344
LIT0 = 57600

class BadHands(ValueError):
    pass

def runs(hands, typed):
    if hands is None:
        return []
    if not isinstance(hands, list):
        raise BadHands('not a list')
    out = []
    for h in hands:
        if not (isinstance(h, list) and len(h) == 3):
            raise BadHands('a run is not [start, end, hand]')
        s, e, hand = h
        if not all((isinstance(x, int) and (not isinstance(x, bool)) for x in (s, e))) or hand not in HANDS:
            raise BadHands('a run is not [int, int, left|right]')
        if not 0 <= s < e <= len(typed):
            raise BadHands('a run outside typed')
        out.append((s, e, hand))
    out.sort()
    for (_, e1, _), (s2, _, _) in zip(out, out[1:]):
        if s2 < e1:
            raise BadHands('runs overlap')
    return out

def marks(rs):
    return {i: hand for s, e, hand in rs for i in range(s, e)}

class Marked:

    def __init__(self):
        layout = getattr(KM, 'LAYOUT', '') or 'norman'
        self.CANDIDATES = dict(KM.CANDIDATES)
        self.COLUMNS = dict(KM.COLUMNS)
        self.name_of = {}
        self.ours = {}
        self.hand_of = {}
        self.covered = {None: frozenset(KM.KEY_OF)}
        ten = dict(CANDIDATES=KM.CANDIDATES, SHIFTED=KM.SHIFTED)
        self.UNSHIFTED, self.SHIFTS = (H.unshifted(ten), H.shifts(ten))
        self.lower = {None: frozenset()}
        for hi, hand in enumerate(HANDS):
            t = H.map_tables(layout, hand)
            self.covered[hi] = frozenset(t['KEY_OF'])
            self.lower[hi] = frozenset((c for c in KM.SHIFTED if c in t['KEY_OF'] and c not in t['SHIFTED']))
            plain, up = (H.unshifted(t), H.shifts(t))
            for p, k in enumerate(t['HOME_KEYS']):
                x = chr(NAME0 + 16 * hi + p)
                self.ours[hand, k], self.name_of[x], self.hand_of[x] = (x, k, hi)
                self.CANDIDATES[x] = t['CANDIDATES'][k]
                self.COLUMNS[x] = t['COLUMNS'][k]
                self.UNSHIFTED[x], self.SHIFTS[x] = (plain[k], up[k])
        self.HOME = frozenset(KM.HOME_KEYS) | frozenset(self.name_of)

    def to_names(self, typed, ms):
        out = list(typed)
        for i, hand in ms.items():
            c = typed[i]
            if c in ' \n':
                continue
            x = self.ours.get((hand, c))
            if x is None:
                if not ' ' < c <= '~':
                    continue
                hi = HANDS.index(hand)
                x = chr(LIT0 + 256 * hi + ord(c))
                self.name_of.setdefault(x, c)
                self.hand_of.setdefault(x, hi)
            out[i] = x
        return ''.join(out)

    def back(self, s):
        if not isinstance(s, str) or not any((ord(c) >= NAME0 for c in s)):
            return s
        return ''.join((self.name_of.get(c, c) for c in s))

    def lit(self, k):
        o = ord(k) if len(k) == 1 else 0
        return chr(o - LIT0 & 255) if LIT0 <= o < LIT0 + 256 * len(HANDS) else None

    def cands(self, k):
        if k in self.CANDIDATES:
            return self.CANDIDATES[k]
        c = self.lit(k)
        return c if c is not None else k

    def match(self, x, k):
        if k in self.CANDIDATES:
            return x in self.CANDIDATES[k]
        c = self.lit(k)
        if c is not None:
            return x == c and x not in self.covered[self.hand_of[k]]
        return x == k and x not in self.covered[None]

    def plain(self, typed_w):
        free = frozenset().union(*(self.lower[m] for m in {self.hand_of.get(k) for k in typed_w if k not in ' \n'}))
        un = _sv().unshifted
        return lambda c: c == un(c) or c in free

    def shift_set(self, k, a):
        return all(map(_sv().by_shift, a)) and (len(a) > 1 or (k in self.hand_of and a == self.SHIFTS.get(k)))

    def gives(self, typed_w):
        maps = {self.hand_of.get(k) for k in typed_w if k not in ' \n'}
        out = frozenset()
        for m in maps or {None}:
            out = out | self.covered[m]
        return out
_M = None

def maps():
    global _M
    if _M is None:
        _M = Marked()
    return _M

def _sv():
    from homerow import server
    return server

def distance(text_w, typed_w, limit, M):
    a, b = (text_w, typed_w)
    if abs(len(a) - len(b)) > limit:
        return limit + 1
    before, prev = (None, list(range(len(b) + 1)))
    for i in range(1, len(a) + 1):
        cur = [i] + [0] * len(b)
        for j in range(1, len(b) + 1):
            v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (not M.match(a[i - 1], b[j - 1])))
            if i > 1 and j > 1 and M.match(a[i - 1], b[j - 2]) and M.match(a[i - 2], b[j - 1]):
                v = min(v, before[j - 2] + 1)
            cur[j] = v
        if min(cur) > limit and min(prev) >= limit:
            return limit + 1
        before, prev = (prev, cur)
    return prev[-1]

def same_keys(text_w, typed_w, M):
    return len(text_w) == len(typed_w) and all((M.match(x, k) for x, k in zip(text_w, typed_w)))

def split_at(typed_w, text_w, M):
    i = text_w.find(' ')
    if 0 < i < len(text_w) - 1 and ' ' not in text_w[i + 1:] and same_keys(text_w[:i] + text_w[i + 1:], typed_w, M):
        return i
    return None

def counts(typed, shown, M):
    d = len(shown) - len(typed)
    if d == 0:
        return [1] * len(typed)
    if d < 0 or d > len(typed):
        return None
    best = {0: (0, ())}
    for j, k in enumerate(typed):
        new = {}
        for e, (miss, c) in best.items():
            i = j + e
            if i < len(shown):
                x = (miss + (not same_keys(shown[i], k, M)), c + (1,))
                new[e] = min(new.get(e, x), x)
            if e < d and i + 1 < len(shown) and (split_at(k, shown[i] + ' ' + shown[i + 1], M) is not None):
                x = (miss, c + (2,))
                new[e + 1] = min(new.get(e + 1, x), x)
        best = new
    return list(best[d][1]) if d in best else None

def paired(t_tok, x_tok, M):
    if len(x_tok) <= len(t_tok):
        return x_tok
    c = counts([w for _, w, sp in t_tok if not sp], [w for _, w, sp in x_tok if not sp], M)
    if c is None:
        return x_tok
    out, i, c = ([], 0, iter(c))
    while i < len(x_tok):
        m = 1 if x_tok[i][2] else 2 * next(c) - 1
        out.append((x_tok[i][0], ''.join((t for _, t, _ in x_tok[i:i + m])), x_tok[i][2]))
        i += m
    return out

def clean(typed, text, fixed, M):
    SV = _sv()
    out = list(text) if isinstance(text, str) and len(text) == len(typed) else list(typed)
    for i, k in enumerate(typed):
        if i in fixed:
            out[i] = SV.pick(out[i], fixed[i])
        elif k in M.CANDIDATES:
            if out[i] not in M.CANDIDATES[k]:
                out[i] = k
        else:
            out[i] = k
    return ''.join(out)

def parse_fixed(raw, typed, M):
    fixed = {}
    for k, v in (raw or {}).items():
        i = int(k)
        if not 0 <= i < len(typed) or not isinstance(v, str) or (not v):
            continue
        if len(v) == 1:
            fixed[i] = v
            continue
        key = typed[i]
        ok = ''.join((c for c in dict.fromkeys(v) if c in M.cands(key)))
        if ok:
            fixed[i] = ok
    return fixed

def caps_positions(caps, typed, M):
    if not isinstance(caps, list) or not all((isinstance(i, int) and (not isinstance(i, bool)) for i in caps)):
        return None
    out = sorted({i for i in caps if 0 <= i < len(typed) and typed[i] in M.HOME})
    return out or None

def key_for_key(typed_w, text_w, fixed_w, M):
    if len(text_w) != len(typed_w):
        return False
    for i, (k, c) in enumerate(zip(typed_w, text_w)):
        allowed = fixed_w.get(i)
        if allowed is None:
            allowed = M.cands(k)
        if c not in allowed:
            return False
    return True

def slip_reading(typed_w, text_w, fixed_w, continues, exact, M):
    SV = _sv()
    gives = M.gives(typed_w)
    put_in = PUT_IN if any((k in M.hand_of for k in typed_w)) else SV.PUT_IN
    first = exact and len(fixed_w) == 1 and (0 in fixed_w) and M.shift_set(typed_w[0], fixed_w[0])
    return (not fixed_w or first) and (not continues) and (len(typed_w) <= SV.SLIP_MAX_KEYS) and (abs(len(text_w) - len(typed_w)) <= SV.SLIP_MAX_LENGTH) and bool(text_w) and all((c in gives or c in typed_w or c in put_in or _lit_in(c, typed_w, M) for c in text_w)) and (distance(text_w, typed_w, SV.SLIP_MAX_DISTANCE, M) <= SV.SLIP_MAX_DISTANCE)

def _lit_in(c, typed_w, M):
    return any((M.lit(k) == c for k in typed_w))

def shift_slip(typed_w, text_w, fixed_w, continues, marks_, M):
    SV = _sv()
    n, m, most = (len(typed_w), len(text_w), SV.SLIP_MAX_DISTANCE)
    gives = M.gives(typed_w)
    if not fixed_w or continues or n > SV.SLIP_MAX_KEYS or (abs(m - n) > SV.SLIP_MAX_LENGTH) or (not all((SV.kept_entry(a, marks_) for a in fixed_w.values()))) or (len(fixed_w) == n and all((len(a) == 1 for a in fixed_w.values()))) or (not all((c in gives or c in typed_w or _lit_in(c, typed_w, M) for c in text_w))):
        return False
    low = M.plain(typed_w)
    lone = marks_ and len(fixed_w) > 1 and (0 in fixed_w) and M.shift_set(typed_w[0], fixed_w[0]) and all((SV.is_mark(a) for i, a in fixed_w.items() if i)) and (not low(text_w[0]))
    if lone:
        fixed_w = {i: a for i, a in fixed_w.items() if i}
    plain = [low(c) or c in typed_w or _lit_in(c, typed_w, M) or (lone and (not j)) for j, c in enumerate(text_w)]
    prev, row = (None, None)
    for i in range(n + 1):
        cur = [most + 1] * (m + 1)
        shift = fixed_w.get(i - 1)
        for j in range(m + 1):
            v = most + 1 if i or j else 0
            if i and j:
                if shift is not None:
                    v = row[j - 1] if text_w[j - 1] in shift else v
                elif plain[j - 1]:
                    v = row[j - 1] + (not M.match(text_w[j - 1], typed_w[i - 1]))
            if j and plain[j - 1]:
                v = min(v, cur[j - 1] + 1)
            if i and shift is None:
                v = min(v, row[j] + 1)
                if i > 1 and j > 1 and (i - 2 not in fixed_w) and plain[j - 1] and plain[j - 2] and M.match(text_w[j - 1], typed_w[i - 2]) and M.match(text_w[j - 2], typed_w[i - 1]):
                    v = min(v, prev[j - 2] + 1)
            cur[j] = v
        prev, row = (row, cur)
    return row[m] <= most

def shift_ok(typed_w, text_w, fixed_w, key_for_key_w, M):
    if key_for_key_w:
        return all((c in M.UNSHIFTED[k] for i, (k, c) in enumerate(zip(typed_w, text_w)) if k in M.UNSHIFTED and i not in fixed_w))
    low = M.plain(typed_w)
    if fixed_w:
        if not (text_w and (not low(text_w[0]))):
            return False
        text_w = text_w[1:]
    return all((low(c) or c in typed_w or _lit_in(c, typed_w, M) for c in text_w))

def word_ok(typed_w, text_w, fixed_w, slips, continues, exact, split, M):
    SV = _sv()
    if key_for_key(typed_w, text_w, fixed_w, M):
        return not exact or shift_ok(typed_w, text_w, fixed_w, True, M)
    if ' ' in text_w:
        i = split_at(typed_w, text_w, M) if split and slips and (not continues) else None
        return i is not None and word_ok(typed_w, text_w[:i] + text_w[i + 1:], fixed_w, False, False, exact, False, M)
    return bool(slips and (slip_reading(typed_w, text_w, fixed_w, continues, exact, M) and (not exact or shift_ok(typed_w, text_w, fixed_w, False, M)) or (exact in (SV.SHIFT_SLIPS, SV.MARK_SLIPS) and shift_slip(typed_w, text_w, fixed_w, continues, exact == SV.MARK_SLIPS, M))))

def held(typed_w, text_w, fixed_w, exact, M):
    SV = _sv()
    out = clean(typed_w, text_w, fixed_w, M)
    if exact:
        out = ''.join((SV.unshifted(c) if k in M.UNSHIFTED and i not in fixed_w and (c not in M.UNSHIFTED[k]) else c for i, (k, c) in enumerate(zip(typed_w, out))))
    return out

def check(typed, text, fixed, slips, continues, M, plain=None, exact=False, split=False, free=None):
    import bisect
    SV = _sv()
    t_tok = SV.tokens(typed)
    x_tok = SV.tokens(text) if isinstance(text, str) else None
    if split and slips and (x_tok is not None):
        x_tok = paired(t_tok, x_tok, M)
    if x_tok is None or not SV.same_spaces(t_tok, x_tok):
        if plain is not None:
            return check(typed, plain(), fixed, False, continues, M, exact=exact)
        return held(typed, text, fixed, exact, M)
    out = []
    other = None
    items = sorted(fixed.items()) if fixed else []
    at = [i for i, _ in items]
    for j, ((a, tw, space), (_, xw, _)) in enumerate(zip(t_tok, x_tok)):
        if space:
            out.append(tw)
            continue
        fw = {i - a: v for i, v in items[bisect.bisect_left(at, a):bisect.bisect_left(at, a + len(tw))]}
        if not (free and free(a, a + len(tw))) and (not word_ok(tw, xw, fw, slips, continues and a == 0, exact, split, M)):
            if plain is not None:
                if other is None:
                    p = plain()
                    p_tok = SV.tokens(p) if isinstance(p, str) else None
                    other = p_tok if p_tok is not None and SV.same_spaces(t_tok, p_tok) else []
                if other:
                    xw = other[j][1]
            xw = xw if word_ok(tw, xw, fw, False, True, exact, False, M) else held(tw, xw, fw, exact, M)
        out.append(xw)
    return ''.join(out)

def caps_set(k, M):
    return {c.upper() for c in M.UNSHIFTED[k]}

def uncapped(r, shade, M, T):
    import copy
    ctx = r.context
    if shade is not None and shade[0] == r.run:
        n = len(ctx) if shade[1].startswith(ctx) else len(shade[1]) if ctx.startswith(shade[1]) else 0
        ctx = shade[2][:n] + ctx[n:]
    fixed, U, W = (dict(r.fixed), set(), set(r.caps or ()))
    for a, w, sp in _sv().tokens(T) if W else ():
        for i in range(a, a + len(w)) if not sp and (not W.isdisjoint(range(a, a + len(w)))) else ():
            v = fixed.get(i)
            if i in W and (v is None or set(v) == caps_set(T[i], M)):
                fixed.pop(i, None)
                U.add(i)
            elif v is not None and len(v) == 1 and ('A' <= v <= 'Z'):
                fixed[i] = v.lower()
                U.add(i)
                W.add(i)
    if ctx == r.context and (not W):
        return (r, U, W)
    u = copy.copy(r)
    u.context, u.fixed, u.caps = (ctx, fixed, None)
    return (u, U, W)

def recase(typed, text, U, W, table, M, at=0):
    SV = _sv()
    if not U or not isinstance(text, str):
        return text
    t_tok = SV.tokens(typed)
    x_tok = paired(t_tok, SV.tokens(text), M)
    if not SV.same_spaces(t_tok, x_tok):
        return text
    out = []
    for (a, tw, sp), (_, xw, _) in zip(t_tok, x_tok):
        a += at
        if not sp and len(xw) == len(tw):
            xw = ''.join((c.translate(table) if a + j in U else c for j, c in enumerate(xw)))
        elif not sp and all((a + j in W for j, k in enumerate(tw) if k in M.HOME)):
            xw = xw.translate(table)
        out.append(xw)
    return ''.join(out)

def caps_free(r, a, b, M, T):
    return bool(r.caps_slips and r.exact_shift and r.caps) and (not (r.continues and a == 0)) and all((i in r.caps and set(r.fixed.get(i, '')) == caps_set(T[i], M) for i in range(a, b)))
