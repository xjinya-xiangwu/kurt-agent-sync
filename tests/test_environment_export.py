import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("environment_export", ROOT / "scripts/export_environment.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)

class EnvironmentExportTests(unittest.TestCase):
    def test_credentials_and_runtime_are_not_exported(self):
        source = {
            "model": "test-model",
            "notify": [r"C:\Users\fixture\runtime.exe"],
            "projects": {r"E:\private": {"trust_level": "trusted"}},
            "model_providers": {"custom": {
                "name": "Custom", "base_url": "https://private.invalid/v1",
                "wire_api": "responses", "experimental_bearer_token": "fixture-credential",
            }},
            "mcp_servers": {"node_repl": {"env": {"SKY_CUA_NATIVE_PIPE": "runtime-state"}}},
            "plugins": {"example@library": {"enabled": True}},
        }
        exported = MODULE.portable_config(source)
        text = MODULE.to_toml(exported)
        self.assertNotIn("fixture-credential", text)
        self.assertNotIn("private.invalid", text)
        self.assertNotIn("runtime-state", text)
        self.assertNotIn("projects", exported)
        self.assertNotIn("notify", exported)
        self.assertNotIn("node_repl", exported.get("mcp_servers", {}))
        self.assertEqual(exported["model_providers"]["custom"]["env_key"], "CODEX_PROVIDER_API_KEY")
        self.assertTrue(exported["plugins"]["example@library"]["enabled"])

    def test_toml_roundtrip_handles_quoted_keys_and_arrays(self):
        import tomllib
        data = {"plugins": {"example@library": {"enabled": True}}, "path": r"${HOME}\.codex\catalog.json", "array": ["one", "two"]}
        self.assertEqual(tomllib.loads(MODULE.to_toml(data)), data)

    def test_hook_paths_are_portable_and_unknown_paths_block(self):
        home = Path(r"C:\Users\fixture")
        hook = {"hooks": {"Stop": [{"hooks": [{"command": r'& "C:\Users\fixture\AppData\Local\ai-memory\ai-memory.exe"'}]}]}}
        result = MODULE.portable_hooks(hook, home)
        self.assertNotIn(str(home), json.dumps(result))
        self.assertIn("${HOME}", json.dumps(result))
        with self.assertRaises(ValueError):
            MODULE.validate_text(r'command = "E:\Unknown\tool.exe"', [])

    def test_exact_source_credentials_block_output(self):
        with self.assertRaises(ValueError):
            MODULE.validate_text('accidental fixture-credential', ['fixture-credential'])

    def test_credential_url_blocks_export(self):
        with self.assertRaises(ValueError):
            MODULE.portable_config({"marketplaces": {"unsafe": {"source_type": "git", "source": "https://fixture-credential@invalid/repo.git"}}})

    def test_url_and_home_placeholder_are_not_absolute_paths(self):
        MODULE.validate_text('url = "https://example.invalid"; path = "${HOME}\\.codex"', [])

    def test_atomic_write_is_idempotent(self):
        with tempfile.TemporaryDirectory() as temp:
            target = Path(temp) / "config.toml"
            MODULE.write_if_changed(target, "same\n")
            before = target.stat().st_mtime_ns
            MODULE.write_if_changed(target, "same\n")
            self.assertEqual(before, target.stat().st_mtime_ns)

if __name__ == "__main__":
    unittest.main()
