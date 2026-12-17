"""A one-off helper: replaces the foreign colours in a finished theme with palette keys.
retheme.py IN OUT [--hue]   --hue: recolour the theme instead of just matching its colours"""
import re, sys, tomllib, colorsys, pathlib
root = pathlib.Path(__file__).parent.parent
pal = {k: v for s in tomllib.loads((root/'theme/palette.toml').read_text()).values() for k, v in s.items() if v.startswith('#')}
rgb = lambda h: tuple(int(h.lstrip('#')[i:i+2], 16) for i in (0, 2, 4))
greys = ['void','low','base','raised','high','line','outline','faint','dim','text','strong']
tints = {'red':0,'yellow':40,'green':120,'cyan':180}
def pick(h, hue):
    c = rgb(h); hh, l, s = colorsys.rgb_to_hls(*[x/255 for x in c]); sat = max(c)-min(c)
    near = lambda keys: min(keys, key=lambda k: sum((a-b)**2 for a, b in zip(rgb(pal[k]), c)))
    if not hue:
        return near([k for k in pal if k not in ('on_accent','slate') or pal[k] == '#'+h.lstrip('#').lower() and k == 'slate'])
    deg = hh*360
    if sat < 26 or s < .16 or (l < .25 and 200 < deg < 290):
        return min(greys, key=lambda k: abs(sum(rgb(pal[k]))/765 - l))
    if 185 < deg < 330:
        return 'accent_soft' if l < .35 else 'accent_hi' if l > .78 else 'accent'
    k = min(tints, key=lambda k: min(abs(tints[k]-deg), 360-abs(tints[k]-deg)))
    return k + ('_hi' if l > .6 else '')
def conv(text, hue):
    return re.sub(r'#([0-9a-fA-F]{6})([0-9a-fA-F]{2})?\b', lambda m: m[0] if m[2] == '00' and m[1] == '000000' else '{{%s}}%s' % (pick(m[1].lower(), hue), m[2] or ''), text)
if __name__ == '__main__':
    out = pathlib.Path(sys.argv[2]); out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(conv(pathlib.Path(sys.argv[1]).read_text(), '--hue' in sys.argv))
