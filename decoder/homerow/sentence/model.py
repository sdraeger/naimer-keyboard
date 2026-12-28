# The language model in MLX (read from its safetensors file) and the questions the search asks of it.
import functools
import glob
import json
import math
import os
import mlx.core as mx
import numpy as np
INF = float('inf')
YIELD_LAYERS = 6


def _can_fuse(W, qbits, qgroup, names, need_bias=False):
    bs = [qbits.get(n) for n in names]
    gs = [qgroup.get(n) for n in names]
    if len(set(bs)) != 1 or len(set(gs)) != 1:
        return False
    if need_bias:
        has = [(n + '.bias') in W for n in names]
        if not all(has):
            return False
    return all((n + '.weight') in W for n in names)


def _fuse_linear(W, qbits, qgroup, names, dst, need_bias=False):
    b = qbits.get(names[0])
    W[dst + '.weight'] = mx.concatenate([W.pop(n + '.weight') for n in names], axis=0)
    if b:
        W[dst + '.scales'] = mx.concatenate([W.pop(n + '.scales') for n in names], axis=0)
        W[dst + '.biases'] = mx.concatenate([W.pop(n + '.biases') for n in names], axis=0)
        qbits[dst] = b
        qgroup[dst] = qgroup[names[0]]
        for n in names:
            qbits.pop(n, None)
            qgroup.pop(n, None)
    if need_bias:
        W[dst + '.bias'] = mx.concatenate([W.pop(n + '.bias') for n in names], axis=0)


class MLXWriter:

    def __init__(self, folder, dtype=mx.float16, bits=0, group=64):
        c = json.load(open(os.path.join(folder, 'config.json')))
        self.c, self.dt = (c, dtype)
        self.d = c['hidden_size']
        self.nh, self.nkv = (c['num_attention_heads'], c['num_key_value_heads'])
        self.hd = c.get('head_dim') or self.d // self.nh
        self.eps = c['rms_norm_eps']
        self.qb = bool(c.get('attention_bias')) or c.get('model_type') == 'qwen2'
        self.qk_norm = c.get('model_type') == 'qwen3'
        assert not c.get('no_rope_layers'), 'another rotary rule'
        th = float(c.get('rope_theta') or (c.get('rope_parameters') or {}).get('rope_theta') or 10000.0)
        self.theta = th
        self.inv = 1.0 / th ** (mx.arange(0, self.hd, 2, dtype=mx.float32) / self.hd)
        rule = rope_rule(c)
        self.freqs = None
        if rule is not None:
            assert (rule.get('rope_type') or rule.get('type')) == 'llama3', ('another rotary rule', rule)
            self.inv = llama3_inv(self.inv, rule)
            self.freqs = 1.0 / self.inv
        self.mode = os.environ.get('HOMEROW_SENT_STEP') or 'fast'
        self.lp_dtype = mx.float16 if os.environ.get('HOMEROW_SENT_LP16', '1') not in ('', '0') else mx.float32
        self._blocks = {}
        quant = c.get('quantization') or {}
        self.group = quant.get('group_size', group)
        self.W = {}
        for f in sorted(glob.glob(os.path.join(folder, '*.safetensors'))):
            wts = mx.load(f)
            for k in sorted(wts):
                v = wts.pop(k)
                name = k[:-7] if k.endswith('.weight') else None
                if v.dtype == mx.uint32:
                    self.W[k] = v
                elif bits and (not quant) and name and (name.endswith('_proj') or name in ('model.embed_tokens', 'lm_head')) and (v.ndim == 2) and (v.shape[1] % self.group == 0):
                    q = mx.quantize(v.astype(dtype), group_size=self.group, bits=bits)
                    mx.eval(q)
                    self.W[name + '.weight'], self.W[name + '.scales'], self.W[name + '.biases'] = q
                else:
                    self.W[k] = v.astype(dtype)
                    mx.eval(self.W[k])
                del v
            del wts
        self.qbits, self.qgroup = ({}, {})
        for k, v in self.W.items():
            if k.endswith('.scales'):
                n = k[:-7]
                own = quant.get(n) if isinstance(quant.get(n), dict) else {}
                g = int(own.get('group_size', self.group))
                b = self.W[n + '.weight'].shape[-1] * 32 // (v.shape[-1] * g)
                assert own.get('bits', b) == b, (n, own, b)
                self.qbits[n], self.qgroup[n] = (b, g)
        self.tied = c.get('tie_word_embeddings', True)
        self.L = c['num_hidden_layers']
        self.q_dim = self.nh * self.hd
        self.kv_dim = self.nkv * self.hd
        self.fused_qkv = []
        self.fused_mlp = []
        self.mlp_dim = None
        for i in range(self.L):
            p = f'model.layers.{i}.'
            qkv_names = [p + 'self_attn.q_proj', p + 'self_attn.k_proj', p + 'self_attn.v_proj']
            if _can_fuse(self.W, self.qbits, self.qgroup, qkv_names, need_bias=self.qb):
                _fuse_linear(self.W, self.qbits, self.qgroup, qkv_names, p + 'self_attn.qkv_proj', need_bias=self.qb)
                self.fused_qkv.append(True)
            else:
                self.fused_qkv.append(False)
            mlp_names = [p + 'mlp.gate_proj', p + 'mlp.up_proj']
            if _can_fuse(self.W, self.qbits, self.qgroup, mlp_names, need_bias=False):
                self.mlp_dim = self.W[mlp_names[0] + '.weight'].shape[0]
                _fuse_linear(self.W, self.qbits, self.qgroup, mlp_names, p + 'mlp.gate_up_proj', need_bias=False)
                self.fused_mlp.append(True)
            else:
                self.fused_mlp.append(False)
        mx.eval(list(self.W.values()))
        mx.clear_cache()

    def lin(self, x, name, bias=False):
        b = self.qbits.get(name)
        if b:
            y = mx.quantized_matmul(x, self.W[name + '.weight'], self.W[name + '.scales'], self.W[name + '.biases'], transpose=True, group_size=self.qgroup[name], bits=b)
        else:
            y = x @ self.W[name + '.weight'].T
        return y + self.W[name + '.bias'] if bias else y

    def norm(self, x, name):
        return mx.fast.rms_norm(x, self.W[name + '.weight'], self.eps)

    def _norm(self, x, name):
        return mx.fast.rms_norm(x, self.W[name + '.weight'], self.eps)

    def embed(self, ids):
        n = 'model.embed_tokens'
        b = self.qbits.get(n)
        if not b:
            return self.W[n + '.weight'][ids]
        f = ids.reshape(-1)
        e = mx.dequantize(self.W[n + '.weight'][f], self.W[n + '.scales'][f], self.W[n + '.biases'][f], group_size=self.qgroup[n], bits=b)
        return e.reshape(*ids.shape, -1).astype(self.dt)

    def head(self, h):
        return self.lin(h, 'model.embed_tokens' if self.tied else 'lm_head')

    def qkv_proj(self, i, y):
        p = f'model.layers.{i}.'
        if self.fused_qkv[i]:
            qkv = self.lin(y, p + 'self_attn.qkv_proj', self.qb)
            q = qkv[..., :self.q_dim]
            k = qkv[..., self.q_dim:self.q_dim + self.kv_dim]
            v = qkv[..., self.q_dim + self.kv_dim:]
            return (q, k, v)
        q = self.lin(y, p + 'self_attn.q_proj', self.qb)
        k = self.lin(y, p + 'self_attn.k_proj', self.qb)
        v = self.lin(y, p + 'self_attn.v_proj', self.qb)
        return (q, k, v)

    def mlp(self, x, p, i=None):
        fused = self.fused_mlp[i] if i is not None else (p + 'mlp.gate_up_proj.weight' in self.W)
        if fused:
            gu = self.lin(x, p + 'mlp.gate_up_proj')
            a = gu[..., :self.mlp_dim]
            u = gu[..., self.mlp_dim:]
            return self.lin(a * mx.sigmoid(a) * u, p + 'mlp.down_proj')
        a = self.lin(x, p + 'mlp.gate_proj')
        return self.lin(a * mx.sigmoid(a) * self.lin(x, p + 'mlp.up_proj'), p + 'mlp.down_proj')

    def rope(self, z, offset):
        if self.freqs is None:
            return mx.fast.rope(z, self.hd, traditional=False, base=self.theta, scale=1.0, offset=offset)
        return mx.fast.rope(z, self.hd, traditional=False, base=None, scale=1.0, offset=offset, freqs=self.freqs)

    def block(self, i, part):
        key = (i, part, self.mode)
        f = self._blocks.get(key)
        if f is None:
            fast = self.mode == 'fast'
            fn = {'pre': self._pre_fast if fast else self._pre, 'post': self._post, 'head': self._head}[part]
            f = self._blocks[key] = mx.compile(functools.partial(fn, i) if i is not None else fn, shapeless=(part == 'head'))
        return f

    def _pre(self, i, x, cos, sin):
        N, g, h, hd = (x.shape[0], self.nkv, self.nh // self.nkv, self.hd)
        p = f'model.layers.{i}.'
        y = self._norm(x, p + 'input_layernorm')
        q, k, v = self.qkv_proj(i, y)
        q = q.reshape(N, self.nh, hd)
        k = k.reshape(N, g, 1, hd)
        v = v.reshape(N, g, 1, hd)
        if self.qk_norm:
            q, k = (self._norm(q, p + 'self_attn.q_norm'), self._norm(k, p + 'self_attn.k_norm'))
        q = q.reshape(N, g, h, hd)
        q, k = (_rot(q, cos, sin, hd), _rot(k, cos, sin, hd))
        return (q * hd ** (-0.5), k, v)

    def _pre_fast(self, i, x, pos):
        g, h, hd = (self.nkv, self.nh // self.nkv, self.hd)
        p = f'model.layers.{i}.'
        y = self._norm(x, p + 'input_layernorm')
        q, k, v = self.qkv_proj(i, y)
        q = q.reshape(-1, self.nh, 1, hd)
        k = k.reshape(-1, g, 1, hd)
        v = v.reshape(-1, g, 1, hd)
        if self.qk_norm:
            q, k = (self._norm(q, p + 'self_attn.q_norm'), self._norm(k, p + 'self_attn.k_norm'))
        q = self.rope(q, pos)
        k = self.rope(k, pos)
        return (q.reshape(-1, g, h, hd) * hd ** (-0.5), k, v)

    def _post(self, i, x, o):
        p = f'model.layers.{i}.'
        x = x + self.lin(o, p + 'self_attn.o_proj')
        return x + self.mlp(self._norm(x, p + 'post_attention_layernorm'), p, i)

    def _head(self, x):
        return log_softmax(self.head(self._norm(x, 'model.norm')), out_dtype=self.lp_dtype)

    def cos_sin(self, pos):
        f = pos.astype(mx.float32)[..., None] * self.inv
        e = mx.concatenate([f, f], axis=-1)
        return (mx.cos(e), mx.sin(e))


def _rot(z, cos, sin, hd):
    return z * cos + mx.concatenate([-z[..., hd // 2:], z[..., :hd // 2]], axis=-1) * sin


def rope_rule(c):
    for r in (c.get('rope_scaling'), c.get('rope_parameters')):
        if isinstance(r, dict) and (r.get('rope_type') or r.get('type') or 'default') != 'default':
            return r
    return None


def llama3_inv(inv, r):
    factor, lo, hi = (float(r['factor']), float(r.get('low_freq_factor', 1.0)), float(r.get('high_freq_factor', 4.0)))
    old = float(r.get('original_max_position_embeddings', 8192))
    wave = 2 * math.pi / inv
    out = mx.where(wave > old / lo, inv / factor, inv)
    smooth = (old / wave - lo) / (hi - lo)
    mid = mx.logical_not(wave < old / hi) & mx.logical_not(wave > old / lo)
    return mx.where(mid, (1 - smooth) * out / factor + smooth * out, out).astype(mx.float32)


def first_token(w, tok):
    n = w.W['model.embed_tokens.weight'].shape[0]
    t = w.c.get('homerow_first_token_id')
    if t is not None:
        if not (isinstance(t, int) and (not isinstance(t, bool)) and (0 <= t < n)):
            raise ValueError(f'homerow_first_token_id {t!r} names no piece of the model ({n} pieces)')
        return t
    b = w.c.get('bos_token_id')
    e = w.c.get('eos_token_id')
    if isinstance(b, int) and 0 <= b < n and b != e:
        return b
    nl = tok.encode('\n', add_special_tokens=False).ids
    if len(nl) == 1 and 0 <= nl[0] < n:
        return nl[0]
    if isinstance(b, int) and 0 <= b < n:
        return b
    return tok.token_to_id('<|endoftext|>')


def log_softmax(x, out_dtype=mx.float32):
    x32 = x.astype(mx.float32)
    out = x32 - mx.logsumexp(x32, axis=-1, keepdims=True)
    return out.astype(out_dtype) if out_dtype != mx.float32 else out


def load(folder, dtype=None, bits=None):
    from tokenizers import Tokenizer
    if dtype is None:
        dtype = getattr(mx, os.environ.get('HOMEROW_SENT_DTYPE') or 'float16')
    if bits is None:
        bits = int(os.environ.get('HOMEROW_SENT_BITS') or 0)
    w = MLXWriter(folder, dtype, bits)
    w.V = w.W['model.embed_tokens.weight'].shape[0]
    return (w, Tokenizer.from_file(os.path.join(folder, 'tokenizer.json')))


class Front:
    held = 0

    def __init__(self, w, chunk=512):
        self.w, self.chunk, self.ids, self.P, self.LP, self.read = (w, chunk, [], 0, None, 0)
        e = mx.zeros((w.nkv, 0, w.hd), dtype=w.dt)
        self.k, self.v = ([e] * w.L, [e] * w.L)

    def set(self, ids):
        ids = list(ids)
        c = 0
        while c < min(len(ids), len(self.ids)) and ids[c] == self.ids[c]:
            c += 1
        c = min(c, len(ids) - 1)
        if c < self.P:
            self.k, self.v = ([a[:, :c] for a in self.k], [a[:, :c] for a in self.v])
            self.P, self.ids = (c, self.ids[:c])
        for a in range(c, len(ids), self.chunk):
            self._extend(ids[a:a + self.chunk])
        return self

    def grow(self, ids, n, stop=None):
        ids = list(ids)
        c, m = (0, min(len(ids), len(self.ids)))
        while c < m and ids[c] == self.ids[c]:
            c += 1
        if c == len(ids) == len(self.ids) and self.LP is not None:
            return False
        c = min(c, len(ids) - 1)
        if c < self.P:
            self.k, self.v = ([a[:, :c] for a in self.k], [a[:, :c] for a in self.v])
            self.P, self.ids = (c, self.ids[:c])
        self._extend(ids[c:c + n], stop)
        return True

    def fork(self, n):
        F = Front(self.w, self.chunk)
        n = min(n, self.P)
        F.k, F.v = ([a[:, :n] for a in self.k], [a[:, :n] for a in self.v])
        F.ids, F.P = (list(self.ids[:n]), n)
        if n == self.P:
            F.LP = self.LP
        return F

    def _extend(self, ids, stop=None):
        w, n, P0 = (self.w, len(ids), self.P)
        k0, v0 = (list(self.k), list(self.v))
        g, hd = (w.nkv, w.hd)
        scale = hd ** (-0.5)
        mask = 'causal' if n > 1 else None
        x = w.embed(mx.array(ids))
        for i in range(w.L):
            if stop is not None and i and (i % YIELD_LAYERS == 0):
                if stop():
                    self.k, self.v = (k0, v0)
                    self.held += 1
                    return False
                mx.async_eval(x, *self.k[i - YIELD_LAYERS:i], *self.v[i - YIELD_LAYERS:i])
            p = f'model.layers.{i}.'
            y = w._norm(x, p + 'input_layernorm')
            q, k, v = w.qkv_proj(i, y)
            q = q.reshape(1, n, w.nh, hd)
            k = k.reshape(1, n, g, hd)
            v = v.reshape(1, n, g, hd)
            if w.qk_norm:
                q, k = (w._norm(q, p + 'self_attn.q_norm'), w._norm(k, p + 'self_attn.k_norm'))
            q, k, v = (q.transpose(0, 2, 1, 3), k.transpose(0, 2, 1, 3), v.transpose(0, 2, 1, 3))
            q, k = (w.rope(q, P0), w.rope(k, P0))
            Kc = mx.concatenate([self.k[i], k[0]], axis=1)
            Vc = mx.concatenate([self.v[i], v[0]], axis=1)
            self.k[i], self.v[i] = (Kc, Vc)
            o = mx.fast.scaled_dot_product_attention(q, Kc[None], Vc[None], scale=scale, mask=mask)
            x = x + w.lin(o.transpose(0, 2, 1, 3).reshape(n, w.nh * hd), p + 'self_attn.o_proj')
            x = x + w.mlp(w._norm(x, p + 'post_attention_layernorm'), p, i)
        self.LP = log_softmax(w.head(w._norm(x[-1:], 'model.norm')), out_dtype=w.lp_dtype)
        self.P += n
        self.ids += list(ids)
        self.read += n
        mx.eval(self.LP, self.k, self.v)
        return True


def _attn_g1_f0_p(qs, fk, fv, pk, pv, ko, vo, bad):
    N, g, h, hd = qs.shape
    F0 = fk.shape[1]
    P = pk.shape[2]
    qflat = qs.transpose(1, 0, 2, 3).reshape(g, N * h, hd)
    sf = (qflat @ fk.swapaxes(-1, -2)).reshape(g, N, h, F0).transpose(1, 0, 2, 3)
    sp = (qflat[None] @ pk.swapaxes(-1, -2)).reshape(g, N, h, P).transpose(1, 0, 2, 3)
    sc = qs @ ko.swapaxes(-1, -2)
    s_rest = mx.where(bad, mx.array(-1e4, dtype=qs.dtype), mx.concatenate([sp, sc], axis=-1))
    pr = mx.softmax(mx.concatenate([sf, s_rest], axis=-1), axis=-1, precise=True)
    o = pr[..., F0 + P:] @ vo
    op = pr[..., F0:F0 + P].transpose(1, 0, 2, 3).reshape(1, g, N * h, P) @ pv
    of = pr[..., :F0].transpose(1, 0, 2, 3).reshape(g, N * h, F0) @ fv
    return (o + (op[0] + of).reshape(g, N, h, hd).transpose(1, 0, 2, 3)).reshape(N, g * h * hd)


def _attn_g1_f0(qs, fk, fv, ko, vo, bad):
    N, g, h, hd = qs.shape
    F0 = fk.shape[1]
    qflat = qs.transpose(1, 0, 2, 3).reshape(g, N * h, hd)
    sf = (qflat @ fk.swapaxes(-1, -2)).reshape(g, N, h, F0).transpose(1, 0, 2, 3)
    s_rest = mx.where(bad, mx.array(-1e4, dtype=qs.dtype), qs @ ko.swapaxes(-1, -2))
    pr = mx.softmax(mx.concatenate([sf, s_rest], axis=-1), axis=-1, precise=True)
    o = pr[..., F0:] @ vo
    of = pr[..., :F0].transpose(1, 0, 2, 3).reshape(g, N * h, F0) @ fv
    return (o + of.reshape(g, N, h, hd).transpose(1, 0, 2, 3)).reshape(N, g * h * hd)


_C_ATTN_F0_P = _attn_g1_f0_p
_C_ATTN_F0 = _attn_g1_f0


class Cache:
    fixed = None
    names = ()
    lines, head = ((), None)
    nk = nv = None
    apart = True

    def __init__(self, w, dev=None, dt=None):
        self.w = w

    @classmethod
    def after(cls, w, front):
        c = cls(w)
        c.fixed = front
        g, hd = (w.nkv, w.hd)
        e = mx.zeros((1, g, 0, hd), dtype=w.dt)
        c.pk, c.pv, c.k, c.v = ([e] * w.L, [e] * w.L, [e] * w.L, [e] * w.L)
        c.plen, c.pos, c.line = ([0], [front.P], [0])
        c.mask = mx.zeros((1, 0), dtype=mx.bool_)
        return c

    def copy(self):
        c = self.__class__.__new__(self.__class__)
        c.__dict__.update(self.__dict__)
        c.pk, c.pv, c.k, c.v = (list(self.pk), list(self.pv), list(self.k), list(self.v))
        c.plen, c.pos, c.line = (list(self.plen), list(self.pos), list(self.line))
        return c

    def share(self, n):
        self.nk, self.nv = ([a[0, :, :n] for a in self.pk], [a[0, :, :n] for a in self.pv])
        self.pk, self.pv = ([a[:, :, n:] for a in self.pk], [a[:, :, n:] for a in self.pv])
        self.plen = [self.plen[0] - n]

    def rows(self, keep, ix=None):
        if list(keep) == list(range(len(self.pos))):
            return
        ix = mx.array(keep) if ix is None else ix
        self.k, self.v = ([a[ix] for a in self.k], [a[ix] for a in self.v])
        self.mask = self.mask[ix]
        self.pos, self.line = ([self.pos[r] for r in keep], [self.line[r] for r in keep])

    def prefix(self, seqs):
        w, f = (self.w, self.fixed)
        F0 = f.P if f is not None else 0
        n, G = (max(map(len, seqs)), len(seqs))
        g, h, hd = (w.nkv, w.nh // w.nkv, w.hd)
        x = w.embed(mx.array([s + [0] * (n - len(s)) for s in seqs]))
        causal = mx.arange(n)[:, None] >= mx.arange(n)[None]
        self.pk, self.pv = ([], [])
        for i in range(w.L):
            p = f'model.layers.{i}.'
            y = w._norm(x, p + 'input_layernorm')
            q, k, v = w.qkv_proj(i, y)
            q = q.reshape(G, n, w.nh, hd)
            k = k.reshape(G, n, g, hd)
            v = v.reshape(G, n, g, hd).transpose(0, 2, 1, 3)
            if w.qk_norm:
                q, k = (w._norm(q, p + 'self_attn.q_norm'), w._norm(k, p + 'self_attn.k_norm'))
            q, k = (q.transpose(0, 2, 1, 3), k.transpose(0, 2, 1, 3))
            q, k = (w.rope(q, F0), w.rope(k, F0))
            self.pk.append(k)
            self.pv.append(v)
            qg = (q * hd ** (-0.5)).reshape(G, g, h, n, hd)
            so = mx.where(causal, (qg @ k[:, :, None].swapaxes(-1, -2)).astype(mx.float32), -1e+30)
            if f is not None:
                sf = (qg @ f.k[i][None, :, None].swapaxes(-1, -2)).astype(mx.float32)
                pr = mx.softmax(mx.concatenate([sf, so], axis=-1), axis=-1).astype(w.dt)
                o = pr[..., :F0] @ f.v[i][None, :, None] + pr[..., F0:] @ v[:, :, None]
            else:
                o = mx.softmax(so, axis=-1).astype(w.dt) @ v[:, :, None]
            o = o.reshape(G, w.nh, n, hd).transpose(0, 2, 1, 3).reshape(G, n, w.nh * hd)
            x = x + w.lin(o, p + 'self_attn.o_proj')
            x = x + w.mlp(w._norm(x, p + 'post_attention_layernorm'), p, i)
            mx.eval(x, k, v)
        self.plen, self.line = ([len(s) for s in seqs], list(range(G)))
        self.pos = [F0 + len(s) for s in seqs]
        e = mx.zeros((G, g, 0, hd), dtype=w.dt)
        self.k, self.v = ([e] * w.L, [e] * w.L)
        self.mask = mx.zeros((G, 0), dtype=mx.bool_)
        out = log_softmax(w.head(w._norm(x, 'model.norm')[mx.arange(G), mx.array(self.plen) - 1]), out_dtype=w.lp_dtype)
        mx.eval(out)
        return out

    def step(self, par, toks, carry):
        w, f = (self.w, self.fixed)
        F0 = f.P if f is not None else 0
        before = ([(f.k, f.v)] if F0 else []) + ([(self.nk, self.nv)] if self.nk is not None else [])
        F0 += self.nk[0].shape[1] if self.nk is not None else 0
        N, ixl = (len(par), par + carry)
        rows = len(ixl)
        p0l = [self.pos[i] for i in par]
        self.line = [self.line[i] for i in ixl]
        self.pos = [self.pos[i] + (j < N) for j, i in enumerate(ixl)]
        G = len(self.plen)
        P = self.pk[0].shape[2]
        if G == 1:
            up = mx.array(np.concatenate([ixl, p0l, toks, self.plen]).astype(np.int32))
            ix = up[:rows]
            p0 = up[rows:rows + N]
            tk = up[rows + N:rows + 2 * N]
            plen = up[rows + 2 * N:]
            grid = gi = si = None
        else:
            cnt, slot = ({}, [])
            for g_ in self.line[:N]:
                slot.append(cnt.get(g_, 0))
                cnt[g_] = slot[-1] + 1
            Rm = max(cnt.values())
            grid = np.full((G, Rm), N, np.int64)
            grid[self.line[:N], slot] = np.arange(N)
            up = mx.array(np.concatenate([ixl, p0l, toks, grid.reshape(-1), self.line[:N], slot, self.plen]).astype(np.int32))
            o = np.cumsum([0, rows, N, N, G * Rm, N, N, G]).tolist()
            ix, p0, tk, grid, gi, si, plen = (up[o[k]:o[k + 1]] for k in range(7))
            grid = grid.reshape(G, Rm)
        self.carry = ix[N:]
        same = ixl == list(range(len(self.k[0]) if self.k[0].ndim else 0)) and len(ixl) == self.mask.shape[0]
        self.mask = mx.concatenate([self.mask if same else self.mask[ix], (mx.arange(rows) < N)[:, None]], axis=1)
        if w.mode != 'fast':
            cos, sin = w.cos_sin(p0)
            cos, sin = (cos.astype(w.dt)[:, None, None], sin.astype(w.dt)[:, None, None])
        x = w.embed(tk)
        if G == 1:
            if P:
                p_bad = mx.broadcast_to((mx.arange(P) >= plen[0])[None], (N, P))
                bad = mx.concatenate([p_bad, mx.logical_not(self.mask[:N])], axis=1)[:, None, None]
            else:
                bad = mx.logical_not(self.mask[:N])[:, None, None]
        else:
            bad = mx.concatenate([(mx.arange(P)[None] >= plen[:, None])[gi], mx.logical_not(self.mask[:N])], axis=1)[:, None, None]
        g, h, hd = (w.nkv, w.nh // w.nkv, w.hd)
        mode = w.mode
        use_g1_fast = (G == 1 and F0 > 0 and self.nk is None and mode == 'fast')
        neg_inf = mx.array(-1e4, dtype=w.dt)
        for i in range(w.L):
            p = f'model.layers.{i}.'
            if mode == 'plain':
                y = w._norm(x, p + 'input_layernorm')
                q, k, v = w.qkv_proj(i, y)
                q = q.reshape(N, w.nh, hd)
                k = k.reshape(N, g, 1, hd)
                v = v.reshape(N, g, 1, hd)
                if w.qk_norm:
                    q, k = (w._norm(q, p + 'self_attn.q_norm'), w._norm(k, p + 'self_attn.k_norm'))
                q = q.reshape(N, g, h, hd)
                q, k = (_rot(q, cos, sin, hd), _rot(k, cos, sin, hd))
                qs = q * hd ** (-0.5)
            else:
                qs, k, v = w.block(i, 'pre')(x, p0) if mode == 'fast' else w.block(i, 'pre')(x, cos, sin)
            if rows > N:
                k = mx.pad(k, [(0, rows - N), (0, 0), (0, 0), (0, 0)])
                v = mx.pad(v, [(0, rows - N), (0, 0), (0, 0), (0, 0)])
            ko = mx.concatenate([self.k[i] if same else self.k[i][ix], k], axis=2)
            vo = mx.concatenate([self.v[i] if same else self.v[i][ix], v], axis=2)
            self.k[i], self.v[i] = (ko, vo)
            if use_g1_fast:
                if P:
                    o_flat = _C_ATTN_F0_P(qs, f.k[i], f.v[i], self.pk[i], self.pv[i], ko[:N], vo[:N], bad)
                else:
                    o_flat = _C_ATTN_F0(qs, f.k[i], f.v[i], ko[:N], vo[:N], bad)
                x = w.block(i, 'post')(x, o_flat)
                continue
            parts = []
            if P and G == 1:
                sp = qs.transpose(1, 0, 2, 3).reshape(1, g, N * h, hd) @ self.pk[i].swapaxes(-1, -2)
                parts.append(sp.reshape(g, N, h, P).transpose(1, 0, 2, 3))
            elif P:
                Q = mx.concatenate([qs, mx.zeros((1, g, h, hd), dtype=qs.dtype)])[grid]
                sp = Q.transpose(0, 2, 1, 3, 4).reshape(G, g, Rm * h, hd) @ self.pk[i].swapaxes(-1, -2)
                parts.append(sp.reshape(G, g, Rm, h, P).transpose(0, 2, 1, 3, 4)[gi, si])
            parts.append(qs @ ko[:N].swapaxes(-1, -2))
            s = mx.where(bad, neg_inf, mx.concatenate(parts, axis=-1))
            for fk, _ in reversed(before):
                n = fk[i].shape[1]
                sf = qs.transpose(1, 0, 2, 3).reshape(g, N * h, hd) @ fk[i].swapaxes(-1, -2)
                s = mx.concatenate([sf.reshape(g, N, h, n).transpose(1, 0, 2, 3), s], axis=-1)
            pr = mx.softmax(s, axis=-1, precise=True)
            o = pr[..., F0 + P:] @ vo[:N]
            if P and G == 1:
                op = pr[..., F0:F0 + P].transpose(1, 0, 2, 3).reshape(1, g, N * h, P) @ self.pv[i]
                o = o + op.reshape(g, N, h, hd).transpose(1, 0, 2, 3)
            elif P:
                A = mx.concatenate([pr[..., F0:F0 + P], mx.zeros((1, g, h, P), dtype=pr.dtype)])[grid]
                op = A.transpose(0, 2, 1, 3, 4).reshape(G, g, Rm * h, P) @ self.pv[i]
                o = o + op.reshape(G, g, Rm, h, hd).transpose(0, 2, 1, 3, 4)[gi, si]
            a = 0
            for _, fv in before:
                n = fv[i].shape[1]
                of = pr[..., a:a + n].transpose(1, 0, 2, 3).reshape(g, N * h, n) @ fv[i]
                o, a = (o + of.reshape(g, N, h, hd).transpose(1, 0, 2, 3), a + n)
            if mode == 'plain':
                x = x + w.lin(o.reshape(N, w.nh * hd), p + 'self_attn.o_proj')
                x = x + w.mlp(w._norm(x, p + 'post_attention_layernorm'), p, i)
            else:
                x = w.block(i, 'post')(x, o.reshape(N, w.nh * hd))
        if mode == 'plain':
            return log_softmax(w.head(w._norm(x, 'model.norm')), out_dtype=w.lp_dtype)
        return w.block(None, 'head')(x)

    def settle(self, moves, used):
        gs, ps, rs, cs, clear = ([], [], [], [], np.zeros(0, np.int64))
        if moves:
            need, P = (max((self.plen[g] + len(c) for g, _, c in moves)), self.pk[0].shape[2])
            if need > P:
                padw = [(0, 0), (0, 0), (0, need - P + 16), (0, 0)]
                self.pk = [mx.pad(a, padw) for a in self.pk]
                self.pv = [mx.pad(a, padw) for a in self.pv]
            for g, r, c in moves:
                for j, col in enumerate(c):
                    gs.append(g)
                    ps.append(self.plen[g] + j)
                    rs.append(r)
                    cs.append(col)
                self.plen[g] += len(c)
            cols = {g: c for g, _, c in moves}
            m = [(r, c) for r, g in enumerate(self.line) if g in cols for c in cols[g]]
            clear = np.zeros(self.mask.shape, np.int64)
            a = np.array(m)
            clear[a[:, 0], a[:, 1]] = 1
        cut = len(used) < self.mask.shape[1]
        up = mx.array(np.concatenate([gs, ps, rs, cs, clear.reshape(-1), list(used) if cut else []]).astype(np.int32))
        n = len(gs)
        if moves:
            gs, ps, rs, cs = (up[k * n:(k + 1) * n] for k in range(4))
            for name, own in (('pk', self.k), ('pv', self.v)):
                out = []
                for i, a in enumerate(getattr(self, name)):
                    T = a.transpose(0, 2, 1, 3)
                    T[gs, ps] = own[i].transpose(0, 2, 1, 3)[rs, cs]
                    out.append(T.transpose(0, 2, 1, 3))
                setattr(self, name, out)
            self.mask = mx.logical_and(self.mask, (up[4 * n:4 * n + clear.size] == 0).reshape(self.mask.shape))
        if cut:
            u = up[4 * n + clear.size:]
            self.k = [mx.take(a, u, axis=2) for a in self.k]
            self.v = [mx.take(a, u, axis=2) for a in self.v]
            self.mask = mx.take(self.mask, u, axis=1)


def topk_rows(z, k):
    M = z.shape[1]
    if k >= M:
        ix = mx.argsort(-z, axis=1)
    else:
        ix = mx.argpartition(-z, kth=k - 1, axis=1)[:, :k]
        ix = mx.take_along_axis(ix, mx.argsort(-mx.take_along_axis(z, ix, axis=1), axis=1), axis=1)
    return (mx.take_along_axis(z, ix, axis=1), ix)

def look(o, LP, flats, xs=False, places=0):
    n = [len(f[0]) for f in flats]
    if not n or max(n) == 0:
        return [([], [], np.zeros(0, np.float32)) if xs else ([], []) for _ in flats]
    # Gather only requested (row, token) scores on GPU, then run tiny top-k selection on CPU in L1 cache.
    if len(flats) == 1:
        r_idx = mx.array(flats[0][0].astype(np.int32))
        t_idx = mx.array(flats[0][1].astype(np.int32))
    else:
        r_idx = mx.array(np.concatenate([f[0] for f in flats]).astype(np.int32))
        t_idx = mx.array(np.concatenate([f[1] for f in flats]).astype(np.int32))
    x_all = LP[r_idx, t_idx].astype(mx.float32)
    mx.eval(x_all)
    x_np = np.array(x_all, dtype=np.float32)
    lam = o.lam
    out = []
    off = 0
    inner_cap = max(o.inner, places)
    for f, m in zip(flats, n):
        x = x_np[off:off + m]
        off += m
        if m == 0:
            out.append(([], [], x) if xs else ([], []))
            continue
        lx = lam * x
        z0 = f[2] + lx
        z1 = f[3] + lx
        z2 = f[4] + lx
        kf = min(2 * o.beam, m)
        ku = min(int(1.5 * inner_cap) * (o.beam if o.apart else 1), m)
        if kf < m:
            fi = np.argpartition(-z0, kf - 1)[:kf]
            fi = fi[np.argsort(-z0[fi])]
        else:
            fi = np.argsort(-z0)
        fv = z0[fi]
        vf = int((fv > -1e20).sum())
        fi = fi[:vf]
        fin = list(zip(fv[:vf].tolist(), f[5][fi].tolist(), f[1][fi].tolist(), x[fi].tolist(), f[6][fi].tolist()))
        if ku < m:
            ui = np.argpartition(-z1, ku - 1)[:ku]
            ui = ui[np.argsort(-z1[ui])]
        else:
            ui = np.argsort(-z1)
        uv = z1[ui]
        vu = int((uv > -1e20).sum())
        ui = ui[:vu]
        unf = list(zip(uv[:vu].tolist(), z2[ui].tolist(), f[5][ui].tolist(), f[1][ui].tolist(), x[ui].tolist(), f[6][ui].tolist()))
        out.append((fin, unf, x) if xs else (fin, unf))
    return out


class Mixer:

    def __init__(self):
        self.U, self.key = (None, None)

    def __call__(self, m, LP, tails, lims=None):
        key = (id(m.u), float(m.u.sum()))
        if self.U is None or self.key != key:
            self.U, self.key = (mx.array((m.u / max(m.u.sum(), 1)).astype(np.float32)), key)
        v = [m.vec(t) for t in tails] if lims is None else [m.vec(t, l) for t, l in zip(tails, lims)]
        n = [len(x[0]) for x in v]
        k, s = (len(v), sum(n))
        up = [np.array([x[2] for x in v], np.float32)]
        if s:
            up += [np.repeat(np.arange(k), n).astype(np.float32), np.concatenate([x[0] for x in v]).astype(np.float32), np.concatenate([x[1] for x in v]).astype(np.float32)]
        up = mx.array(np.concatenate(up))
        P = mx.exp(LP.astype(mx.float32)) * (1 - m.uni) + m.uni * self.U[None]
        P = P * up[:k][:, None]
        if s:
            P = P.at[up[k:k + s].astype(mx.int32), up[k + s:k + 2 * s].astype(mx.int32)].add(up[k + 2 * s:])
        out = mx.log(mx.maximum(P, 1e-30))
        return out.astype(LP.dtype) if LP.dtype != mx.float32 else out
