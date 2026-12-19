# One line read key by key: the search's state after every finished word, kept so that a new key costs one step.
import bisect
import collections
import math
import re
import time
import weakref
import mlx.core as mx
import numpy as np
from homerow.keymap import HOME_KEYS
from homerow.sentence import rows as R, search as SD, words as W
from homerow.sentence.model import Cache, Front, Mixer, first_token, look
WAITING = None

class State:
    __slots__ = ('pool', 'cache', 'LP', 'tails', 'result', 'disp', 'steps', 'rows', 'voc', 'closed', 'own', 'on', 'after')

    def __init__(self, pool, cache, LP, tails, result=None, disp=None, steps=0, rows=0, voc=None, closed=None, own=None):
        self.pool, self.cache, self.LP, self.tails, self.result = (pool, cache, LP, tails, result)
        self.disp, self.steps, self.rows, self.voc, self.closed = (disp, steps, rows, voc, closed)
        self.own, self.on, self.after = (own, None, None)

def _copy(h):
    return SD.Hyp(h.b, h.text, h.lang, h.keys, h.row, h.path, h.cols, h.word, h.node, h.end, h.ub)

def _key(words):
    return tuple(((sep, bytes(k)) for sep, k in words))

class Job:
    __slots__ = ('key', 'words', 'at', 'gen', '__weakref__')

    def __init__(self, key, words):
        self.key, self.words, self.at, self.gen = (key, words, None, None)

class Beside:
    PARTS = ('fr', 'seen', 'root', 'states', 'job', '_share')

    def __init__(self, F, seen):
        self.fr, self.seen, self.root, self.states, self.job, self._share = (F, seen, None, collections.OrderedDict(), None, None)

    def swap(self, o):
        for k in self.PARTS:
            a, b = (getattr(self, k), getattr(o, k))
            setattr(self, k, b)
            setattr(o, k, a)

class Steps:
    __slots__ = ('S0', 'cache', 'LP', 'tails', 'voc', 'child', 'total', 'R0', 'used')
    ROWS, COLS = (96, 24)
    BYTES = 1 << 27

    def __init__(self, S0):
        self.S0, self.cache, self.LP, self.voc, self.child, self.used = (S0, None, S0.LP, S0.voc, {}, set())
        self.tails = list(S0.tails) if S0.tails is not None else None
        self.total = self.R0 = len(S0.cache.pos)

    def full(self):
        return self.total > self.ROWS or (self.cache is not None and self.cache.mask.shape[1] >= self.COLS)

    def fits(self):
        return self.cache is None or sum((a.nbytes for a in self.cache.k + self.cache.v)) <= self.BYTES

    def compact(self):
        T, R0 = (self.total, self.R0)
        keep = sorted((T - e for e in self.used if R0 < e <= T))
        new = {T - i: len(keep) + R0 - j for j, i in enumerate(keep)}
        new.update({e: e for e in range(1, R0 + 1)})
        ix = keep + list(range(T - R0, T))
        c = self.cache
        c.rows(ix)
        m = np.array(c.mask)
        d = m.sum(1)
        D = int(d.max()) if len(d) else 0
        if D < m.shape[1]:
            at = np.zeros((len(d), D), np.int32)
            for r in range(len(d)):
                own = np.flatnonzero(m[r])
                at[r, :len(own)] = own
            ia = mx.array(at)[:, None, :, None]
            pick = lambda a: mx.take_along_axis(a, mx.broadcast_to(ia, (a.shape[0], a.shape[1], D, a.shape[3])), axis=2)
            c.k, c.v = ([pick(a) for a in c.k], [pick(a) for a in c.v])
            c.mask = mx.array(np.arange(D)[None] < d[:, None])
        ia = mx.array(np.array(ix, np.int32))
        self.LP = self.LP[ia]
        if self.tails is not None:
            self.tails = [self.tails[i] for i in ix]
        if self.voc is not None:
            self.voc = ([self.voc[0][i] for i in ix], self.voc[1][ia], self.voc[2][ia])
        self.child = {(new[pe], t): new[ce] for (pe, t), ce in self.child.items() if pe in new and ce in new}
        self.total, self.used = (len(ix), set())
        return self.fits()

    def step(self, o, pe, toks):
        pairs = list(zip(pe, toks))
        need = [k for k in dict.fromkeys(pairs) if k not in self.child]
        if need:
            if self.cache is None:
                self.cache = self.S0.cache.copy()
            T, M = (self.total, len(need))
            if self.voc is not None:
                nodes, lr = o.expect.next(self.LP, self.voc[2], self.voc[1], self.voc[0], [(T - e, t) for e, t in need])
            lp = self.cache.step([T - e for e, _ in need], [t for _, t in need], list(range(T)))
            if o.mem is not None:
                nt = [(self.tails[T - e] + (t,))[-o.mem.order:] for e, t in need]
                lp = o._mix(lp, nt)
                self.tails = nt + self.tails
            if self.voc is not None:
                lp, m = o.expect.mix(lp, nodes, lr)
                self.voc = (nodes + self.voc[0], mx.concatenate([lr, self.voc[1]]), mx.concatenate([m, self.voc[2]]))
            self.LP = mx.concatenate([lp, self.LP])
            self.total = T + M
            for j, k in enumerate(need):
                self.child[k] = T + M - j
            o.xsteps += 1
            o.xrows += M
        ce = [self.child[k] for k in pairs]
        self.used.update(ce)
        return (self.LP[mx.array([self.total - e for e in ce], mx.int32)], ce)

    def arrays(self):
        return self.voc[1:] if self.voc is not None else ()

class _On(SD.Line):

    def __init__(self, i, o, after):
        SD.Line.__init__(self, [], 0, o)
        self.b, self.pools, self.new, self.after, self.old = (i, {}, [], after, 0)

    def ask(self):
        q, self.old, self.new = (self.active + self.new, len(self.active), [])
        return [(h, h.word, h.node, 0, h.end) for h in q]

    def rows(self, asks):
        r = SD.Line.rows(self, asks)
        ok = (r[5] < self.old) | self.after[r[1]]
        return [a[ok] for a in r]
SP, NL = (SD.SP, R.NL)

def words_of_keys(codes):
    out, sep, cur = ([], '', [])
    for t in codes:
        if t == SP or t == NL:
            out.append((sep, cur))
            sep, cur = (' ' if t == SP else '\n', [])
        else:
            cur.append(int(t))
    out.append((sep, cur))
    return out

def words_of_text(text):
    out, sep, a = ([], '', 0)
    for i, c in enumerate(text):
        if c == ' ' or c == '\n':
            out.append((sep, text[a:i]))
            sep, a = (c, i + 1)
    out.append((sep, text[a:]))
    return out

def letters(keys):
    out = []
    for b in keys:
        if b >= SD.KNOWN:
            out.append(chr(b - SD.KNOWN + 32))
        elif b >= R.KEY0:
            k = HOME_KEYS[(b - R.KEY0) // 2]
            out.append(k.upper() if (b - R.KEY0) % 2 else k)
        elif b >= R.CHAR0:
            out.append(chr(b - R.CHAR0 + 32))
    return ''.join(out)

class Live(SD.Search):
    SPEC = 16
    yields = False
    held = 0
    _idling = False
    taus = None
    space = False
    against = None
    AGAINST = 0.0
    _seps = None
    _inword = None
    _seen = None

    def __init__(self, w, tok, memory=None, beam=4, inner=16, delta=8.0, rate=0.01, keep=32, end=2.0, lam=1.0, rho=0.8, same=1, slip=None, few=4, retry=16.0, limit=None, cut=SD.INF, apart=False):
        SD.Search.__init__(self, tok, w.W['model.embed_tokens.weight'].shape[0], lam=lam, beam=beam, inner=inner, rho=rho, delta=float(delta), same=same, slip=dict(slip) if slip is not None else dict(SD.SLIP, rate=rate), side=1, settle=6, joined=False, few=few, retry=retry, cut=cut, apart=apart)
        self.w, self.dev, self.dt = (w, 'mlx', w.dt)
        self.EOT = first_token(w, tok)
        self.mem, self.lim, self.mix = (memory, None, Mixer())
        self.expect = None
        self.sites, self.address = (None, False)
        self._follows = {}
        self.own, self.seen = (set(), set())
        self.END, self.keep, self.limit = (float(end), keep, limit)
        self.pause_sent = 1.0
        self.fr = Front(w)
        self.states, self.root, self.uid, self.shown, self.typed = (collections.OrderedDict(), None, 0, '', [])
        self.reads = self.short = 0
        self.job, self._exact, self.xsteps, self.xrows = (None, False, 0, 0)
        self.other = None
        self.kept, self._steps, self._next = (True, None, None)
        self._disp, self._going = (None, 0.0)
        self.breaks = None
        self.show_end = None
        self.show_post = 0
        self.show_post_cost = False
        self._post_tree = None
        self._post_full, self._was = (False, None)
        self.space = False
        self._wc, self._share = ({}, None)
        self._idx = []
        for s in (0, 1):
            d = {c: v for c, v in self.T.by[s].items() if not (s == 0 and c[:1] == bytes([SP]))}
            codes = sorted(d)
            self._idx.append((codes, [d[c] for c in codes]))

    def set_front(self, ids):
        self.fr.set(ids)
        if self.words is not None:
            self.seen = W.words_in(self.tok.decode(list(ids)))
        self.root, self.states, self.job, self.other = (None, collections.OrderedDict(), None, None)
        self.typed, self.shown, self._steps, self._next = ([], '', None, None)

    def use_front(self, F):
        self.fr = F
        if self.words is not None:
            self.seen = W.words_in(self.tok.decode(list(F.ids)))
        self.root, self.states, self.job, self.other = (None, collections.OrderedDict(), None, None)
        self.typed, self.shown, self._steps, self._next = ([], '', None, None)

    def beside(self, F, codes):
        O = self.other
        if O is None or O.fr is not F:
            O = self.other = Beside(F, W.words_in(self.tok.decode(list(F.ids))) if self.words is not None else self.seen)
        O.swap(self)
        self._idling = True
        try:
            self._plan([w for w in words_of_keys(codes)[:-1] if w != ('', [])])
            return self._job_step()
        finally:
            self._idling = False
            O.swap(self)

    def move(self, F, codes, fits=None):
        O, key = (self.other, _key([w for w in words_of_keys(codes)[:-1] if w != ('', [])]))
        if O is None or O.fr is not F or (key and key not in O.states):
            return False
        if fits is not None:
            for k in list(O.states):
                S = O.states[k]
                S.pool = [h for h in S.pool if fits(h.text)]
                if not S.pool:
                    del O.states[k]
            if key and key not in O.states:
                self.other = None
                return None
        O.swap(self)
        self.other, self._steps, self._next = (None, None, None)
        return True

    def bar(self, address):
        if address or self.address:
            self.states, self.job = (collections.OrderedDict(), None)
        self.address = address

    def _mix(self, LP, tails):
        return self.mix(self.mem, LP, tails, None if self.lim is None else [self.lim] * len(tails))

    def _root(self):
        if self.root is None:
            LP, tails, voc = (self.fr.LP, None, None)
            if self.mem is not None:
                tails = [tuple(self.fr.ids[-self.mem.order:])]
                LP = self._mix(LP, tails)
            if self.expect is not None and self.expect.on:
                LP, m = self.expect.mix(LP, [None], mx.zeros(1))
                voc = ([None], mx.zeros(1), m)
            self.root = State([SD.Hyp(0.0, '', 0.0, 0.0, 0, (), ())], Cache.after(self.w, self.fr), LP, tails, voc=voc)
        return self.root

    def ready(self):
        mx.async_eval(self._root().LP)

    def look(self, LP, flats, xs=False):
        return look(self, LP, flats, xs)

    def _list(self, S0, i, sep):
        return self.sites if self.address and i == 0 and (not sep) and (S0 is self.root) else None

    def _listed(self, W, S0, keys, i, finished=True):
        out, z = ([], math.log(W.share / (1 - W.share)))
        w = self.word(keys)

        def put(x, p, cost, **at):
            h, p = (_copy(S0.pool[0]), z + math.log(p))
            h.b, h.text, h.lang, h.keys = (h.b + self.lam * p + cost, h.text + x, h.lang + p, h.keys + cost)
            for k, v in at.items():
                setattr(h, k, v)
            out.append((h, list(self.tok.encode(x, add_special_tokens=False).ids)))
        if w is not None:
            for j in w.before(SD.code_of(W.AFTER)):
                for x, p in W.whole(w.keys(j)).items():
                    put(x, p, 0.0, word=w, node=j, end=i + 1)
                    out[-1][0].ub = out[-1][0].b + float(w.ub[j])
        if finished:
            best, rd = ({}, SD.readings(keys, self.slip))
            if SD.TAKES:
                rd = [z for z, k in zip(rd, SD.taker(keys).many([c for c, _ in rd])) if k]
            for c, cost in rd:
                for x, p in W.whole(c).items():
                    v = self.lam * math.log(p) + cost
                    if x not in best or v > best[x][0]:
                        best[x] = (v, p, cost)
            best = sorted(((*b, x) for x, b in best.items()), reverse=True)[:self.beam]
            for v, p, cost, x in best:
                if v > best[0][0] - self.delta:
                    put(x, p, cost)
        return out

    def _follow(self, W):
        if W is None:
            return None
        if W.AFTER not in self._follows:
            self._follows[W.AFTER] = np.array([bool(s) and s[0] in W.AFTER for s in self.T.S])
        return self._follows[W.AFTER]

    def _after(self, q, fin):
        out = []
        for v, i, t, x, j, *_ in fin:
            tx = q[i][0].text + self.T.S[t]
            own = W.words_in(re.split('[/:?#]', tx)[0])
            c = self.words.cost(tx, lambda p: p in own or self._known(p), self._part())
            out.append((v - c, i, t, x - c / self.lam, j, x))
        return sorted(out, key=lambda z: -z[0])

    def _both(self, pool, *listed):
        own, out = ({h.text: h.b for h in pool}, {h.text: h for h in pool})
        for h in (h for p in listed for h in p):
            m = out.setdefault(h.text, h)
            if m is not h:
                m.b = max(m.b, h.b) + math.log1p(math.exp(-abs(m.b - h.b)))
        top, best = (max((h.b for h in out.values()), default=0.0), max(own.values(), default=0.0))
        off = lambda h: min(top - h.b, best - own.get(h.text, -math.inf))
        out = [h for h in sorted(out.values(), key=off)[:self.beam] if off(h) < self.delta]
        return (sorted(out, key=lambda h: -h.b), own)

    def _onward(self, S, sep):
        if S.own is None or sep != ' ':
            return S
        if S.on is None or S.on[0] is not S.pool:
            pool = [_copy(h) for h in S.pool if h.text in S.own]
            for h in pool:
                h.b = S.own[h.text]
            pool.sort(key=lambda h: -h.b)
            S.on = (S.pool, State(pool, S.cache, S.LP, S.tails, voc=S.voc) if pool else S)
        return S.on[1]

    def word(self, a, b=None, rare=False, pre=None, tau=None):
        if not self._exact:
            return SD.Search.word(self, a, b, rare, pre, tau)
        if self._exact == 'slips':
            return None if rare or b is not None else SD.Search.word(self, a, None, False, pre, tau)
        return None if rare or b is not None else SD.Search.word(self, a, None, 'exact', pre, tau)

    def _read(self, S0, words, i):
        g = self._reading(S0, words, i)
        while True:
            try:
                next(g)
            except StopIteration as e:
                return e.value

    def _reading(self, S0, words, i):
        S0, mine = (self._onward(S0, words[i][0]), None)
        L = SD.Line(words[:i + 1], 0, self, taus=self.taus)
        pool = [_copy(h) for h in S0.pool]
        if i == 0:
            L.b, L.pools, L.again = (-1, {0: pool}, False)
        else:
            L.b, L.pools, L.again = (i - 1, {i - 1: [], i: pool}, True)
        L.active = []
        cache, LP, voc = (S0.cache.copy(), S0.LP, S0.voc)
        tails = list(S0.tails) if S0.tails is not None else None
        steps = rows = 0
        result = None
        list_ = self._list(S0, i, words[i][0])
        marks = [] if self.pause_sent > 1 and self.breaks is not None else None
        feed = self._listed(list_, S0, words[i][1], i) if list_ is not None else []
        whole, on = ([h for h, _ in feed if h.word is None], _On(i, self, self._follow(list_)))
        read = False
        while True:
            own = []
            while not read and (not own):
                if L.rare():
                    yield from self.rare(words[i][1], *L.ctx(i))
                q = L.ask()
                (fin, unf), = self.look(LP, [L.rows(q)])
                if q[0][3] == 3:
                    result = sorted(((v, q[k][0].text, q[k][0].lang + x, q[k][0].keys) for v, k, t, x, j in fin), reverse=True)
                    read = True
                    break
                L.active = []
                was = {(k, t, j): x for v, k, t, x, j in fin} if marks is not None else None
                if self.words is not None and fin:
                    fin = self.counted(q, fin, self._known, self._part())
                own = [(L, c) for c in L.choose(q, fin, unf)]
                if was:
                    self._marks(q, own, was, LP, marks)
            if on.active or on.new:
                q = on.ask()
                (fin, unf), = self.look(LP, [on.rows(q)])
                on.active = []
                own += [(on, c) for c in on.choose(q, self._after(q, fin) if self.words is not None else fin, unf)]
            if not own and (not any((ids for _, ids in feed))):
                break
            yield
            at = {}
            for _, c in own:
                at.setdefault((c[0][0].row, c[1]), len(at))
            for h, ids in feed:
                if ids:
                    at.setdefault((h.row, ids[0]), len(at))
            keep = sorted({h.row for K in (L, on) for p in K.pools.values() for h in p} | {h.row for h, ids in feed if not ids})
            N = len(at)
            if voc is not None:
                nodes, lr = self.expect.next(LP, voc[2], voc[1], voc[0], list(at))
            lp = cache.step([r for r, _ in at], [t for _, t in at], keep)
            if self.mem is not None:
                nt = [(tails[r] + (t,))[-self.mem.order:] for r, t in at]
                lp = self._mix(lp, nt)
                tails = nt + [tails[k] for k in keep]
            if voc is not None:
                lp, m = self.expect.mix(lp, nodes, lr)
                voc = (nodes + [voc[0][k] for k in keep], mx.concatenate([lr, voc[1][cache.carry]]) if keep else lr, mx.concatenate([m, voc[2][cache.carry]]) if keep else m)
            LP = mx.concatenate([lp, LP[cache.carry]]) if keep else lp
            self._launch(LP, *(voc[1:] if voc is not None else ()))
            steps += 1
            rows += N
            rws = [at[c[0][0].row, c[1]] for _, c in own]
            new = {r: N + k for k, r in enumerate(keep)}
            col = cache.mask.shape[1] - 1
            for h in [h for K in (L, on) for p in K.pools.values() for h in p] + [h for h, ids in feed if not ids]:
                h.row = new[h.row]
            for (K, c), r in zip(own, rws):
                K.take(c, r, self.uid + r, col)
            for h, ids in feed:
                if ids:
                    h.row = at[h.row, ids.pop(0)]
                    h.path, h.cols = (h.path + (self.uid + h.row,), h.cols + (col,))
                    if not ids and h.word is not None:
                        on.new.append(h)
            feed = [(h, ids) for h, ids in feed if ids or h.word is None]
            self.uid += N
            for K in (L, on):
                bar = {}
                K.active = [h for h in K.active if h.ub > bar.setdefault(h.end, K.bar(h.end))]
            yield
        self.steps += steps
        self.nrows += rows
        pool = L.pools[i + 1]
        if list_ is not None:
            pool, mine = self._both(pool, whole, on.pools.get(i + 1) or [])
            L.pools[i + 1] = pool
            q = [(h, None, 0, 3, L.n) for h in pool]
            (fin, _), = self.look(LP, [L.rows(q)])
            result = sorted(((v, q[k][0].text, q[k][0].lang + x, q[k][0].keys) for v, k, t, x, j in fin), reverse=True)
        keep = sorted({h.row for h in pool})
        to = {r: k for k, r in enumerate(keep)}
        ki = mx.array(keep)
        cache.rows(keep, ki)
        LP = LP[ki]
        tails = [tails[r] for r in keep] if tails is not None else None
        if voc is not None:
            voc = ([voc[0][r] for r in keep], voc[1][ki], voc[2][ki])
        for h in pool:
            h.row = to[h.row]
        self.settle(cache, [L])
        mx.eval(LP, cache.pk, cache.pv, cache.k, cache.v, cache.mask, *(voc[1:] if voc is not None else ()), *(y for _, y in marks or ()))
        return State(pool, cache, LP, tails, result, None, steps, rows, voc, None if marks is None else self._closed(result, marks), mine)

    def _marks(self, q, own, was, LP, out):
        n, got = ({id(a): k for k, a in enumerate(q)}, [])
        for _, (a, t, x, j, done, _) in own:
            if done and self.breaks[t] >= 0:
                got.append((a[0].text + self.T.S[t], a[0].lang + x - was[n[id(a)], t, j], a[0].row, int(self.breaks[t])))
        if got:
            out.append(([g[:2] for g in got], LP[mx.array([g[2] for g in got]), mx.array([g[3] for g in got])].astype(mx.float32)))

    @staticmethod
    def _closed(result, marks):
        out = {text: lang for _, text, lang, _ in result or ()}
        for got, y in marks:
            for (text, lang), p in zip(got, np.array(y).tolist()):
                out[text] = max(out.get(text, -math.inf), lang + p)
        return out

    def _shown(self, S0, words, i):
        sep, keys = words[i]
        S0 = self._onward(S0, sep)
        c = bytes(keys)
        L = SD.Line(words[:i + 1], 0, self, taus=self.taus)
        pool = [_copy(h) for h in S0.pool]
        if i == 0:
            L.b, L.pools, L.again = (-1, {0: pool}, False)
        else:
            L.b, L.pools, L.again = (i - 1, {i - 1: [], i: pool}, True)
        L.active = []
        cache, LP, voc = (None, S0.LP, S0.voc)
        tails = list(S0.tails) if S0.tails is not None else None
        list_, read = (self._list(S0, i, sep), False)
        on = _On(i, self, self._follow(list_))
        kept = None
        if self.kept or list_ is not None:
            kept = self._steps if self.kept else None
            if kept is None or kept.S0 is not S0 or (kept.full() and (not kept.compact())):
                kept = self._steps = Steps(S0)
            kept.used = set()
            ce, nxt = ([kept.R0 - r for r in range(kept.R0)], [])
        start, inside, wpart = ({id(h) for h in pool}, [], {})
        was = self._was
        self._post_full = self.show_post == 2 or (self.show_post == 1 and (any(((SD.STAND_M if SD.MARKS else SD.STAND)[y] or y < R.KEY0 for y in c[1:])) or (was is not None and was[1] and (len(c) > len(was[0])) and c.startswith(was[0]))))
        self._exact = 'slips' if self._post_full else True
        try:
            for h, ids in self._listed(list_, S0, keys, i, False) if list_ is not None else ():
                e = ce[h.row]
                for t in ids:
                    lp, (e,) = kept.step(self, [e], [t])
                h.row, LP = (len(ce), mx.concatenate([LP, lp]))
                ce.append(e)
                on.new.append(h)
                wpart[id(h)] = h.text
                inside.append((h, h.text, mx.where(mx.array(on.after), lp[0], -1e+30)))
            while True:
                qs = [(on, on.ask())] if on.active or on.new else []
                if not read:
                    qs.insert(0, (L, L.ask()))
                    if qs[0][1][0][3] == 3:
                        read = True
                        del qs[0]
                if not qs:
                    break
                fls, at, own = ([K.rows(q) for K, q in qs], {}, [])
                for (K, q), fl, (fin, unf, *xa) in zip(qs, fls, self.look(LP, fls, kept is not None)):
                    if kept is not None:
                        wt = q[0][1] if q else None
                        if self._post_full and wt is not None and all((z[1] is wt for z in q)):
                            sel = np.flatnonzero(wt.fin[fl[6]] > -1e+30)
                        else:
                            sel = np.flatnonzero(fl[6] == len(c))
                        if len(sel):
                            sc = np.array([a[0].b for a in q])[fl[5][sel]] + self.lam * xa[0][sel]
                            for k in np.argsort(-sc)[:self.SPEC]:
                                nxt.append((float(sc[k]), ce[q[fl[5][sel[k]]][0].row], int(fl[1][sel[k]])))
                    K.active = []
                    if self.words is not None and fin:
                        fin = self.counted(q, fin, self._known, self._part()) if K is L else self._after(q, fin)
                    for p in K.choose(q, fin, unf):
                        if p[4] and (not p[5] > -1e+20):
                            K.take(p, -1, 0, 0)
                        else:
                            at.setdefault((p[0][0].row, p[1]), len(at))
                            own.append((K, p))
                if own and kept is not None:
                    lp, ce = kept.step(self, [ce[r] for r, _ in at], [t for _, t in at])
                    LP = lp
                    mx.async_eval(LP, *kept.arrays())
                elif own:
                    if cache is None:
                        cache = S0.cache.copy()
                    if voc is not None:
                        nodes, lr = self.expect.next(LP, voc[2], voc[1], voc[0], list(at))
                    lp = cache.step([r for r, _ in at], [t for _, t in at], [])
                    if self.mem is not None:
                        nt = [(tails[r] + (t,))[-self.mem.order:] for r, t in at]
                        lp = self._mix(lp, nt)
                        tails = nt
                    if voc is not None:
                        lp, m = self.expect.mix(lp, nodes, lr)
                        voc = (nodes, lr, m)
                    LP = lp
                    mx.async_eval(LP, *(voc[1:] if voc is not None else ()))
                    self.xsteps += 1
                    self.xrows += len(at)
                for K, p in own:
                    r = at[p[0][0].row, p[1]]
                    na = len(K.active)
                    K.take(p, r, 0, 0)
                    if len(K.active) > na:
                        a, par, s_ = (K.active[-1], p[0][0], self.T.S[p[1]])
                        wp = (s_[1:] if s_[:1] in (' ', '\n') else s_) if id(par) in start else wpart.get(id(par), '') + s_
                        wpart[id(a)] = wp
                        inside.append((a, wp, lp[r]))
                for K in (L, on):
                    bar = {}
                    K.active = [h for h in K.active if h.ub > bar.setdefault(h.end, K.bar(h.end))]
        finally:
            self._exact = False
        if self.show_post:
            self._post_tree = self.word(c, None, False, *L.ctx(len(L.words) - 1))
        if kept is not None:
            self._next = (kept, [(e, t) for s, e, t in sorted(nxt, key=lambda z: -z[0])[:self.SPEC]], self._ahead(list_, kept, c) if list_ is not None else [])
        jobs, flat = self._display_jobs(S0, inside, sep, c)
        if flat is not None:
            mx.eval(flat)
        top = self._display_pick(jobs, flat, self._letters(list_, c) if list_ is not None else {})
        if self.show_post == 1:
            self._was = (c, top is not None and SD.code_of(top) != c)
        return top

    def _ahead(self, W, kept, c):
        x = W.whole(c)
        return [(kept.R0, self.tok.encode(max(x, key=x.get), add_special_tokens=False).ids)] if x else []

    def _letters(self, W, c):
        z, bonus = (W.share / (1 - W.share), math.exp(self.END if self.show_end is None else self.show_end))
        return {x: (z * (p + bonus * over), z * p) for x, (p, over) in W.letters(c).items()}

    def _known(self, p):
        return p in self.seen or p in self.own or (self.expect is not None and p in self.expect.known)

    def _part(self):
        h = self.words.half
        if not h:
            return 1.0
        e = self.expect.known if self.expect is not None else ()
        now, n = (self._share, (len(self.seen), len(self.own), len(e)))
        if now is None or now[0] is not self.seen or now[1] is not e or (now[2] != n):
            V = len(self.seen.union(self.own, e))
            now = self._share = (self.seen, e, n, V / (V + h))
        return now[3]

    def after(self, S, sep):
        if S.after is None:
            S.after = {}
        a = S.after.get(sep)
        if a is None:
            a = S.after[sep] = np.array(mx.logsumexp(S.LP[:, self._sep_ids(sep)].astype(mx.float32), axis=-1), dtype=np.float64)
        return a

    def _sep_ids(self, sep):
        if self._seps is None:
            self._seps = {}
        ix = self._seps.get(sep)
        if ix is None:
            raw, itt = ({' ': 'Ġ', '\n': 'Ċ'}[sep], getattr(getattr(self, 'tok', None), 'id_to_token', None))
            out = []
            for t, x in enumerate(self.T.S):
                if x is not None:
                    if x.startswith(sep):
                        out.append(t)
                elif itt is not None:
                    r = itt(t)
                    if r and r.startswith(raw):
                        out.append(t)
            ix = self._seps[sep] = mx.array(np.array(out, np.int32))
        return ix

    def pick(self, S, sep):
        if not self.space or sep not in (' ', '\n') or len(S.pool) < 2:
            return S.pool[0]
        a = self.after(S, sep)
        return max(S.pool, key=lambda h: h.b + self.lam * float(a[h.row]))

    def word_end(self, S, sep):
        hs = S.pool
        if not hs:
            return []
        if sep in (' ', '\n'):
            if not self.space:
                return [0.0] * len(hs)
            a = self.after(S, sep)
            return [self.lam * float(a[h.row]) for h in hs]
        return [math.log(max(1e-12, 1.0 - q + (self.pause_sent - 1.0) * p)) for q, p in zip(self._goes_on(S, hs), self._ends(S, hs))]

    def _ways(self, s, c):
        r = self._wc.get((s, c))
        if r is None:
            if len(self._wc) > 20000:
                self._wc.clear()
            codes, ids_by = self._idx[s]
            known = bool(c) and max(c) >= SD.KNOWN
            cp = c.translate(SD.UNKNOWN) if known else c
            lo, hi = (bisect.bisect_left(codes, cp), bisect.bisect_left(codes, cp + b'\xff'))
            ids = np.concatenate(ids_by[lo:hi]) if hi > lo else np.zeros(0, np.int64)
            letters_ = [self.T.S[t][s:] for t in ids]
            if known and len(ids):
                fixed = [(j, chr(b - SD.KNOWN + 32)) for j, b in enumerate(c) if b >= SD.KNOWN]
                ok = np.array([all((x[j] == ch for j, ch in fixed)) for x in letters_], bool)
                ids, letters_ = (ids[ok], [x for x, k in zip(letters_, ok) if k])
            n, groups = (len(c), {})
            inv = np.array([groups.setdefault(x[:n], len(groups)) for x in letters_], np.int64)
            exact = np.array([len(x) == n for x in letters_], bool)
            r = self._wc[s, c] = (ids, inv, list(groups), exact)
        return r

    def _display_jobs_post(self, S0, inside, sep, c):
        n, w = (len(c), self._post_tree)
        if w is None or not S0.pool:
            return (None, None)
        ref, rd, xc = (S0.pool[0].b, [], 0.0)
        for j in np.flatnonzero(w.fin > -1e+30).tolist():
            r = w.keys(j)
            if len(r) == n + 1 and r[:n] == c:
                continue
            rd.append((r, float(w.fin[j])))
            if r == c:
                xc = float(w.fin[j])
        parts, s0, ins = ([], None, None)
        if sep != '\n':
            s = 1 if sep == ' ' else 0
            ids_l, gid_l, ex_l, names, xs = ([], [], [], [], [])
            for r, x in rd:
                ids, inv, nm, exact = self._ways(s, r)
                if len(ids):
                    ids_l.append(ids)
                    gid_l.append(inv + len(names))
                    ex_l.append(exact)
                    names.extend(nm)
                    xs.extend([x] * len(nm))
            if ids_l:
                ids = np.concatenate(ids_l)
                rows = mx.array(np.array([h.row for h in S0.pool], np.int32))
                parts.append(S0.LP[rows][:, mx.array(ids.astype(np.int32))].reshape(-1))
                s0 = dict(T=len(ids), gid=np.concatenate(gid_l), exact=np.concatenate(ex_l), names=names, x=np.array(xs), base=np.array([h.b - ref for h in S0.pool]))
        gid_l, ex_l, names, ws_, seen = ([], [], [], [], set())
        for a, wp, lprow in inside:
            if a.word is None or (a.text, id(a.word), a.node) in seen:
                continue
            seen.add((a.text, id(a.word), a.node))
            pre = a.word.keys(a.node)
            m = len(pre)
            if self._post_full:
                todo = [(r[m:], x) for r, x in rd if len(r) > m and r[:m] == pre]
            else:
                todo = [(c[m:], xc)] if m < n and pre == c[:m] else []
            mine = []
            for rest, x in todo:
                ids, inv, nm, exact = self._ways(0, rest)
                if len(ids):
                    mine.append(ids)
                    gid_l.append(inv + len(names))
                    ex_l.append(exact)
                    names.extend((wp + y for y in nm))
                    ws_.extend([a.b - ref + x] * len(nm))
            if mine:
                parts.append(lprow[mx.array(np.concatenate(mine).astype(np.int32))])
        if gid_l:
            ins = dict(gid=np.concatenate(gid_l), exact=np.concatenate(ex_l), names=names, w=np.array(ws_))
        if not parts:
            return (None, None)
        return ((s0, ins), mx.concatenate(parts))

    def _display_pick_post(self, plan, flat, listed):
        mass, going = ({x: v for x, (v, g) in listed.items()}, {x: g for x, (v, g) in listed.items()})
        if plan is not None:
            s0, ins = plan
            v, lam, at = (np.array(flat, dtype=np.float64), self.lam, 0)
            cost = self.show_post_cost and self.words is not None
            part = self._part() if cost else 1.0

            def paid(names, tot, sg):
                if not cost:
                    return tot
                k = np.array([math.exp(-self.words.cost(nm, self._known, part) / lam) for nm in names])
                return (tot - sg) * k + sg

            def add(names, m_, g_):
                for nm, e, h in zip(names, m_, g_):
                    if e > 0:
                        mass[nm] = mass.get(nm, 0.0) + e
                        going[nm] = going.get(nm, 0.0) + h
            with np.errstate(divide='ignore', invalid='ignore', over='ignore'):
                if s0 is not None:
                    P, T, G_ = (len(s0['base']), s0['T'], len(s0['names']))
                    p = np.exp(v[:P * T].reshape(P, T))
                    at = P * T
                    ix = (np.arange(P)[:, None] * G_ + s0['gid'][None, :]).ravel()
                    tot = np.bincount(ix, weights=p.ravel(), minlength=P * G_).reshape(P, G_)
                    sg = np.bincount(ix, weights=(p * ~s0['exact']).ravel(), minlength=P * G_).reshape(P, G_)
                    tot = paid(s0['names'], tot, sg)
                    m_ = np.exp(s0['base'])[:, None] * np.power(tot, lam) * np.exp(s0['x'])[None, :]
                    add(s0['names'], m_.sum(0), np.where(tot > 0, m_ * sg / tot, 0.0).sum(0))
                if ins is not None:
                    p, G_ = (np.exp(v[at:]), len(ins['names']))
                    tot = np.bincount(ins['gid'], weights=p, minlength=G_)
                    sg = np.bincount(ins['gid'], weights=p * ~ins['exact'], minlength=G_)
                    tot = paid(ins['names'], tot, sg)
                    m_ = np.exp(ins['w']) * np.power(tot, lam)
                    add(ins['names'], m_, np.where(tot > 0, m_ * sg / tot, 0.0))
        top = max(mass, key=mass.get) if mass else None
        self._going, self._mass_seen = (going.get(top, 0.0), mass)
        self._seen = (mass, going)
        return top

    def _display_jobs(self, S0, inside, sep, c):
        if self.show_post:
            return self._display_jobs_post(S0, inside, sep, c)
        jobs, ref = ([], S0.pool[0].b)

        def add(src, wts, s, rest, pre):
            ids, inv, names, exact = self._ways(s, rest)
            if len(ids):
                jobs.append((src, wts, ids, inv, names, exact, pre))
        if sep != '\n':
            add(None, np.array([h.b - ref for h in S0.pool]), 1 if sep == ' ' else 0, c, '')
        seen = set()
        for a, wp, lprow in inside:
            pre = a.word.keys(a.node)
            m = len(pre)
            if m > len(c) or pre != c[:m] or (a.text, m) in seen:
                continue
            seen.add((a.text, m))
            add(lprow, np.array([a.b - ref]), 0, c[m:], wp)
        if not jobs:
            return (jobs, None)
        rws = [h.row for h in S0.pool] if jobs[0][0] is None else []
        up = mx.array(np.concatenate([rws] + [j[2] for j in jobs]).astype(np.int32))
        at, parts = (len(rws), [])
        for src, wts, ids, *_ in jobs:
            ix = up[at:at + len(ids)]
            at += len(ids)
            parts.append((S0.LP[up[:len(rws)]][:, ix] if src is None else src[ix][None]).reshape(-1))
        return (jobs, mx.concatenate(parts))

    def _display_pick(self, jobs, flat, listed):
        if self.show_post:
            return self._display_pick_post(jobs, flat, listed)
        mass, going = ({x: v for x, (v, g) in listed.items()}, {x: g for x, (v, g) in listed.items()})
        bonus = math.exp(self.END if self.show_end is None else self.show_end)
        lpf = np.array(flat, dtype=np.float64) if jobs else None
        at = 0
        for src, wts, ids, inv, names, exact, pre in jobs:
            lp = lpf[at:at + len(wts) * len(ids)].reshape(len(wts), len(ids))
            at += len(wts) * len(ids)
            q = np.exp(lp + wts[:, None]).sum(0)
            p = q * np.where(exact, bonus, 1.0)
            for nm, v, g in zip(names, np.bincount(inv, weights=p, minlength=len(names)), np.bincount(inv, weights=np.where(exact, 0.0, q), minlength=len(names))):
                if v > 0:
                    mass[pre + nm] = mass.get(pre + nm, 0.0) + v
                    going[pre + nm] = going.get(pre + nm, 0.0) + g
        top = max(mass, key=mass.get) if mass else None
        self._going = going.get(top, 0.0)
        return top

    def paused(self):
        d = self._disp
        if d is None:
            return ''
        key, lead, disp, ref, going, seen = d if len(d) > 5 else d + (None,)
        S1 = self.states.get(key)
        if S1 is None:
            return None
        fin = []
        for h in S1.pool:
            t = h.text
            own = t.startswith(lead)
            w = t[len(lead):] if own else t[max(t.rfind(' '), t.rfind('\n')) + 1:]
            if w == disp and own or (w and ' ' not in w and (own or (seen is not None and t.count(' ') == lead.count(' ')))):
                fin.append((h, w, own))
        hs = [h for h, _, _ in fin]
        on = [0.0] * len(hs) if seen is None or not hs else self._goes_on(S1, hs)
        val, best, can = ({}, {}, set())
        for (h, w, own), p, q in zip(fin, self._ends(S1, hs), on):
            val[w] = val.get(w, 0.0) + math.exp(h.b - ref) * (1.0 - q + (self.pause_sent - 1.0) * p)
            if w not in best or h.b > best[w][0]:
                best[w] = (h.b, q)
            if own:
                can.add(w)
        if seen is None:
            val[disp] = val.get(disp, 0.0) + going
        else:
            mass, goes = seen
            for w in {disp, *val}:
                g = goes.get(w, 0.0)
                val[w] = val.get(w, 0.0) + g + max(0.0, mass.get(w, 0.0) - g) * (best[w][1] if w in best else 1.0)
        top = max(((v, w) for w, v in val.items() if w != disp and w in can), default=None, key=lambda x: x[0])
        return top[1] if top is not None and top[0] > val[disp] else ''

    def _goes_on(self, S, hs):
        if self._inword is None:
            self._inword = mx.array(np.array([t for t, x in enumerate(self.T.S) if x and x[0] not in ' \n' and any((c.isalnum() for c in x))], np.int32))
        p = mx.logsumexp(S.LP[mx.array(np.array([h.row for h in hs], np.int32))][:, self._inword].astype(mx.float32), axis=-1)
        return np.minimum(1.0, np.exp(np.array(p, np.float64))).tolist()

    def _ends(self, S, hs):
        if self.pause_sent <= 1 or not hs:
            return [0.0] * len(hs)
        closed = S.closed
        if not closed or any((h.text not in closed for h in hs)):
            return [0.0] * len(hs)
        return [min(1.0, math.exp(closed[h.text] - h.lang)) for h in hs]

    def finished(self, codes):
        ws = words_of_keys(codes)
        done, (sep, cur) = ([w for w in ws[:-1] if w != ('', [])], ws[-1])
        if cur:
            S = self.state(done + [(sep, cur)])
            out = [(h.text, h.b + e) for h, e in zip(S.pool, self.word_end(S, ''))]
        elif done:
            S = self._onward(self.state(done), sep)
            a = self.after(S, sep) if self.space and sep in (' ', '\n') and (len(S.pool) > 1) else None
            out = [(h.text + sep, h.b + (self.lam * float(a[h.row]) if a is not None else 0.0)) for h in S.pool]
        else:
            out = []
        return sorted(out, key=lambda x: -x[1])

    def set_against(self, spans, codes):
        want = {}
        if spans and self.AGAINST > 0:
            ws, pos, n, at = (words_of_keys(list(codes)), 0, -1, {})
            for j, (sep, k) in enumerate(ws):
                pos += 1 if sep else 0
                a, pos = (pos, pos + len(k))
                if j < len(ws) - 1 and (sep, k) == ('', []) or (j == len(ws) - 1 and (not k)):
                    continue
                n += 1
                at[a, pos] = n
            for s, e, t in spans:
                i = at.get((s, e))
                if i is not None:
                    want.setdefault(i, set()).add(t)
        new = {i: frozenset(t) for i, t in want.items()} or None
        if new == self.against:
            return
        old, now = (self.against or {}, new or {})
        k = min((i for i in set(old) | set(now) if old.get(i) != now.get(i)))
        for key in [key for key in self.states if len(key) > k]:
            del self.states[key]
        self.job, self.other, self._steps, self._next, self._disp = (None, None, None, None, None)
        self.against = new

    def _charged(self, S, texts):
        last = lambda t: t[max(t.rfind(' '), t.rfind('\n')) + 1:]
        if not any((last(h.text) in texts for h in S.pool)):
            return
        pool = []
        for h in S.pool:
            if last(h.text) in texts:
                h = _copy(h)
                h.b -= self.AGAINST
            pool.append(h)
        pool.sort(key=lambda h: -h.b)
        S.pool = pool
        if S.own is not None:
            S.own = {t: b - self.AGAINST if last(t) in texts else b for t, b in S.own.items()}
        if S.result:
            S.result = sorted(((v - self.AGAINST if last(t) in texts else v, t, lang, k) for v, t, lang, k in S.result), reverse=True)

    def _keep(self, key, S):
        if self.against:
            texts = self.against.get(len(key) - 1)
            if texts:
                self._charged(S, texts)
        self.states[key] = S
        self.states.move_to_end(key)
        while len(self.states) > self.keep:
            self.states.popitem(last=False)

    def state(self, words, until=None):
        key = _key(words)
        self.short = 0
        if not key:
            return self._root()
        S = self.states.get(key)
        if S is not None:
            self.states.move_to_end(key)
            return S
        self._resume(key)
        S = self.states.get(key)
        if S is not None:
            return S
        j = len(key) - 1
        while j > 0 and key[:j] not in self.states:
            j -= 1
        S = self.states[key[:j]] if j > 0 else self._root()
        for i in range(j, len(key)):
            if until is not None and self.reads and (time.monotonic() > until):
                self.short = len(key) - i
                return S
            S = self._read(S, words, i)
            self.reads += 1
            self._keep(key[:i + 1], S)
        return S

    def _work(self, J):
        while True:
            key = J.key
            if key in self.states:
                J.at = None
                return
            j = len(key) - 1
            while j > 0 and key[:j] not in self.states:
                j -= 1
            S = self.states[key[:j]] if j > 0 else self._root()
            J.at = key[:j + 1]
            S = (yield from self._reading(S, J.words, j))
            self._keep(key[:j + 1], S)
            J.at = None
            yield

    def _resume(self, key):
        J = self.job
        if J is None or J.at is None or key[:len(J.at)] != J.at:
            return
        at = J.at
        try:
            while J.at == at:
                next(J.gen)
        except StopIteration:
            self.job = None
        self.reads += 1

    def finish(self):
        self._next = None
        while self._idle():
            pass

    def settle_job(self):
        self._next = None
        J = self.job
        if J is not None and J.at is not None:
            at = J.at
            try:
                while J.at == at:
                    next(J.gen)
            except StopIteration:
                pass
        self.job = None

    def _launch(self, *arrays):
        if self._idling and self.yields and (WAITING is not None) and WAITING():
            self.held += 1
            return
        mx.async_eval(*arrays)

    def give_way(self):
        return WAITING if self.yields else None

    def idle(self):
        self._idling = True
        try:
            return self._idle()
        finally:
            self._idling = False

    def _idle(self):
        nx, self._next = (self._next, None)
        while nx is not None and nx[0] is self._steps and nx[0].fits():
            kept, pairs, ahead = nx
            pairs = pairs + [(e, ids[0]) for e, ids in ahead]
            need = [k for k in dict.fromkeys(pairs) if k not in kept.child]
            if need:
                kept.step(self, [e for e, _ in need], [t for _, t in need])
            kept.used.update((kept.child[k] for k in pairs))
            ahead = [(kept.child[e, ids[0]], ids[1:]) for e, ids in ahead if ids[1:]]
            nx = (kept, [], ahead) if ahead else None
            if need:
                self._next = nx
                self._launch(kept.LP, *kept.arrays(), *kept.cache.k, *kept.cache.v)
                return True
        return self._job_step()

    def _job_step(self):
        J = self.job
        if J is None:
            return False
        try:
            next(J.gen)
        except StopIteration:
            self.job = None
            return False
        if J.at is None and J.key in self.states:
            self.job = None
            return False
        return True

    def _plan(self, want):
        key = _key(want)
        J = self.job
        if J is not None and J.at is not None and (key[:len(J.at)] == J.at):
            J.key, J.words = (key, want)
            return
        self.job = None
        if key and key not in self.states:
            J = self.job = Job(key, want)
            J.gen = self._work(weakref.proxy(J))

    def keys(self, codes):
        until = None if self.limit is None or (codes and codes[-1] == NL) else time.monotonic() + self.limit
        self.reads, self._next = (0, None)
        ws = words_of_keys(codes)
        done = [w for w in ws[:-1] if w != ('', [])]
        sep, cur = ws[-1]
        want = done + [(sep, cur)] if cur else done
        J = self.job
        if J is not None and (not (J.at is not None and _key(want)[:len(J.at)] == J.at)):
            self.job = None
        S0 = self._onward(self.state(done, until), sep)
        text = self.pick(S0, done[len(done) - self.short][0] if self.short else sep).text
        self._disp = None
        if self.short:
            text = self._rest(text, ws, len(done) - self.short)
        elif cur:
            self._going, self._seen = (0.0, None)
            disp = self._shown(S0, want, len(done))
            if disp is not None:
                text = text + (sep if text or sep == '\n' else '')
                self._disp = (_key(want), text, disp, S0.pool[0].b, self._going, self._seen)
                text += disp
            else:
                S1 = self.state(want, until)
                text = self._rest(text, ws, len(done)) if self.short else S1.pool[0].text
        elif sep and (done or sep == '\n'):
            text += sep
        self.typed, self.shown = (list(codes), text)
        self._plan(want)
        return text

    def _rest(self, text, ws, n):
        lead = 1 if ws[0] == ('', []) and len(ws) > 1 else 0
        ow, ot = (words_of_keys(self.typed), words_of_text(self.shown))
        old = list(zip(ow, ot)) if self.typed and len(ow) == len(ot) else []
        for k in range(lead + n, len(ws)):
            sep, keys = ws[k]
            last = k == len(ws) - 1
            if not keys:
                if not last:
                    text += sep
                elif sep and (len(ws) - 1 > lead or sep == '\n'):
                    text += sep
                continue
            o = old[k] if k < len(old) else None
            word = o[1][1] if o is not None and o[0] == (sep, keys) and (o[1][0] == sep) else letters(keys)
            text += ((sep if text or sep == '\n' else '') if last else sep) + word
        return text

    def final(self, codes):
        ws = [w for w in words_of_keys(codes) if w != ('', [])]
        if not ws:
            return ''
        S = self.state(ws)
        return S.result[0][1] if S.result else S.pool[0].text

    def enter(self, learn=True):
        text = self.shown
        self.job, self._next, self._steps, self.other = (None, None, None, None)
        if learn:
            ids = self.tok.encode(text + '\n', add_special_tokens=False).ids
            if self.mem is not None:
                tail = list(self.fr.ids[-self.mem.order:])
                self.mem.add(tail + ids, start=len(tail))
            self.set_front(self.fr.ids + ids)
        else:
            self.root, self.states, self.typed, self.shown = (None, collections.OrderedDict(), [], '')
        return text
