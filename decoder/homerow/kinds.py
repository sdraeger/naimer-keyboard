# The kind of writing a line is (search, mail, chat, terminal), from the field and the app in front.
import os
APPS = {**dict.fromkeys(('com.apple.Terminal', 'com.googlecode.iterm2', 'com.mitchellh.ghostty', 'dev.warp.Warp-Stable', 'net.kovidgoyal.kitty', 'org.alacritty', 'org.tabby'), 'prompt'), **dict.fromkeys(('com.apple.mail', 'org.mozilla.thunderbird', 'com.microsoft.Outlook'), 'email'), **dict.fromkeys(('com.apple.MobileSMS', 'net.whatsapp.WhatsApp', 'com.tinyspeck.slackmacgap', 'com.hnc.Discord', 'ru.keepcoder.Telegram', 'org.whispersystems.signal-desktop'), 'chat')}
for _pair in os.environ.get('HOMEROW_CONTEXT_APPS', '').split(','):
    _app, _, _kind = _pair.strip().partition('=')
    if _app:
        APPS[_app] = _kind or None

def source_of(context_kind=None, context_app=None):
    if context_kind == 'plain':
        return None
    if context_kind in ('launcher', 'prompt', 'email', 'chat'):
        return context_kind
    if context_kind in ('search', 'address'):
        return 'search'
    return APPS.get(context_app) if isinstance(context_app, str) else None
