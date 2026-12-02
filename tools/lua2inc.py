#!/usr/bin/env python3
"""Embeds pluginloader.lua in otb: writes pluginloader.inc (a Pascal string
constant). Run from the source directory after editing the .lua file."""
import os, sys
here = os.path.dirname(os.path.abspath(__file__))
src = os.path.join(here, '..', 'pluginloader.lua')
dst = os.path.join(here, '..', 'pluginloader.inc')
lines = open(src, encoding='utf-8').read().split('\n')
if lines and lines[-1] == '':
    lines.pop()
out = ['{ generated from pluginloader.lua by tools/lua2inc.py or tools/lua2inc.go - do not edit }',
       'const', '  PluginLoaderCode =']
for i, l in enumerate(lines):
    if any(ord(c) > 126 or (ord(c) < 32 and c != '\t') for c in l):
        sys.exit('line %d: use plain ASCII in pluginloader.lua' % (i + 1))
    l = l.replace('\t', '  ').replace("'", "''")
    end = ';' if i == len(lines) - 1 else ' +'
    out.append("    '%s'#10%s" % (l, end))
open(dst, 'w').write('\n'.join(out) + '\n')
print('wrote', os.path.normpath(dst), len(lines), 'lines')
