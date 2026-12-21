# The ten home-row keys and the characters each one stands for across supported layouts, one hand's 15 keys, or all 26 letters.
import os
import sys
QWERTY = {'a': 'qaz', 's': 'wsx', 'e': 'edc', 't': 'rfv', 'g': 'tgb', 'y': 'yhn', 'n': 'ujm', 'i': 'ik,', 'o': 'ol.', 'h': "p;/'"}
NORMAN = {'a': 'qaz', 's': 'wsx', 'e': 'dec', 't': 'ftv', 'g': 'kgb', 'y': 'jyp', 'n': 'unm', 'i': 'ri,', 'o': 'lo.', 'h': ";h/'"}
COLEMAK = {'a': 'qaz', 's': 'wrx', 'e': 'fsc', 't': 'ptv', 'g': 'gdb', 'y': 'jhk', 'n': 'lnm', 'i': 'ue,', 'o': 'yi.', 'h': ";o/'"}
DVORAK = {'a': "'a;", 's': ',oq', 'e': '.ej', 't': 'puk', 'g': 'yix', 'y': 'fdb', 'n': 'ghm', 'i': 'ctw', 'o': 'rnv', 'h': 'lsz/'}
QWERTZ = {'a': 'qay', 's': 'wsx', 'e': 'edc', 't': 'rfv', 'g': 'tgb', 'y': 'zhn', 'n': 'ujm', 'i': 'ik,', 'o': 'ol.', 'h': "p;/'"}
LAYOUTS = {'qwerty': QWERTY, 'norman': NORMAN, 'colemak': COLEMAK, 'dvorak': DVORAK, 'qwertz': QWERTZ}

def _setting(env, name):
    v = os.environ.get(env, '').strip().lower()
    if not v:
        try:
            p = os.path.join(os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/Library/Application Support/Naimer Keyboard'), name)
            v = open(p, encoding='utf-8').read().strip().lower()
        except OSError:
            v = ''
    return v

def _layout():
    v = _setting('HOMEROW_LAYOUT', 'layout')
    return v if v in LAYOUTS else 'qwerty'

def _hand():
    v = os.environ.get('HOMEROW_HAND', '').strip().lower()
    if v not in ('', 'right', 'left', 'all', 'both'):
        sys.stderr.write('homerow: the hand %s (HOMEROW_HAND) is not a value it takes: both hands (right, left, all or both)\n' % v)
    return v if v in ('right', 'left', 'all') else ''
LAYOUT = _layout()
HAND = _hand()
COLUMNS = dict(LAYOUTS[LAYOUT])
SHIFTED = {':': ';', '?': '/', '"': "'", '<': ',', '>': '.'}
HOME_KEYS = 'asetgynioh'
KEY_OF = {}
for _key, _chars in COLUMNS.items():
    for _c in _chars:
        KEY_OF[_c] = _key
        if _c.isalpha():
            KEY_OF[_c.upper()] = _key
for _shifted, _base in SHIFTED.items():
    KEY_OF[_shifted] = KEY_OF[_base]
CANDIDATES = {k: '' for k in HOME_KEYS}
for _c, _key in KEY_OF.items():
    CANDIDATES[_key] += _c
HAND_ROWS = 'all'
if HAND:
    from homerow import hands as _hands
    _t = _hands.map_tables(LAYOUT, HAND, HAND_ROWS)
    COLUMNS, SHIFTED, HOME_KEYS, KEY_OF, CANDIDATES = (_t[k] for k in ('COLUMNS', 'SHIFTED', 'HOME_KEYS', 'KEY_OF', 'CANDIDATES'))
    os.environ.update(_hands.HAND_ENV)

def encode(text: str) -> str:
    return ''.join((KEY_OF.get(c, c) for c in text))

def is_valid_decoding(typed: str, decoded: str) -> bool:
    return len(typed) == len(decoded) and encode(decoded) == typed
