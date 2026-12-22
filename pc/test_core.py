"""Ağ gerektirmez: sahte ntfy ve Gemini sunucusuyla çalışır.  python -m unittest"""
import datetime as dt
import json
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import core

CODE = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"


class Fake(BaseHTTPRequestHandler):
    topics, gemini, seen, statuses = {}, [], [], []

    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"])).decode()
        if "generateContent" in self.path:
            Fake.seen.append((self.path, json.loads(body)))
            status, reply = Fake.gemini.pop(0)
        else:
            Fake.topics.setdefault(self.path[1:], []).append(body)
            status, reply = 200, {}
        self._send(status, json.dumps(reply))

    def do_GET(self):
        topic = self.path[1:].split("/json")[0]
        self._send(200, "\n".join(json.dumps({"event": "message", "message": m}) for m in Fake.topics.get(topic, [])))

    def _send(self, status, text):
        self.send_response(status)
        self.end_headers()
        self.wfile.write(text.encode())

    def log_message(self, *args):
        pass


def content(*parts):
    return 200, {"candidates": [{"content": {"role": "model", "parts": list(parts)}}]}


class CoreTest(unittest.TestCase):
    def setUp(self):
        Fake.topics, Fake.gemini, Fake.seen = {}, [], []
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Fake)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.url = f"http://127.0.0.1:{self.server.server_port}"
        self.settings = core.Settings(tempfile.mkdtemp())
        self.calls = []

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()

    def link(self):
        return core.PhoneLink(CODE, self.url)

    def test_call_is_encrypted_and_answer_tracked(self):
        link = self.link()
        result = []
        worker = threading.Thread(target=lambda: result.append(link.call_and_track("Render bitti")))
        worker.start()
        while link.topic not in Fake.topics:
            time.sleep(0.01)
        body = Fake.topics[link.topic][0]
        self.assertNotIn("Render", body)
        payload = link.open(body)
        self.assertEqual(payload["mesaj"], "Render bitti")
        Fake.topics[link.topic + "-durum"] = ["çöp", link.seal({"tur": "durum", "id": payload["id"], "durum": "cevaplandi"})]
        worker.join(10)
        self.assertEqual(result, ["cevaplandi"])
        self.assertNotIn(link.backup_topic, Fake.topics)

    def test_phone_command_is_run_once_and_answered(self):
        link, stop = self.link(), threading.Event()
        good = {"tur": "komut", "id": "a", "ts": int(time.time()), "mesaj": "kilitle"}
        Fake.topics[link.topic + "-komut"] = ["çöp", link.seal(good), link.seal(good),
                                              link.seal({**good, "id": "b", "ts": 5}), link.seal({**good, "id": "c", "tur": "ara"})]
        ran = []
        worker = threading.Thread(target=link.listen, args=(stop, lambda kind, text: ran.append((kind, text)) or "oldu"))
        worker.start()
        while link.topic + "-cevap" not in Fake.topics:
            time.sleep(0.01)
        stop.set()
        worker.join(5)
        self.assertEqual(ran, [("komut", "kilitle")])
        self.assertEqual(link.open(Fake.topics[link.topic + "-cevap"][0]), {"tur": "cevap", "id": "a", "mesaj": "oldu"})

    def test_voice_formats(self):
        pcm = b"\x01\x00" * 50
        b64 = __import__("base64").b64encode(pcm).decode()
        Fake.gemini = [(404, {}), content({"inlineData": {"mimeType": "audio/L16;codec=pcm;rate=24000", "data": b64}})]
        wav = core.synthesize("merhaba", "k", base=self.url)
        self.assertEqual(wav[:4], b"RIFF")
        self.assertEqual(wav[-100:], pcm)
        self.assertEqual(core.find_audio({"steps": [{"type": "model_output", "content": [{"type": "audio", "data": "QQ=="}]}]}),
                         ("QQ==", ""))
        core._voice_paused_until = 0
        Fake.gemini = [(429, {})]
        with self.assertRaises(core.JarvisError):
            core.synthesize("x", "k", base=self.url)
        core._voice_paused_until = 0

    def test_app_matching(self):
        apps = {"Uninstall Spotify": "u", "Spotify": "s", "Google Chrome": "c", "Not Defteri": "n"}
        self.assertEqual(core.best_match("spotify", apps), ("Spotify", "s"))
        self.assertEqual(core.best_match("chrome", apps), ("Google Chrome", "c"))
        self.assertEqual(core.best_match("yok", apps), ("", ""))

    @unittest.skipUnless(sys.platform == "win32", "yalnızca Windows")
    def test_windows_apps_can_be_listed(self):
        self.assertTrue(core.start_apps())

    def test_backup_notice_when_phone_silent(self):
        link = self.link()
        link.RETRY_NOTICE_AFTER = 0
        self.assertEqual(link.call_and_track("gizli bilgi"), "yedek")
        self.assertNotIn("gizli", Fake.topics[link.backup_topic][0])

    def test_longest_message_fits_ntfy_limit(self):
        link = self.link()
        link.call("ğ" * 5000)
        self.assertLess(len(Fake.topics[link.topic][0]), 4096)

    def test_monitor_alerts_once_until_recovered(self):
        monitor = core.Monitor(self.settings, self.calls.append)
        state = {"battery": 10, "plugged": False, "disks": {"C:": 2.0}, "processes": {"a.exe"}, "cpu": 0, "memory": 0}
        monitor.check(state); monitor.check(state)
        self.assertEqual(len(self.calls), 2)
        monitor.check({**state, "battery": 90, "disks": {"C:": 50}})
        monitor.check(state)
        self.assertEqual(len(self.calls), 4)

    def test_program_and_reminder(self):
        self.settings["watched"] = ["blender.exe"]
        self.settings["reminders"] = [{"metin": "ilaç", "zaman": "2026-01-01T10:00:00"}]
        monitor = core.Monitor(self.settings, self.calls.append)
        state = {"battery": None, "plugged": None, "disks": {}, "processes": {"blender.exe"}, "cpu": 0, "memory": 0}
        monitor.check(state, dt.datetime(2026, 1, 1, 9))
        self.assertEqual(self.calls, [])
        monitor.check({**state, "processes": set()}, dt.datetime(2026, 1, 1, 10))
        monitor.check({**state, "processes": set()}, dt.datetime(2026, 1, 1, 11))
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(core.Settings(self.settings.path.parent)["reminders"], [])

    def test_brain_tool_loop_keeps_signature_and_falls_back(self):
        tools = core.Tools(self.settings, self.calls.append)
        brain = core.Brain("k", self.settings, tools, self.url)
        call = {"functionCall": {"name": "telefonu_ara", "args": {"mesaj": "Selam"}, "id": "1"}, "thoughtSignature": "imza"}
        Fake.gemini = [(429, {"error": {"message": "kota"}}), content(call), content({"text": "Arıyorum."})]
        self.assertEqual(brain.ask("beni ara"), "Arıyorum.")
        self.assertEqual(self.calls, ["Selam"])
        sent = Fake.seen[-1][1]["contents"]
        self.assertEqual(sent[1]["parts"][0]["thoughtSignature"], "imza")
        self.assertEqual(sent[2]["parts"][0]["functionResponse"]["id"], "1")
        self.assertIn(core.MODELS[1], Fake.seen[1][0])

    def test_bad_tool_arguments_do_not_crash(self):
        tools = core.Tools(self.settings, self.calls.append)
        for name, args in (("hatirlatici_kur", {"metin": "x", "zaman": "yarın"}), ("telefonu_ara", {}), ("run", {}), ("yok", {}), ("site_ac", {"adres": "file:///C:/x"}), ("guc", {"islem": "sil"})):
            self.assertTrue(tools.run(name, args).startswith("HATA"))


if __name__ == "__main__":
    unittest.main()
