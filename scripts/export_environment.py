#!/usr/bin/env python3
"""Export only allowlisted environment structure; never copy live authentication files."""
import argparse
import copy
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tomllib

TOP_KEYS = ("model_provider", "model", "model_reasoning_effort", "disable_response_storage",
            "model_catalog_json", "model_context_window", "model_auto_compact_token_limit")
SECTIONS = {"features": ("js_repl", "memories", "local_thread_store_compression"),
            "memories": ("generate_memories", "use_memories"),
            "desktop": ("followUpQueueMode", "conversationDetailMode", "open-link-in-target-preference"),
            "windows": ("sandbox",)}


def portable_config(source):
    result = {k: copy.deepcopy(source[k]) for k in TOP_KEYS if k in source}
    for section, keys in SECTIONS.items():
        values = {k: source[section][k] for k in keys if k in source.get(section, {})}
        if values:
            result[section] = values
    result["plugins"] = {name: {"enabled": bool(value.get("enabled", False))}
                         for name, value in source.get("plugins", {}).items()}
    for name, value in source.get("model_providers", {}).items():
        provider = {k: value[k] for k in ("name", "wire_api", "requires_openai_auth", "request_max_retries",
                    "stream_max_retries", "stream_idle_timeout_ms") if k in value}
        provider.update(base_url="${CODEX_PROVIDER_BASE_URL}", env_key="CODEX_PROVIDER_API_KEY")
        result.setdefault("model_providers", {})[name] = provider
    for name, value in source.get("marketplaces", {}).items():
        market = {k: value[k] for k in ("source_type", "ref") if k in value}
        if value.get("source_type") != "local" and re.search(r"https?://[^/]+@|[?&](token|key|secret)=", value.get("source", ""), re.I):
            raise ValueError("Credential-bearing marketplace URL cannot be exported")
        market["source"] = ("${MARKETPLACE_" + re.sub(r"[^A-Z0-9]", "_", name.upper()) + "}"
                            if value.get("source_type") == "local" else value.get("source", ""))
        result.setdefault("marketplaces", {})[name] = market
    return result


def to_toml(data):
    lines = []
    def scalar(value):
        if isinstance(value, bool):
            return str(value).lower()
        if isinstance(value, str):
            return json.dumps(value, ensure_ascii=False)
        if isinstance(value, (int, float)):
            return str(value)
        if isinstance(value, list):
            return "[" + ", ".join(scalar(item) for item in value) + "]"
        raise ValueError("Unsupported TOML value type")
    def visit(node, keys):
        if keys:
            lines.extend(("", "[" + ".".join(json.dumps(k) for k in keys) + "]"))
        for key, value in node.items():
            if not isinstance(value, dict):
                lines.append(json.dumps(key) + " = " + scalar(value))
        for key, value in node.items():
            if isinstance(value, dict):
                visit(value, keys + [key])
    visit(data, [])
    return "\n".join(lines) + "\n"


def portable_hooks(data, home):
    def walk(value):
        if isinstance(value, dict):
            return {k: walk(v) for k, v in value.items()}
        if isinstance(value, list):
            return [walk(v) for v in value]
        if isinstance(value, str):
            return re.sub(re.escape(str(home)), lambda _: "${HOME}", value, flags=re.I)
        return value
    return walk(data)


def credential_values(data):
    values = []
    def walk(node):
        if isinstance(node, dict):
            for k, v in node.items():
                if isinstance(v, str) and re.search(r"(?i)(token|secret|password|authorization|api.?key)", k):
                    if len(v) >= 8 and not re.fullmatch(r"\$\{[^}]+\}", v) and not k.endswith(("env_var", "env_key")):
                        values.append(v)
                walk(v)
        elif isinstance(node, list):
            for item in node:
                walk(item)
    walk(data)
    return values


def validate_text(text, credentials):
    if any(value in text for value in credentials):
        raise ValueError("Output contains a source credential; no values displayed")
    if re.search(r'(?im)(?<![a-z])[a-z]:[\\/]|\\\\\?\\|(?:^|["\s])\\\\[a-z0-9_-]+\\', text):
        raise ValueError("Output contains a machine-specific absolute path")
    if re.search(r"(?i)\b(?:github_pat_|ghp_|ntn_|sk-proj-)[a-z0-9_-]{15,}", text):
        raise ValueError("Output contains a credential-shaped value")


def write_if_changed(path, text):
    if path.exists() and path.read_text(encoding="utf-8-sig") == text:
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    temp = path.with_name(path.name + ".export-tmp")
    temp.write_text(text, encoding="utf-8", newline="\n")
    temp.replace(path)


def export(home, repo):
    config_file = home / ".codex/config.toml"
    source = tomllib.loads(config_file.read_text(encoding="utf-8-sig"))
    credentials = credential_values(source)
    registry = json.loads((repo / "mcp/mcp-servers.json").read_text(encoding="utf-8-sig"))["servers"]
    result = portable_config(source)
    active = [name for name in source.get("mcp_servers", {}) if name != "node_repl"]
    unknown = set(active) - set(registry)
    if unknown:
        raise ValueError("Canonical registry missing server names: " + ", ".join(sorted(unknown)))
    for name in active:
        server = registry[name]
        native = {k: server[k] for k in ("command", "args", "url", "env") if k in server}
        if name == "github":
            native = {"url": server["url"], "bearer_token_env_var": "GITHUB_MCP_PAT"}
        result.setdefault("mcp_servers", {})[name] = native
    files = {"codex/config.toml.template": "# Generated safe structure. Render placeholders locally; do not copy over a live config.\n" + to_toml(result)}
    hooks_file = home / ".codex/hooks.json"
    if hooks_file.exists():
        hooks = json.loads(hooks_file.read_text(encoding="utf-8-sig"))
        credentials.extend(credential_values(hooks))
        files["codex/hooks.json"] = json.dumps(portable_hooks(hooks, home), ensure_ascii=False, indent=2) + "\n"
    catalog_name = source.get("model_catalog_json")
    if catalog_name:
        if Path(catalog_name).name != catalog_name:
            raise ValueError("Only a relative model catalog filename is exportable")
        catalog = json.loads((home / ".codex" / catalog_name).read_text(encoding="utf-8-sig"))
        files["codex/" + catalog_name] = json.dumps(catalog, ensure_ascii=False, indent=2) + "\n"
    versions = {}
    for tool in ("git", "gh", "node", "uv", "lark-cli"):
        exe = shutil.which(tool)
        if exe:
            try:
                run = subprocess.run([exe, "--version"], capture_output=True, text=True, timeout=15)
                line = run.stdout.splitlines()[0] if run.returncode == 0 and run.stdout else "present; version unverified"
                versions[tool] = line
            except (OSError, subprocess.TimeoutExpired):
                versions[tool] = "present; version unverified"
    manifest = {"schema_version": 1, "platform": "windows", "source_agent": "codex",
                "model_preferences": {k: source[k] for k in ("model", "model_reasoning_effort") if k in source},
                "cli_versions": versions, "active_manual_mcp": active,
                "plugin_ids": list(result["plugins"]),
                "app_managed_not_exported": ["node_repl", "notify", "named pipes", "plugin caches", "hook approval state"],
                "other_not_exported": ["credentials", "auth.json", "sessions", "private workspace", "project trust paths", "ZCode v2 provider config"],
                "required_placeholders": sorted(set(re.findall(r"\$\{([^}]+)\}", "\n".join(files.values())))),
                "credentials_transferred": False, "runtime_e2e_verified": False,
                "file_hash_normalization": "UTF-8 without BOM; LF newlines",
                "files": {name: hashlib.sha256(text.encode()).hexdigest() for name, text in files.items()}}
    files["environment/windows-source.json"] = json.dumps(manifest, ensure_ascii=False, indent=2) + "\n"
    # Validate the complete batch before writing the first file. Exceptions never include secret values.
    for text in files.values():
        validate_text(text, credentials)
    for name, text in files.items():
        write_if_changed(repo / name, text)
    print(json.dumps({"exported_files": list(files), "manual_mcp": len(active), "plugins": len(result["plugins"]),
                      "credentials_exported": False, "source_config_modified": False}))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, default=Path.home())
    parser.add_argument("--repo", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    try:
        export(args.home, args.repo)
    except Exception as error:
        # Do not dump config/command contents or full exceptions (may contain credentials).
        print("Environment export blocked: " + type(error).__name__)
        raise SystemExit(1)
