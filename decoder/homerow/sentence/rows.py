# The codes the decoder reads: one for each home key with and without Shift, one for any other character.
from homerow.keymap import CANDIDATES, HOME_KEYS, KEY_OF, SHIFTED
NL = 4
CHAR0 = 8
KEY0 = 103
KEYIDX = {k: i for i, k in enumerate(HOME_KEYS)}
SHIFT_CH = set(SHIFTED)

def needs_shift(c):
    return c.isupper() or c in SHIFT_CH
CANDS = {}
for _k in HOME_KEYS:
    CANDS[_k, 0] = ''.join((c for c in CANDIDATES[_k] if not needs_shift(c)))
    CANDS[_k, 1] = ''.join((c for c in CANDIDATES[_k] if needs_shift(c)))
CHAR_TOKEN = {}
for _c, _k in KEY_OF.items():
    _s = int(needs_shift(_c))
    CHAR_TOKEN[_c] = (KEY0 + 2 * KEYIDX[_k] + _s, 1 + CANDS[_k, _s].index(_c))
