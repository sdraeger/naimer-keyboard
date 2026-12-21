# Every word of the line stays open: a word's other readings are read on with each word typed after it, so that a
# later word can still change it.
import mlx.core as mx
import numpy as np
from homerow.sentence.model import _rot, log_softmax
PASS = 192

class Tails:

    def __init__(self, w, front):
        self.w, self.f, self.P, self.R, self.C = (w, front, 0, 0, 0)
        e, r = (mx.zeros((w.nkv, 0, w.hd), dtype=w.dt), mx.zeros((0, w.nkv, 0, w.hd), dtype=w.dt))
        self.lk, self.lv, self.k, self.v = ([e] * w.L, [e] * w.L, [r] * w.L, [r] * w.L)
        self.lh, self.h = (mx.zeros((1, w.d), dtype=w.dt), mx.zeros((0, w.d), dtype=w.dt))
        self.mask = np.zeros((0, 0), bool)
        self.lok, self.ok = (False, np.zeros(0, bool))

    def cut(self, P):
        self.lk, self.lv, self.P, self.lok = ([a[:, :P] for a in self.lk], [a[:, :P] for a in self.lv], P, False)

    def drop(self, r, c):
        self.mask[r, np.flatnonzero(self.mask[r])[c:]] = False
        self.ok[r] = False

    def rows(self, keep, new):
        w, m = (self.w, self.mask[keep])
        cols = np.flatnonzero(m.any(0))
        if len(keep) != self.R or list(keep) != list(range(self.R)) or new or (len(cols) < self.C):
            ix, cx = (mx.array(np.array(keep, np.int32)), mx.array(cols.astype(np.int32)))
            z = mx.zeros((new, w.nkv, len(cols), w.hd), dtype=w.dt)
            pick = lambda a: mx.concatenate([a[ix][:, :, cx], z]) if len(keep) and len(cols) else mx.concatenate([mx.zeros((len(keep), w.nkv, len(cols), w.hd), dtype=w.dt), z])
            self.k, self.v = ([pick(a) for a in self.k], [pick(a) for a in self.v])
            h0 = mx.zeros((new, w.d), dtype=w.dt)
            self.h = mx.concatenate([self.h[ix], h0]) if len(keep) else h0
            self.mask = np.concatenate([m[:, cols], np.zeros((new, len(cols)), bool)])
            self.ok = np.concatenate([self.ok[keep], np.zeros(new, bool)])
            self.R, self.C = (len(keep) + new, len(cols))

    def read(self, line, which, see, new):
        w, f = (self.w, self.f)
        g, h, hd, F0, P, C = (w.nkv, w.nh // w.nkv, w.hd, f.P, self.P, self.C)
        had = [self.lok] if line else []
        seqs, sees, rws = (([list(line)] if line else []) + [list(x) for x in new], ([F0 + P] if line else []) + list(see), ([-1] if line else []) + list(which))
        B, T = (len(seqs), max(map(len, seqs)))
        own = np.zeros((B, C), bool)
        for b, r in enumerate(rws):
            if r >= 0:
                own[b] = self.mask[r]
                had.append(bool(self.ok[r]))
        n0 = own.sum(1)
        toks = np.zeros((B, T), np.int32)
        for b, s in enumerate(seqs):
            toks[b, :len(s)] = s
        see_, pos = (mx.array(np.array(sees, np.int32)), mx.array((np.array(sees) + n0)[:, None] + np.arange(T)[None]))
        x = w.embed(mx.array(toks))
        cos, sin = w.cos_sin(pos)
        cos, sin = (cos.astype(w.dt)[:, None], sin.astype(w.dt)[:, None])
        away = (mx.arange(F0 + P)[None] >= see_[:, None])[:, None, None, None]
        causal = np.tril(np.ones((T, T), bool))
        hide = mx.array(~np.concatenate([np.broadcast_to(own[:, None], (B, T, C)), np.broadcast_to(causal, (B, T, T))], axis=2))[:, None, None]
        at = mx.array(np.array([r if r >= 0 else self.R for r in rws], np.int32))
        blank = mx.zeros((1, g, C, hd), dtype=w.dt)
        back = np.full(self.R, B, np.int32)
        for b, r in enumerate(rws):
            if r >= 0:
                back[r] = b
        back = mx.array(back)
        for i in range(w.L):
            p = f'model.layers.{i}.'
            y = w.norm(x, p + 'input_layernorm')
            q = w.lin(y, p + 'self_attn.q_proj', w.qb).reshape(B, T, w.nh, hd)
            k = w.lin(y, p + 'self_attn.k_proj', w.qb).reshape(B, T, g, hd)
            v = w.lin(y, p + 'self_attn.v_proj', w.qb).reshape(B, T, g, hd).transpose(0, 2, 1, 3)
            if w.qk_norm:
                q, k = (w.norm(q, p + 'self_attn.q_norm'), w.norm(k, p + 'self_attn.k_norm'))
            q, k = (_rot(q.transpose(0, 2, 1, 3), cos, sin, hd), _rot(k.transpose(0, 2, 1, 3), cos, sin, hd))
            Q = (q * hd ** (-0.5)).reshape(B, g, h, T, hd)
            flat = Q.transpose(1, 0, 2, 3, 4).reshape(g, B * h * T, hd)
            parts = [(flat @ a.swapaxes(-1, -2)).reshape(g, B, h, T, a.shape[1]).transpose(1, 0, 2, 3, 4).astype(mx.float32) for a in (f.k[i], self.lk[i]) if a.shape[1]]
            K = mx.concatenate([mx.concatenate([self.k[i], blank])[at], k], axis=2) if C else k
            V = mx.concatenate([mx.concatenate([self.v[i], blank])[at], v], axis=2) if C else v
            so = (Q @ K[:, :, None].swapaxes(-1, -2)).astype(mx.float32)
            s = mx.concatenate([mx.where(away, -1e+30, mx.concatenate(parts, axis=-1)), mx.where(hide, -1e+30, so)], axis=-1)
            pr = mx.softmax(s, axis=-1).astype(w.dt)
            o = pr[..., F0 + P:] @ V[:, :, None]
            a = 0
            for sh in (f.v[i], self.lv[i]):
                n = sh.shape[1]
                if n:
                    z = pr[..., a:a + n].transpose(1, 0, 2, 3, 4).reshape(g, B * h * T, n) @ sh
                    o = o + z.reshape(g, B, h, T, hd).transpose(1, 0, 2, 3, 4)
                    a += n
            x = x + w.lin(o.reshape(B, w.nh, T, hd).transpose(0, 2, 1, 3).reshape(B, T, w.nh * hd), p + 'self_attn.o_proj')
            x = x + w.mlp(w.norm(x, p + 'post_attention_layernorm'), p)
            if line:
                n = len(line)
                self.lk[i] = mx.concatenate([self.lk[i], k[0, :, :n]], axis=1)
                self.lv[i] = mx.concatenate([self.lv[i], v[0, :, :n]], axis=1)
            if which:
                z = mx.zeros((1, g, T, hd), dtype=w.dt)
                self.k[i] = mx.concatenate([self.k[i], mx.concatenate([k, z])[back]], axis=2)
                self.v[i] = mx.concatenate([self.v[i], mx.concatenate([v, z])[back]], axis=2)
        src, at_, nxt = ([], [], [])
        for b, s in enumerate(seqs):
            for t, c in enumerate(s):
                if t or had[b]:
                    src.append(b if t else B + (rws[b] if rws[b] >= 0 else self.R))
                    at_.append(t - 1 if t else 0)
                    nxt.append(c)
        out = mx.zeros(0)
        if nxt:
            last = mx.concatenate([self.h, self.lh])
            pad = mx.zeros((self.R + 1, T, w.d), dtype=x.dtype)
            pad[:, 0] = last
            hs = mx.concatenate([x, pad])[mx.array(np.array(src, np.int32)), mx.array(np.array(at_, np.int32))]
            LP = log_softmax(w.head(w.norm(hs, 'model.norm')))
            out = LP[mx.arange(len(nxt)), mx.array(np.array(nxt, np.int32))]
        ends = x[mx.arange(B), mx.array(np.array([len(s) - 1 for s in seqs], np.int32))]
        if line:
            self.lh, self.P, self.lok = (ends[:1], P + len(line), True)
        if which:
            self.h = mx.concatenate([ends, self.h])[mx.array(np.array([rws.index(r) if r in rws else B + r for r in range(self.R)], np.int32))]
            m = np.zeros((self.R, T), bool)
            for r, s in zip(which, new):
                m[r, :len(s)] = True
            self.mask, self.C = (np.concatenate([self.mask, m], axis=1), C + T)
            self.ok[which] = True
        return out

    def arrays(self):
        return [self.lh, self.h, *self.lk, *self.lv] + ([*self.k, *self.v] if self.R else [])

class Row:
    __slots__ = ('j', 'x', 'pre', 'seq', 'lp', 'gain')

    def __init__(self, j, x, pre):
        self.j, self.x, self.pre, self.seq, self.lp, self.gain = (j, x, pre, [], [], 0.0)

def common(a, b):
    n = 0
    while n < len(a) and n < len(b) and (a[n] == b[n]):
        n += 1
    return n

class Back:
    EACH = 8
    ROWS = 48
    tails = Tails

    def __init__(self, live):
        self.o = live
        self.passes = self.pieces = self.turns = self.kept = 0
        self.reset()

    def reset(self):
        self.T = self.todo = self.wait = self.done = None
        self.line, self.llp, self.rows, self.gone, self.no = ([], [], [], {}, set())

    def want(self, S, key, h, pinned=0, over=True):
        if h.ws is None or len(h.ws) != len(key) or self.o.address:
            self.reset()
            return
        for q in (self.done, self.todo):
            if q is not None and q[0] is S and (q[1] == h.text):
                if over and q is self.done:
                    self.let_go(len(key))
                return
        self.todo, self.done = ((S, h.text, key, h.ws, pinned), None)
        n = len(key)
        self.gone = {k: m for k, m in self.gone.items() if m <= n}
        self.no = set()

    def step(self):
        if self.wait is not None:
            vals, into = self.wait
            self.wait = None
            v = np.array(vals, np.float64).tolist()
            for lp, n in into:
                lp.extend(v[:n])
                del v[:n]
            return True
        if self.todo is None:
            return False
        S, text, key, ws, pinned = self.todo
        o = self.o
        F = o.fr
        if self.T is None or self.T.f is not F or self.T.at != F.P:
            self.T = self.tails(o.w, F)
            self.T.at, self.line, self.llp, self.rows = (F.P, [], [], [])
        T, n = (self.T, len(key))
        states = [o.states.get(key[:i + 1]) for i in range(n)]
        pw = [self.ids(key[i][0], ws[i]) for i in range(n)]
        ids, start = ([], [0])
        for p in pw:
            ids += p
            start.append(len(ids))
        c = common(self.line, ids)
        if c < len(self.line):
            del self.llp[c:]
            c = max(0, c - 1)
            T.cut(c)
            del self.line[c:]
        line = ids[c:]
        have, want = ({(r.j, r.x): q for q, r in enumerate(self.rows)}, [])
        for j in range(pinned, n - 1):
            alt = states[j].other if states[j] is not None else None
            if not alt or ws[j] not in alt:
                continue
            want += [(j, x) for x in alt if x != ws[j] and (j, x) not in self.gone]
        if len(want) > self.ROWS:
            far = lambda k: -self.rows[have[k]].gain if k in have else states[k[0]].other[k[1]][1]
            want = sorted(want, key=far)[:self.ROWS]
        need, keep, rows = ([], [], [])
        for j, x in want:
            pre = tuple(ids[:start[j]])
            q = have.get((j, x))
            r = self.rows[q] if q is not None and self.rows[q].pre == pre else None
            if r is not None:
                keep.append(q)
                rows.append(r)
            else:
                need.append(Row(j, x, pre))
        T.rows(keep, len(need))
        self.rows = rows = rows + need
        which, see, new = ([], [], [])
        most = 0
        for q, r in enumerate(rows):
            p = ids[start[r.j] - 1] if start[r.j] else F.ids[-1]
            seq = [p] + self.ids(key[r.j][0], r.x) + ids[start[r.j + 1]:]
            c = common(r.seq, seq)
            if c < len(r.seq):
                c = max(0, c - 1)
                T.drop(q, c)
                del r.seq[c:], r.lp[c:]
            if c < len(seq):
                which.append(q)
                see.append(F.P + start[r.j] - 1)
                new.append(seq[c:])
                most = max(most, start[r.j])
        if line and most - 1 > T.P:
            which, see, new = ([], [], [])
        if not line and (not which):
            self.todo, self.done = (None, (S, text, key, ws, states, start))
            self.judge()
            return True
        if which:
            order, size, part = (sorted(range(len(which)), key=lambda z: len(new[z])), len(line), [])
            for z in order:
                if part and (len(part) + 1) * len(new[z]) > PASS:
                    break
                part.append(z)
            which, see, new = ([which[z] for z in part], [see[z] for z in part], [new[z] for z in part])
        into = []
        if line:
            into.append((self.llp, len(line) - (not T.lok)))
            if not self.llp:
                self.llp.append(float(o.fr.LP.reshape(-1)[line[0]]))
            self.line += line
        for q, s in zip(which, new):
            r = rows[q]
            into.append((r.lp, len(s) - (not T.ok[q])))
            r.seq += s
        out = T.read(line, which, see, new)
        self.passes += 1
        self.pieces += len(line) + sum(map(len, new))
        o._launch(out, *T.arrays())
        self.wait = (out, into)
        return True

    def ids(self, sep, word):
        o = self.o
        e = o.tok.encode(' ' + word if sep == ' ' else word, add_special_tokens=False).ids
        return ([o.T.NL] if sep == '\n' else []) + list(e)

    def judge(self):
        S, text, key, ws, states, start = self.done
        total, o, self.ahead = (sum(self.llp), self.o, [])
        for r in self.rows:
            alt = states[r.j].other
            r.gain = o.lam * (sum(self.llp[:start[r.j]]) + sum(r.lp) - total) + alt[r.x][0] - alt[ws[r.j]][0]
            if r.gain > 0:
                self.ahead.append((r.gain, r.j, r.x))
        self.ahead.sort(reverse=True)

    def let_go(self, n):
        left = [q for q, r in enumerate(self.rows) if r.gain > -self.o.delta]
        if len(left) < len(self.rows):
            for r in self.rows:
                if r.gain <= -self.o.delta:
                    self.gone[r.j, r.x] = n
            self.T.rows(left, 0)
            self.rows = [self.rows[q] for q in left]

    def busy(self, S):
        return self.done is None or self.done[0] is not S or any(((j, x) not in self.no for _, j, x in self.ahead))

    def found(self):
        if self.done is None or self.todo is not None:
            return None
        for _, j, x in self.ahead:
            if (j, x) not in self.no:
                self.no.add((j, x))
                return (j, x)
        return None
