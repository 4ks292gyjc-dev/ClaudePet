#!/bin/bash
# Copies the pet's lines from lines.json into ipad/index.html so the page stays one standalone file.
set -euo pipefail
cd "$(dirname "$0")"
python3 - <<'EOF'
import json, re
d = json.load(open('lines.json', encoding='utf-8'))
lines = json.dumps({k: d[k]['lines'] for k, _ in d['languages']}, ensure_ascii=False, separators=(',', ':'))
p = 'ipad/index.html'
html = open(p, encoding='utf-8').read()
html, n = re.subn(r'/\*LINES\*/.*?/\*END\*/', lambda m: '/*LINES*/' + lines + '/*END*/', html, flags=re.S)
assert n == 1, 'LINES marker not found'
open(p, 'w', encoding='utf-8').write(html)
print('ipad/index.html updated')
EOF
