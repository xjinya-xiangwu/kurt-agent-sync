#!/usr/bin/env bash
# Agent-sync installer (macOS/Linux). Run: ./install.sh
set -euo pipefail
REPO="$(cd "$(dirname "$0")" && pwd)"
ts=$(date +%Y%m%d-%H%M%S)

echo "== Agent-sync install from $REPO =="

# 1) Skills -> symlink to repo checkout, for every agent that supports the SKILL.md standard
skills_src="$REPO/zcode/skills"
for dst in "$HOME/.zcode/skills" "$HOME/.codex/skills" "$HOME/.claude/skills" "$HOME/.cursor/skills"; do
    mkdir -p "$(dirname "$dst")"
    if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$skills_src" ]; then
        echo "skills symlink already OK: $dst"
    else
        [ -e "$dst" ] && mv "$dst" "$dst.backup-$ts"
        ln -s "$skills_src" "$dst"
        echo "skills symlink created: $dst"
    fi
done

# 2) Unified global instructions -> each agent's global memory/instruction file
agents_src="$REPO/global/AGENTS.md"
for dst in "$HOME/.codex/AGENTS.md" "$HOME/.claude/CLAUDE.md" "$HOME/.gemini/GEMINI.md" "$HOME/.config/opencode/AGENTS.md"; do
    mkdir -p "$(dirname "$dst")"
    [ -f "$dst" ] && ! cmp -s "$dst" "$agents_src" && mv "$dst" "$dst.backup-$ts"
    cp "$agents_src" "$dst"
done
echo "global instructions deployed (codex/claude/gemini/opencode)"

# 3) ZCode memories: file-level add-missing (never overwrite existing local files).
# 2026-10-07 fix: was directory-level skip — new memory files inside existing project
# dirs never deployed even after pull. Same semantics as codex memories / workspace below.
# FORCE_MERGE_MEMORIES=1 adds an update pass (repo-newer files propagated).
mkdir -p "$HOME/.zcode/cli/memories/projects"
if command -v rsync >/dev/null; then
    rsync -a --ignore-existing --exclude '.git' "$REPO/zcode/memories-projects/" "$HOME/.zcode/cli/memories/projects/"
    if [ "${FORCE_MERGE_MEMORIES:-0}" = "1" ]; then
        rsync -a --update --exclude '.git' "$REPO/zcode/memories-projects/" "$HOME/.zcode/cli/memories/projects/"
        echo "zcode memories update pass done (FORCE_MERGE_MEMORIES=1)"
    fi
    echo "zcode memories merged (missing files only; existing files never overwritten)"
else
    for d in "$REPO/zcode/memories-projects"/*/; do
        name=$(basename "$d"); dst="$HOME/.zcode/cli/memories/projects/$name"
        if [ ! -e "$dst" ]; then cp -r "$d" "$dst"; echo "zcode memory added: $name"; fi
        # no rsync: fall back to add-missing dirs only (existing dirs untouched)
    done
    echo "zcode memories merged (add-missing dirs; rsync unavailable)"
fi

# 4) Codex memories: add missing files (+ .git excluded both directions; FORCE adds update pass)
if [ -d "$HOME/.codex/memories" ] && command -v rsync >/dev/null; then
    rsync -a --ignore-existing --exclude '.git' "$REPO/codex/memories/" "$HOME/.codex/memories/"
    if [ "${FORCE_MERGE_MEMORIES:-0}" = "1" ]; then
        rsync -a --update --exclude '.git' "$REPO/codex/memories/" "$HOME/.codex/memories/"
        echo "codex memories update pass done (FORCE_MERGE_MEMORIES=1)"
    fi
    echo "codex memories merged (missing files only)"
else
    mkdir -p "$HOME/.codex"
    [ -d "$HOME/.codex/memories" ] || cp -r "$REPO/codex/memories" "$HOME/.codex/memories"
    echo "codex memories installed"
fi

# 5) Codex hooks.json (only if absent)
[ -f "$HOME/.codex/hooks.json" ] || cp "$REPO/codex/hooks.json" "$HOME/.codex/hooks.json"

# 6) Workspace documents: add missing files (+ .git excluded)
mkdir -p "$HOME/.zcode/workspace/default"
if command -v rsync >/dev/null; then
    rsync -a --ignore-existing --exclude '.git' --exclude 'debug.log' "$REPO/projects/workspace-default/" "$HOME/.zcode/workspace/default/"
fi

# 7) Pre-push secret gate (SYN PRD 5.6) — direct git push is gated too; bypass only by deleting the hook
if [ -d "$REPO/.git/hooks" ]; then
    cp "$REPO/lint/pre-push.sh" "$REPO/.git/hooks/pre-push"
    chmod +x "$REPO/.git/hooks/pre-push"
    echo "pre-push secret gate installed"
fi

# 8) One-command shim asyn -> sync.ps1 -Action sync; only meaningful under Git Bash on
#    Windows (sync.ps1 itself is Windows-only today: robocopy + junctions).
if [ -n "${USERPROFILE:-}" ] && command -v powershell >/dev/null 2>&1; then
    mkdir -p "$HOME/bin"
    cp "$REPO/bin/asyn" "$HOME/bin/asyn"
    chmod +x "$HOME/bin/asyn"
    echo "asyn shim installed to ~/bin (ensure ~/bin is on PATH for new terminals)"
fi

echo
echo "== Manual steps (secrets, NOT auto-applied) =="
echo " 1. Merge zcode/cli.config.template.json into ~/.zcode/cli/config.json (fill \$GITHUB_MCP_PAT / \$BAIDU_PAN_MCP_TOKEN)"
echo " 2. Save codex/config.toml.template as ~/.codex/config.toml (fill \$CODEX_BEARER_TOKEN)"
echo " 3. MCP for other agents: ./setup-mcp.sh (see mcp/FORMATS.md)"
echo " 4. Local MCP servers: see codex/mcp-servers-setup/README.md"
