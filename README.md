# kurt-agent-sync

Public program-distribution source for a fast WorkBuddy / multi-agent environment setup.

This repository contains **product scripts, generic skills, placeholder-only MCP templates, and generic instructions**. It does not contain personal memory, private documents, credentials, or session data.

- Private personal environment: `xjinya-xiangwu/Agent-sync` (not public, not required here)
- This repository: program source only — clone it, then the router creates a private environment under **your own** GitHub account.

## What you get

- 241 generic `SKILL.md` skills (WorkBuddy-compatible)
- Router + sync engine (`go.ps1`, `sync.ps1`, `install.ps1`, `setup-mcp.ps1`, `asyn` launcher)
- Canonical MCP registry with placeholders only (`mcp/mcp-servers.json`)
- Generic agent instructions (`global/AGENTS.md`)
- Windows-first. CLI/agent-compatible setup.

## Quick setup (Windows, brand-new machine)

Prerequisites: network access; a GitHub account; WorkBuddy installed. Git and GitHub CLI are auto-installed by the router via winget if missing.

### Step 1 — get the program source

```powershell
git clone https://github.com/xjinya-xiangwu/kurt-agent-sync.git "$env:USERPROFILE\kurt-agent-sync"
```

No GitHub authorization is needed for this step. The repository is public.

### Step 2 — run the router

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\kurt-agent-sync\go.ps1" -ScanOnly
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\kurt-agent-sync\go.ps1"
```

- First line shows the route decision without changing anything.
- Second line performs setup. On a new machine with no private `<your-owner>/Agent-sync`, the router selects **R1**: it authenticates you with GitHub, creates an isolated private environment under your own account, deploys skills and instructions, and installs the `asyn` launcher.
- If it prints `WAIT_AUTH`, sign in with `gh auth login --web`, then rerun the router.

### Step 3 — MCP setup

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File "$env:USERPROFILE\Agent-sync\setup-mcp.ps1" -Targets workbuddy
```

This writes the MCP structure to `~/.workbuddy/mcp.json`. Real tokens are never bundled; fill them locally in WorkBuddy connectors.

### Step 4 — reload WorkBuddy

Restart WorkBuddy. Skills load from `~/.workbuddy/skills`; instructions from `~/.workbuddy/AGENTS.md`.

### Daily sync

Open a new terminal and run:

```bash
asyn
```

## What is and is not synced

Synced: generic skills, global instructions, MCP registry structure, reviewed task handoff packets.

Not synced: credentials, tokens, session transcripts, private notes, personal memory, other users' repositories.

## Safety boundary

- The public repository never receives real secrets. A staged secret gate blocks and exits 5.
- `go.ps1` never binds this public clone as your device. Binding is created only against `<your-owner>/Agent-sync`.
- The router may enter WAIT on unknown identity, permission error, dirty checkout, or conflict. Do not bypass it; resolve the reported evidence and rerun.
- File deployment is not runtime validation. After setup, verify in a fresh WorkBuddy session that skills appear and at least one read-only tool call succeeds.

## Agent prompt (copy to a new WorkBuddy)

See `SETUP-SESSION-PROMPT.md` in this repository for a ready-to-send prompt.
