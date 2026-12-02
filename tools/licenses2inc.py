#!/usr/bin/env python3
"""Embeds the licenses/ folder in otb: writes licenses.inc (Pascal constants
for Help > About). Run from anywhere after changing licenses/index.txt or a
license text. The tree-sitter versions ("*" in the index) are read from the
tags pinned in tools/build-treesitter.sh."""
import os, re, sys
root = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
lic = os.path.join(root, 'licenses')
script = open(os.path.join(root, 'tools', 'build-treesitter.sh'), encoding='utf-8').read()
tags = {'tree-sitter': re.search(r'^RUNTIME_TAG=(\S+)', script, re.M).group(1)}
for repo, tag in re.findall(r'^\s*\w+\s*\|\s*\w+\s*\|\s*\S+/(\S+)\s*\|\s*(\S+)\s*\|', script, re.M):
    tags[repo] = tag

def pas(s):
    """a Pascal string expression for s, one source line per text line"""
    out = []
    for line in s.split('\n'):
        parts, cur = [], ''
        for ch in line:
            if ch == "'": cur += "''"
            elif ch == '\t': cur += '    '
            elif ord(ch) < 32: continue
            else: cur += ch
            if len(cur) > 200:
                parts.append("'" + cur + "'"); cur = ''
        parts.append("'" + cur + "'" if cur or not parts else '')
        out.append(' + '.join(p for p in parts if p) + '#10')
    return ' +\n    '.join(out)

rows = []
for n, l in enumerate(open(os.path.join(lic, 'index.txt'), encoding='utf-8')):
    l = l.strip()
    if not l or l.startswith('#'): continue
    f = [x.strip() for x in l.split('|')]
    if len(f) != 7: sys.exit('index.txt line %d: 7 fields expected' % (n + 1))
    if f[2] == '*':
        name = os.path.splitext(f[0])[0]
        if name not in tags: sys.exit('no pinned tag for %s in build-treesitter.sh' % name)
        f[2] = tags[name]
    f.append(open(os.path.join(lic, f[0]), encoding='utf-8').read().rstrip('\n'))
    rows.append(f)

o = ['{ generated from licenses/ by tools/licenses2inc.py - do not edit }', 'const']
for i, r in enumerate(rows):
    o.append('  LicenseText%d =\n    %s;' % (i, pas(r[7])))
o.append('  Packages: array[0..%d] of TPackageInfo = (' % (len(rows) - 1))
q = lambda s: "'" + s.replace("'", "''") + "'"
for i, r in enumerate(rows):
    o.append('    (Name: %s; Version: %s; License: %s; Home: %s; UsedFor: %s; Platform: %s; Text: LicenseText%d)%s'
             % (q(r[1]), q(r[2]), q(r[3]), q(r[4]), q(r[5]), q(r[6]), i, ',' if i < len(rows) - 1 else ');'))
open(os.path.join(root, 'licenses.inc'), 'w', encoding='utf-8').write('\n'.join(o) + '\n')
print('licenses.inc: %d packages' % len(rows))
