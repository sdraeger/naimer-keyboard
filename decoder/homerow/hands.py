# One hand (naimer-keyboard hand): each key of one half also stands for the key at the mirrored place of the other half.
# 26 keys (naimer-keyboard keys): each letter key stands for its own character only.
import os
import sys
GRIDS = {
    'qwerty': ('qwertyuiop', 'asdfghjkl;', 'zxcvbnm,./'),
    'norman': ('qwdfkjurl;', 'asetgynioh', 'zxcvbpm,./'),
    'colemak': ('qwfpgjluy;', 'arstdhneio', 'zxcvbkm,./'),
    'dvorak': ("',.pyfgcrl", 'aoeuidhtns', ';qjkxbmwvz'),
    'qwertz': ('qwertzuiop', 'asdfghjkl;', 'yxcvbnm,./'),
}
EXTRA_COL9 = {'dvorak': '/'}
NAMES = GRIDS['norman']
TEN = NAMES[1]
APOSTROPHE_COLUMN = 9
LEFT_APOSTROPHE = (1, 0)
SHIFTED = {':': ';', '?': '/', '"': "'", '<': ',', '>': '.'}
HANDS = {'left': range(0, 5), 'right': range(5, 10), 'all': range(0, 10)}
KEYCODES = ((12, 13, 14, 15, 17, 16, 32, 34, 31, 35), (0, 1, 2, 3, 5, 4, 38, 40, 37, 41), (6, 7, 8, 9, 11, 45, 46, 43, 47, 44))

def setting(name):
    v = os.environ.get(name)
    if v is not None:
        return v.strip()
    path = os.environ.get('HOMEROW_SETTINGS') or os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'settings.env')
    try:
        with open(path, encoding='utf-8') as f:
            for line in f:
                k, eq, v = line.strip().partition('=')
                if eq and k.strip() == name:
                    return v.strip()
    except OSError:
        pass
    return ''

def ten_columns(layout):
    top, home, bottom = GRIDS[layout]
    extra = EXTRA_COL9.get(layout, "'")
    return {TEN[j]: top[j] + home[j] + bottom[j] + (extra if j == APOSTROPHE_COLUMN else '') for j in range(10)}

def hand_columns(layout, hand, rows):
    cols = HANDS[hand]
    if hand == 'all':
        grid = GRIDS[layout]
        return {NAMES[r][j]: grid[r][j] for r in range(3) for j in cols}
    if rows == 'home':
        ten = ten_columns(layout)
        out = {k: '' for k in TEN}
        for j in cols:
            out[TEN[j]] = ten[TEN[j]] + ten[TEN[9 - j]]
        return out
    grid = GRIDS[layout]
    out = {}
    for r in range(3):
        for j in cols:
            out[NAMES[r][j]] = grid[r][j] + grid[r][9 - j] + ("'" if hand == 'left' and (r, j) == LEFT_APOSTROPHE and layout != 'dvorak' else '')
    return out

def place_of(name):
    for r in range(3):
        if name in NAMES[r]:
            return (r, NAMES[r].index(name))
    raise KeyError(name)

def neighbours(keys):
    places = {k: place_of(k) for k in keys}
    rows = len({r for r, _ in places.values()}) > 1
    out = {}
    for k in keys:
        r, j = places[k]
        near = [(r, j - 1), (r, j + 1)] + ([(r - 1, j), (r + 1, j)] if rows else [])
        out[k] = [o for o in keys if places[o] in near]
    return out

def tables(columns, both_forms=False):
    home = ''.join(columns)
    key_of = {}
    for key, chars in columns.items():
        for c in chars:
            key_of[c] = key
            if c.isalpha():
                key_of[c.upper()] = key
    for shifted, base in SHIFTED.items():
        if base in key_of:
            key_of[shifted] = key_of[base]
    cands = {k: '' for k in home}
    for c, key in key_of.items():
        cands[key] += c
    return dict(COLUMNS=dict(columns), SHIFTED={s: b for s, b in SHIFTED.items() if not (both_forms and s in key_of)}, HOME_KEYS=home, KEY_OF=key_of, CANDIDATES=cands)

def map_tables(layout, hand, rows='all'):
    if not hand or hand == 'both':
        return tables(ten_columns(layout))
    return tables(hand_columns(layout, hand, rows), hand in ('left', 'right') and rows == 'all')

def unshifted(t):
    return {k: ''.join((c for c in v if not (c.isupper() or c in t['SHIFTED']))) for k, v in t['CANDIDATES'].items()}

def shifts(t):
    return {k: ''.join((c for c in v if c.isupper() or c in t['SHIFTED'])) for k, v in t['CANDIDATES'].items()}
_SAID = set()

def ignored(name, value, means):
    if name not in _SAID:
        _SAID.add(name)
        print('homerow: %s=%s is not a value it takes: %s' % (name, value, means), file=sys.stderr, flush=True)

def chosen():
    layout, hand = (setting('HOMEROW_LAYOUT').lower(), setting('HOMEROW_HAND').lower())
    if layout and layout not in GRIDS:
        ignored('HOMEROW_LAYOUT', layout, 'not set (qwerty, norman, colemak, dvorak, or qwertz)')
        layout = ''
    if hand == 'both':
        hand = ''
    elif hand and hand not in HANDS:
        ignored('HOMEROW_HAND', hand, 'both hands (right, left, all or both)')
        hand = ''
    if not layout and (not hand):
        return None
    layout = layout or 'norman'
    rows = setting('HOMEROW_HAND_ROWS').lower() or 'all' if hand else ''
    if hand == 'all':
        rows = 'all'
    if hand and rows not in ('all', 'home'):
        ignored('HOMEROW_HAND_ROWS', rows, 'all rows (all or home)')
        rows = 'all'
    return (layout, hand, rows)
HAND_ENV = {'HOMEROW_SLIPS_ONLINE': '0', 'HOMEROW_SLIPS_FILE': '', 'HOMEROW_CASES_FILE': ''}
HOME_ROWS_ENV = dict(HAND_ENV, HOMEROW_SENT_SLIPTAB='0')

def own_env(hand):
    base = setting('HOMEROW_SLIPS_FILE') if hand == 'all' else ''
    if not base:
        return HAND_ENV
    root, ext = os.path.splitext(base)
    return dict(HAND_ENV, HOMEROW_SLIPS_FILE=base if root.endswith('-all') else root + '-all' + ext, HOMEROW_SLIPS_ONLINE=setting('HOMEROW_SLIPS_ONLINE') or '0')

def install(keymap):
    c = chosen()
    if c is None:
        return None
    layout, hand, rows = c
    t = map_tables(layout, hand, rows)
    for name, v in t.items():
        setattr(keymap, name, v)
    keymap.LAYOUT, keymap.HAND, keymap.HAND_ROWS = (layout, hand, rows)
    if hand:
        os.environ.update(own_env(hand) if rows == 'all' else HOME_ROWS_ENV)
    return c

def keycodes(hand):
    cols = HANDS.get(hand)
    if cols is None:
        return {KEYCODES[1][j]: TEN[j] for j in range(10)}
    return {KEYCODES[r][j]: NAMES[r][j] for r in range(3) for j in cols}

def maps():
    out = {}
    for layout in GRIDS:
        for hand in ('both', 'right', 'left'):
            t = map_tables(layout, hand)
            out['%s-%s' % (layout, hand)] = dict(COLUMNS=t['COLUMNS'], HOME_KEYS=t['HOME_KEYS'], KEY_OF=t['KEY_OF'], CANDIDATES=t['CANDIDATES'], UNSHIFTED=unshifted(t), SHIFTS=shifts(t), KEYCODES={str(k): v for k, v in sorted(keycodes(hand).items())})
    return out
