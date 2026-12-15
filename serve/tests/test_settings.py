"""The settings page's config writes (serve/settings.py), the profiles CLI (serve/profiles.py), the one-server lock
(serve/instance.py), and the page routes' access rules."""
import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from serve import instance, profiles, settings


def make_root(tmp: Path) -> Path:
    root = tmp / "vor-v0"
    (root / "profiles").mkdir(parents=True)
    for variant, pid, status, vram in (("c14.1-ctx256k-res32k-vram16gb-ram32gb", "c14.1", "default", 16),
                                       ("c4.2-ctx256k-res32k-vram16gb-ram32gb", "c4.2", "stable", 16),
                                       ("c14.1-ctx256k-res32k-auto-vram8gb-ram62gb", "c14.1", "auto", 8)):
        (root / "profiles" / f"{variant}.json").write_text(json.dumps({
            "id": pid, "variant": variant, "status": status, "note": f"{variant} note",
            "hardware": {"vram_gb": vram, "ram_gb": 32}, "engine": {"max-context": 262144, "kv": "fp16"}}))
    return root


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="vor-settings-"))
        self.root = make_root(self.tmp)
        self.config = self.tmp / "config.json"
        self.config.write_text(json.dumps({"version": 2, "models": [{"model": "/m.vor", "vision": "off"}],
                                           "engine": {"profile": "c14.1-ctx256k-res32k-auto-vram8gb-ram62gb", "spec": 0},
                                           "server": {"host": "127.0.0.1", "port": 8094}}))
        env = mock.patch.dict(os.environ, {}, clear=False)
        env.start()
        os.environ.pop("VOR_STARTED_BY", None)
        self.addCleanup(env.stop)

    def cfg(self):
        return json.loads(self.config.read_text())


class Settings(Base):
    def test_read_shows_the_file_and_the_profiles(self):
        s = settings.read(str(self.config), self.root)
        self.assertIsNone(s["read_only"])
        self.assertEqual(s["profile"], "c14.1-ctx256k-res32k-auto-vram8gb-ram62gb")
        self.assertEqual([p["variant"] for p in s["profiles"]][0], "c14.1-ctx256k-res32k-vram16gb-ram32gb")
        self.assertFalse(s["api_key"])
        self.assertFalse(s["network"])

    def test_profile_and_context_are_written_with_the_context_after_the_profile(self):
        settings.write(str(self.config), {"max_context": 131072}, self.root)
        settings.write(str(self.config), {"profile": "c4.2"}, self.root)   # a short id with one variant
        engine = self.cfg()["engine"]
        self.assertEqual(engine["profile"], "c4.2-ctx256k-res32k-vram16gb-ram32gb")
        self.assertEqual(list(engine)[-1], "max-context")
        self.assertEqual(engine["max-context"], 131072)
        settings.write(str(self.config), {"max_context": None}, self.root)
        self.assertNotIn("max-context", self.cfg()["engine"])

    def test_defaults_go_to_the_model_entry(self):
        settings.write(str(self.config), {"reasoning_effort": "none", "temperature": 0.6}, self.root)
        m = self.cfg()["models"][0]
        self.assertEqual((m["reasoning-effort"], m["temperature"]), ("none", 0.6))
        settings.write(str(self.config), {"reasoning_effort": None, "temperature": None}, self.root)
        self.assertNotIn("reasoning-effort", self.cfg()["models"][0])

    def test_bad_values_write_nothing(self):
        before = self.config.read_text()
        for change in ({"max_context": 1000}, {"temperature": 5}, {"reasoning_effort": "max!"}, {"api_key": "short"},
                       {"profile": "nope"}, {"profile": "c14.1"}, {"surprise": 1}, {"network": True}):
            with self.subTest(change=change), self.assertRaises(ValueError):
                settings.write(str(self.config), change, self.root)
        self.assertEqual(self.config.read_text(), before)

    def test_ram_budget_overrides_the_profile_and_comes_last(self):
        settings.write(str(self.config), {"ram_budget_gib": 21}, self.root)
        engine = self.cfg()["engine"]
        self.assertEqual((engine["resident-budget-gib"], list(engine)[-1]), (21, "resident-budget-gib"))
        self.assertEqual(settings.read(str(self.config), self.root)["ram_budget_gib"], 21)
        for bad in (3, 1025, 20.5, True, "21"):
            with self.assertRaises(ValueError):
                settings.write(str(self.config), {"ram_budget_gib": bad}, self.root)
        settings.write(str(self.config), {"ram_budget_gib": None}, self.root)
        self.assertNotIn("resident-budget-gib", self.cfg()["engine"])

    def test_network_needs_a_key_and_the_key_cannot_go_while_open(self):
        settings.write(str(self.config), {"api_key": "a-long-enough-key", "network": True}, self.root)
        self.assertEqual(self.cfg()["server"]["host"], "0.0.0.0")
        with self.assertRaises(ValueError):
            settings.write(str(self.config), {"api_key": None}, self.root)
        key = self.tmp / "api-key"
        self.assertEqual(self.cfg()["server"]["api-key-file"], str(key.resolve()))
        self.assertEqual(key.read_text(), "a-long-enough-key\n")
        self.assertEqual(key.stat().st_mode & 0o777, 0o600)
        self.assertNotIn("a-long-enough-key", self.config.read_text())
        from serve.config import build_parser, load_config_file      # the server starts with what the page wrote
        settings.write(str(self.config), {"profile": "c14.1-ctx256k-res32k-vram16gb-ram32gb"}, self.root)   # one the repo ships too
        load_config_file(str(self.config), build_parser())
        settings.write(str(self.config), {"api_key": None, "network": False}, self.root)
        self.assertNotIn("api-key-file", self.cfg()["server"])
        self.assertFalse(key.exists())
        self.assertEqual(self.cfg()["server"]["host"], "127.0.0.1")

    def test_read_only_without_a_file_or_under_the_skill(self):
        self.assertIsNotNone(settings.why_read_only(None))
        with mock.patch.dict(os.environ, {"VOR_STARTED_BY": "vor-skill"}):
            with self.assertRaises(ValueError):
                settings.write(str(self.config), {"temperature": 0.5}, self.root)


class Profiles(Base):
    def test_use_switches_and_reports_the_old_one(self):
        new, old = profiles.use("c4.2-ctx256k-res32k-vram16gb-ram32gb", self.config, self.root)
        self.assertEqual((new, old), ("c4.2-ctx256k-res32k-vram16gb-ram32gb", "c14.1-ctx256k-res32k-auto-vram8gb-ram62gb"))
        self.assertEqual(profiles.current(self.cfg()), "c4.2-ctx256k-res32k-vram16gb-ram32gb")

    def test_an_ambiguous_id_names_its_variants(self):
        with self.assertRaisesRegex(ValueError, "several variants"):
            profiles.find("c14.1", self.root)

    def test_the_config_beside_the_install_is_the_default(self):
        self.assertEqual(profiles.default_config(self.root), self.config.resolve())


class Instance(unittest.TestCase):
    def test_a_second_claim_is_refused_with_who_runs(self):
        state = tempfile.mkdtemp(prefix="vor-state-")
        cfg = Path(state) / "c.json"
        cfg.write_text(json.dumps({"engine": {"profile": "c14.1-ctx256k-res32k-vram16gb-ram32gb"}}))
        with mock.patch.dict(os.environ, {"VOR_STATE": state}):
            os.environ.pop("VOR_LOCK_HELD", None)
            mine = instance._held[:]
            instance._held.clear()
            try:
                self.assertIsNone(instance.claim("127.0.0.1", 8094, str(cfg)))
                status = json.loads((Path(state) / "serving.json").read_text())
                self.assertEqual((status["pid"], status["profile"]), (os.getpid(), "c14.1-ctx256k-res32k-vram16gb-ram32gb"))
                import subprocess, sys
                r = subprocess.run([sys.executable, "-c", "from serve import instance; print(instance.claim('h', 1, None))"],
                                   capture_output=True, text=True, env={**os.environ, "VOR_STATE": state},
                                   cwd=str(Path(__file__).resolve().parents[2]))
                self.assertIn("already running (profile c14.1-ctx256k-res32k-vram16gb-ram32gb", r.stdout)
                instance.release()
                self.assertFalse((Path(state) / "serving.json").exists())
            finally:
                for f in instance._held:
                    f.close()
                instance._held[:] = mine


class Pages(Base):
    """The routes in the running server (mock engine)."""

    def setUp(self):
        super().setUp()
        import http.client  # noqa: F401
        from serve import ROOT
        from serve.engine.mock import MockEngine
        from serve.frontend import ChatTemplate
        from serve.handler import serve
        from serve.service import Service
        from serve.util.text import ByteTokenizer
        tok = ByteTokenizer()
        self.svc = Service(MockEngine(tok, "</think>\n\nok", max_context=4096), tok,
                           ChatTemplate.from_file(ROOT / "serve/chat_template.jinja"))
        self.svc.config_path = str(self.config)
        self.httpd = serve(self.svc, port=0)
        self.addCleanup(self.httpd.server_close)
        self.addCleanup(self.httpd.shutdown)
        self.port = self.httpd.server_address[1]

    def req(self, method, path, body=None, headers=None):
        import http.client
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        try:
            c.request(method, path, body=None if body is None else json.dumps(body).encode(), headers=headers or {})
            r = c.getresponse()
            raw = r.read()
            return r.status, (json.loads(raw) if raw[:1] == b"{" else raw)
        finally:
            c.close()

    def test_the_pages_are_served(self):
        for path, mark in (("/chat", b"chat.js"), ("/settings", b"settings.js"), ("/", b"settings")):
            status, body = self.req("GET", path)
            self.assertEqual(status, 200, path)
            self.assertIn(mark, body)
        for name in ("chat.js", "settings.js", "pages.css"):
            self.assertEqual(self.req("GET", f"/web/{name}")[0], 200, name)

    def test_settings_read_and_write_from_this_computer(self):
        status, s = self.req("GET", "/api/settings")
        self.assertEqual(status, 200)
        self.assertEqual(s["config"], str(self.config))
        status, s = self.req("POST", "/api/settings", {"temperature": 0.7},
                             {"Content-Type": "application/json", "Origin": f"http://127.0.0.1:{self.port}"})
        self.assertEqual(status, 200, s)
        self.assertEqual(self.cfg()["models"][0]["temperature"], 0.7)

    def test_another_sites_page_cannot_change_settings(self):
        status, _ = self.req("POST", "/api/settings", {"temperature": 0.1},
                             {"Content-Type": "application/json", "Origin": "https://evil.example"})
        self.assertEqual(status, 403)
        status, _ = self.req("POST", "/api/settings", {"temperature": 0.1}, {"Content-Type": "text/plain"})
        self.assertEqual(status, 415)
        self.assertNotIn("temperature", self.cfg()["models"][0])

    def test_a_bad_value_is_a_400_with_the_reason(self):
        status, body = self.req("POST", "/api/settings", {"max_context": 7}, {"Content-Type": "application/json"})
        self.assertEqual(status, 400)
        self.assertIn("context", body["error"]["message"])


if __name__ == "__main__":
    unittest.main()
