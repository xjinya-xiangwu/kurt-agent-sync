#!/usr/bin/env bash
# Generate per-agent MCP configs from mcp/mcp-servers.json. Requires python3.
# M-S3 (sync-plane-design §4): 8 targets — cursor,vscode,opencode,claude,zcode,codex,workbuddy,kimi.
# Usage: ./setup-mcp.sh [cursor,vscode,opencode,claude,zcode,codex,workbuddy,kimi] [--include-optional]
set -euo pipefail
REPO="$(cd "$(dirname "$0")" && pwd)"
TARGETS="${1:-cursor,vscode,opencode,claude,zcode,codex,workbuddy,kimi}"
EXTRA="${2:-}"
TARGETS="${TARGETS#-Targets }"; TARGETS="${TARGETS//-Targets /}"
python3 - "$REPO" "$TARGETS" "$EXTRA" "$HOME" <<'PYEOF'
import json, os, re, sys, datetime

repo, targets, extra, home = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
include_optional = 'include-optional' in extra
reg = json.load(open(os.path.join(repo, 'mcp', 'mcp-servers.json'), encoding='utf-8'))

def expand(node):
    if isinstance(node, dict):  return {k: expand(v) for k, v in node.items()}
    if isinstance(node, list):  return [expand(v) for v in node]
    if isinstance(node, str):
        node = node.replace('${HOME}', home)
        for t in ('GITHUB_MCP_PAT', 'BAIDU_PAN_MCP_TOKEN'):
            v = os.environ.get(t)
            if v: node = node.replace('${%s}' % t, v)
        return node
    return node

sel = {}
for name, s in reg['servers'].items():
    if s.get('optional') and not include_optional: continue
    if s.get('platforms') and sys.platform != 'win32' and 'windows' in s.get('platforms'): continue
    if s.get('platforms') and sys.platform == 'win32' and s.get('platforms') != ['windows']: continue
    sel[name] = expand(s)

def typed(s):
    o = {'type': s['transport']}
    if s['transport'] == 'stdio': o['command'], o['args'] = s['command'], s['args']
    else:
        o['url'] = s['url']
        if s.get('headers'): o['headers'] = s['headers']
    if s.get('timeoutMs'): o['timeout'] = s['timeoutMs']
    return o

def backup(path, agent):
    if not os.path.exists(path): return
    bdir = os.path.join(os.path.dirname(path), '_backup')
    os.makedirs(bdir, exist_ok=True)
    stamp = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    with open(path, 'rb') as f: data = f.read()
    with open(os.path.join(bdir, f'{agent}-{os.path.basename(path)}.{stamp}.bak'), 'wb') as f: f.write(data)

def merge(path, key_path, build, agent):
    data = {}
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            txt = f.read().strip()
            if txt: data = json.loads(txt)
    cursor = data
    for k in key_path[:-1]:
        if not isinstance(cursor.get(k), dict): cursor[k] = {}
        cursor = cursor[k]
    leaf = key_path[-1]
    if cursor.get(leaf): print(f"  {path}: '{'.'.join(key_path)}' already has entries, merging (existing keys win)")
    bucket = dict(cursor.get(leaf, {}))
    for k, s in sel.items():
        if k not in bucket: bucket[k] = build(s)
    cursor[leaf] = bucket
    backup(path, agent)
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', encoding='utf-8') as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
        f.write('\n')
    print(f'  wrote {path}')

def oc_build(s):
    if s['transport'] == 'stdio':
        return {'type': 'local', 'command': [s['command']] + s['args'], 'enabled': True}
    o = {'type': 'remote', 'url': s['url'], 'enabled': True}
    if s.get('headers'): o['headers'] = s['headers']
    return o

def to_toml_str(v):
    return "'" + v.replace("'", "''") + "'"

def codex_block(name, s):
    if s['transport'] == 'sse':
        print(f"  codex: skip '{name}' (sse 型，Codex 兼容性未验证)")
        return None
    lines = [f'[mcp_servers.{name}]']
    if s['transport'] == 'stdio':
        lines.append('command = ' + to_toml_str(s['command']))
        lines.append('args = [' + ', '.join(to_toml_str(a) for a in s['args']) + ']')
    else:
        lines.append('url = ' + to_toml_str(s['url']))
        env_name = None
        auth = (s.get('headers') or {}).get('Authorization')
        if auth:
            m = re.match(r'^\s*Bearer\s+\$\{([A-Za-z0-9_]+)\}\s*$', auth)
            if m: env_name = m.group(1)
        if env_name: lines.append('bearer_token_env_var = ' + to_toml_str(env_name))
        elif s.get('headers'):
            print(f"  codex: skip '{name}' (非 Bearer 占位符的 headers 无法映射为 env 间接引用)")
            return None
    return '\n'.join(lines)

def merge_codex(path):
    text = ''
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f: text = f.read()
    existing = set()
    for m in re.finditer(r'(?m)^\s*\[mcp_servers\.(?:"([^"]+)"|([A-Za-z0-9_-]+))\]\s*$', text):
        existing.add((m.group(1) or m.group(2)).lower())
    blocks = []
    for k, s in sel.items():
        if k.lower() in existing: continue
        b = codex_block(k, s)
        if b: blocks.append(b)
    if not blocks:
        print(f'  {path}: nothing to add'); return
    backup(path, 'codex')
    stamp = datetime.date.today().isoformat()
    text = text.rstrip() + f'\n\n# --- agent-sync managed (setup-mcp {stamp}) ---\n' + '\n\n'.join(blocks) + '\n'
    with open(path, 'w', encoding='utf-8') as f: f.write(text)
    print(f'  wrote {path} (appended {len(blocks)} managed section(s))')

def write_generated(fname):
    gen = os.path.join(repo, 'mcp', 'generated')
    os.makedirs(gen, exist_ok=True)
    out = {'mcpServers': {k: typed(s) for k, s in sel.items()}}
    p = os.path.join(gen, fname)
    with open(p, 'w', encoding='utf-8') as f:
        json.dump(out, f, ensure_ascii=False, indent=2)
        f.write('\n')
    print(f'  wrote {p} (gitignored)')
    return out

for t in [x.strip() for x in targets.split(',') if x.strip()]:
    if t == 'cursor':
        merge(os.path.join(home, '.cursor', 'mcp.json'), ['mcpServers'], typed, 'cursor')
    elif t == 'vscode':
        base = os.environ.get('APPDATA') or os.path.join(home, '.config')
        merge(os.path.join(base, 'Code', 'User', 'mcp.json'), ['servers'], typed, 'vscode')
    elif t == 'opencode':
        merge(os.path.join(home, '.config', 'opencode', 'opencode.json'), ['mcp'], oc_build, 'opencode')
    elif t == 'claude':
        out = write_generated('claude.mcp.json')
        print('  register user-scope with: claude mcp add-json <server> \'<json>\' -s user')
        print('    servers: ' + ', '.join(out['mcpServers']))
        print('  NOTE: expanded JSON may contain real tokens - it lives only in the gitignored generated file; do not echo it to terminals/logs.')
    elif t == 'zcode':
        merge(os.path.join(home, '.zcode', 'cli', 'config.json'), ['mcp', 'servers'], typed, 'zcode')
    elif t == 'codex':
        merge_codex(os.path.join(home, '.codex', 'config.toml'))
    elif t == 'workbuddy':
        merge(os.path.join(home, '.workbuddy', 'mcp.json'), ['mcpServers'], typed, 'workbuddy')
    elif t == 'kimi':
        write_generated('kimi.mcp.json')
        print('  use: copy to project root .kimi/mcp.json, or paste entries in Kimi settings UI')
    else:
        print(f"  unknown target {t!r} (supported: cursor, vscode, opencode, claude, zcode, codex, workbuddy, kimi)")
PYEOF
echo "NOTE: tokenized output files live outside the repo or under mcp/generated/ (gitignored). Never commit them."
