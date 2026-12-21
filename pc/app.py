"""Jarvis PC arayüzü.  Başka programlardan aramak için:  Jarvis.exe --ara "Render bitti" """
import io
import queue
import socket
import sys
import threading
import wave

import core

ACCENT, BG, CARD, MUTED = "#FF9E42", "#0D0F17", "#181B26", "#9AA0B2"
SINGLE_INSTANCE_PORT = 48217
RUN_KEY = r"Software\Microsoft\Windows\CurrentVersion\Run"


# ---------------------------------------------------------------- ses

def record(stop, seconds=20, rate=16000):
    """Konuşma bitene kadar kaydeder; konuşma yoksa None döner."""
    import numpy as np
    import sounddevice as sd
    chunks, spoke, silent, noise = [], False, 0.0, None
    block = rate // 10
    with sd.InputStream(samplerate=rate, channels=1, dtype="int16", blocksize=block) as stream:
        for i in range(seconds * 10):
            if stop.is_set():
                break
            data, _ = stream.read(block)
            chunks.append(data.copy())
            loudness = float(np.sqrt(np.mean(data.astype("float32") ** 2)))
            if i < 3:
                noise = loudness if noise is None else min(noise, loudness)
                continue
            if loudness > max(250, (noise or 0) * 2.5):
                spoke, silent = True, 0.0
            else:
                silent += 0.1
            if silent > (1.4 if spoke else 6):
                break
    if not spoke:
        return None
    buffer = io.BytesIO()
    with wave.open(buffer, "wb") as out:
        out.setnchannels(1)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(np.concatenate(chunks).tobytes())
    return buffer.getvalue()


class Speaker:
    """Windows'un kendi sesleri. Türkçe ses yüklüyse onu seçer."""

    def __init__(self):
        self.jobs = queue.Queue()
        threading.Thread(target=self._loop, daemon=True).start()

    def say(self, text):
        self.jobs.put(text)

    def stop(self):
        self.jobs.put(None)

    def _loop(self):
        try:
            import pythoncom
            import win32com.client
            pythoncom.CoInitialize()
            voice = win32com.client.Dispatch("SAPI.SpVoice")
            for root in (r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech_OneCore\Voices",
                         r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech\Voices"):
                category = win32com.client.Dispatch("SAPI.SpObjectTokenCategory")
                category.SetId(root, False)
                turkish = category.EnumerateTokens("Language=41F")
                if turkish.Count:
                    voice.Voice = turkish.Item(0)
                    break
        except Exception as error:
            print("ses kullanılamıyor:", error)
            voice = None
        while True:
            text = self.jobs.get()
            if voice:
                try:
                    voice.Speak(text or "", 1 | 2 | 16)  # eşzamansız, öncekini kes, düz metin
                except Exception as error:
                    print("ses hatası:", error)


# ---------------------------------------------------------------- pencere

def build_window():
    import customtkinter as ctk

    class App(ctk.CTk):
        def __init__(self):
            super().__init__(fg_color=BG)
            self.title("Jarvis")
            self.geometry("760x640")
            self.minsize(620, 540)
            self.settings, self.secrets = core.Settings(), core.Secrets()
            self.events = queue.Queue()
            self.stop_all, self.stop_recording = threading.Event(), threading.Event()
            self.busy = self.recording = False
            self.tray = None
            self.speaker = Speaker()
            self.link = core.PhoneLink(self.secrets.pairing_code(), on_status=self.post_status)
            self.brain = core.Brain(self.secrets.get("gemini"), self.settings, core.Tools(self.settings, self.call_phone))
            self.remote_brain = core.Brain(self.brain.api_key, self.settings, self.brain.tools,
                                           note="Kullanıcı şu an telefonundan konuşuyor; telefonu arama. ")
            self._layout(ctk)
            self.start_listening()
            self.protocol("WM_DELETE_WINDOW", self.hide)
            threading.Thread(target=core.Monitor(self.settings, self.alert).run, args=(self.stop_all,), daemon=True).start()
            self.after(100, self._drain)
            if not self.brain.api_key:
                self.tabs.set("Ayarlar")

        # -- iş parçacıklarından arayüze
        def on_ui(self, function, *args):
            self.events.put((function, args))

        def _drain(self):
            while True:
                try:
                    function, args = self.events.get_nowait()
                except queue.Empty:
                    break
                function(*args)
            self.after(100, self._drain)

        def post_status(self, text):
            self.on_ui(lambda: self.phone_status.configure(text=text))

        # -- telefondan gelen istekler
        def start_listening(self):
            self.stop_link = threading.Event()
            threading.Thread(target=self.link.listen, args=(self.stop_link, self.from_phone, self.link_state), daemon=True).start()

        def link_state(self, connected):
            self.on_ui(lambda: self.link_note.configure(
                text="Telefondan gelecek istekler dinleniyor." if connected else "Sunucuya bağlanılıyor…"))

        def from_phone(self, kind, text):
            if kind == "yokla":
                self.post_status("iPhone bağlandı. Deneme araması yapabilirsin.")
                return "hazır"
            if not self.settings["remote"]:
                raise core.JarvisError("Telefondan komut alma bilgisayardaki Jarvis ayarlarında kapalı.")
            self.on_ui(self.add_message, "Telefondan", text)
            reply = self.remote_brain.ask(text)
            self.on_ui(self.add_message, "Jarvis", reply)
            self.on_ui(self.refresh_lists)
            return reply

        # -- telefon
        def call_phone(self, message):
            threading.Thread(target=self.link.call_and_track, args=(message,), daemon=True).start()

        def alert(self, message):
            self.on_ui(self.add_message, "Uyarı", message)
            self.on_ui(self.refresh_lists)
            self.call_phone(message)

        # -- düzen
        def _layout(self, ctk):
            self.tabs = ctk.CTkTabview(self, fg_color=BG, segmented_button_selected_color=ACCENT, text_color="white",
                                       segmented_button_selected_hover_color=ACCENT)
            self.tabs.pack(fill="both", expand=True, padx=14, pady=(6, 14))
            chat, phone, alerts, options = (self.tabs.add(n) for n in ("Sohbet", "Telefon", "Uyarılar", "Ayarlar"))
            button = dict(fg_color=ACCENT, hover_color="#E58A30", text_color="#1A1206")
            plain = dict(fg_color=CARD, hover_color="#262B3B", text_color="white")

            # Sohbet
            self.log = ctk.CTkTextbox(chat, fg_color=CARD, wrap="word", font=("Segoe UI", 15), spacing3=6)
            self.log.pack(fill="both", expand=True, pady=(4, 10))
            self.log.tag_config("Jarvis", foreground=ACCENT)
            self.log.tag_config("Sen", foreground="#7FD8B0")
            self.log.tag_config("Telefondan", foreground="#8FB8FF")
            self.log.tag_config("Uyarı", foreground="#FF7A7A")
            self.log.configure(state="disabled")
            self.note = ctk.CTkLabel(chat, text="Hazır", text_color=MUTED)
            self.note.pack()
            row = ctk.CTkFrame(chat, fg_color="transparent")
            row.pack(fill="x", pady=(4, 0))
            self.entry = ctk.CTkEntry(row, height=42, placeholder_text="Yaz ya da Konuş'a bas", fg_color=CARD, border_width=0)
            self.entry.pack(side="left", fill="x", expand=True)
            self.entry.bind("<Return>", lambda event: self.submit())
            ctk.CTkButton(row, text="Gönder", width=90, height=42, command=self.submit, **plain).pack(side="left", padx=8)
            self.mic = ctk.CTkButton(row, text="Konuş", width=90, height=42, command=self.toggle_mic, **button)
            self.mic.pack(side="left")

            # Telefon
            ctk.CTkLabel(phone, text="iPhone'u bağla", font=("Segoe UI", 20, "bold")).pack(pady=(8, 2))
            ctk.CTkLabel(phone, text="Önce Jarvis'i telefona yükle. Sonra iPhone kamerasıyla karekodu okut ve Bağlan'a dokun.",
                         text_color=MUTED, wraplength=600).pack()
            self.qr = ctk.CTkLabel(phone, text="")
            self.qr.pack(pady=10)
            self.phone_status = ctk.CTkLabel(phone, text="Henüz arama yapılmadı.", wraplength=600)
            self.phone_status.pack()
            self.link_note = ctk.CTkLabel(phone, text="Sunucuya bağlanılıyor…", text_color=MUTED)
            self.link_note.pack(pady=(0, 8))
            row = ctk.CTkFrame(phone, fg_color="transparent")
            row.pack()
            ctk.CTkButton(row, text="Deneme araması yap", command=lambda: self.call_phone("Bu bir deneme araması. Her şey yolunda."),
                          **button).pack(side="left", padx=4)
            ctk.CTkButton(row, text="Kodu kopyala", command=self.copy_code, **plain).pack(side="left", padx=4)
            ctk.CTkButton(row, text="Kodu yenile", command=self.renew_code, **plain).pack(side="left", padx=4)
            ctk.CTkLabel(phone, text="Yedek bildirim için App Store'dan ntfy uygulamasını kur ve şu kanala abone ol:",
                         text_color=MUTED, wraplength=600).pack(pady=(16, 2))
            self.backup = ctk.CTkEntry(phone, width=340, justify="center", fg_color=CARD, border_width=0)
            self.backup.pack()
            self.show_pairing()

            # Uyarılar
            ctk.CTkLabel(alerts, text="Şunlar olunca telefonumu ara", font=("Segoe UI", 20, "bold")).pack(anchor="w", pady=(8, 8))
            for flag, limit, label in (("battery_on", "battery_limit", "Pil şu yüzdeye düşünce:"),
                                       ("disk_on", "disk_limit_gb", "Diskte şu kadar GB'tan az yer kalınca:")):
                row = ctk.CTkFrame(alerts, fg_color="transparent")
                row.pack(fill="x", pady=4)
                switch = ctk.CTkSwitch(row, text=label, progress_color=ACCENT)
                switch.configure(command=lambda s=switch, f=flag: self.settings.__setitem__(f, bool(s.get())))
                if self.settings[flag]:
                    switch.select()
                switch.pack(side="left")
                box = ctk.CTkEntry(row, width=60, justify="center")
                box.insert(0, str(self.settings[limit]))
                box.bind("<KeyRelease>", lambda event, b=box, k=limit: self.save_limit(b, k))
                box.pack(side="left", padx=8)
            row = ctk.CTkFrame(alerts, fg_color="transparent")
            row.pack(fill="x", pady=(14, 4))
            self.program = ctk.CTkEntry(row, placeholder_text="Program adı, örn. blender.exe", width=280)
            self.program.pack(side="left")
            ctk.CTkButton(row, text="Kapanınca ara", command=self.watch_program, **plain).pack(side="left", padx=8)
            self.alert_note = ctk.CTkLabel(alerts, text="", text_color=MUTED)
            self.alert_note.pack(anchor="w")
            self.lists = ctk.CTkScrollableFrame(alerts, fg_color=CARD)
            self.lists.pack(fill="both", expand=True, pady=8)
            self.refresh_lists()

            # Ayarlar
            ctk.CTkLabel(options, text="Gemini anahtarı (aistudio.google.com/apikey)").pack(anchor="w", pady=(10, 2))
            self.key = ctk.CTkEntry(options, show="•", width=420, placeholder_text="Kayıtlı" if self.brain.api_key else "Anahtarı yapıştır")
            self.key.pack(anchor="w")
            ctk.CTkLabel(options, text="Ücretsiz katmanda Google, gönderilen içeriği ürünlerini geliştirmek için kullanabilir.",
                         text_color=MUTED).pack(anchor="w")
            ctk.CTkLabel(options, text="Adın").pack(anchor="w", pady=(10, 2))
            self.name = ctk.CTkEntry(options, width=420)
            self.name.insert(0, self.settings["ad"])
            self.name.pack(anchor="w")
            self.speak = ctk.CTkSwitch(options, text="Yanıtları sesli oku", progress_color=ACCENT)
            if self.settings["speak"]:
                self.speak.select()
            self.speak.pack(anchor="w", pady=(14, 6))
            self.remote = ctk.CTkSwitch(options, text="Telefondan gelen komutları uygula", progress_color=ACCENT)
            if self.settings["remote"]:
                self.remote.select()
            self.remote.pack(anchor="w", pady=6)
            self.startup = ctk.CTkSwitch(options, text="Windows açılınca başlat", progress_color=ACCENT)
            if startup_enabled():
                self.startup.select()
            self.startup.pack(anchor="w", pady=6)
            row = ctk.CTkFrame(options, fg_color="transparent")
            row.pack(anchor="w", pady=14)
            ctk.CTkButton(row, text="Kaydet", command=self.save_options, **button).pack(side="left")
            ctk.CTkButton(row, text="Jarvis'i tamamen kapat", command=self.quit_all, **plain).pack(side="left", padx=8)
            self.saved = ctk.CTkLabel(options, text="", text_color=MUTED)
            self.saved.pack(anchor="w")

        # -- sohbet
        def add_message(self, who, text):
            self.log.configure(state="normal")
            self.log.insert("end", who + "\n", who)
            self.log.insert("end", text + "\n\n")
            self.log.configure(state="disabled")
            self.log.see("end")

        def submit(self):
            text = self.entry.get().strip()
            if not text or self.busy:
                return
            self.entry.delete(0, "end")
            self.start(lambda: text, spoken=False)

        def toggle_mic(self):
            if self.recording:
                self.stop_recording.set()
            elif not self.busy:
                self.speaker.stop()
                self.stop_recording.clear()
                self.recording = True
                self.mic.configure(text="Bitir")
                self.note.configure(text="Dinliyorum…")
                self.start(self.listen, spoken=True)

        def listen(self):
            try:
                audio = record(self.stop_recording)
            except Exception:
                raise core.JarvisError("Mikrofon açılamadı. Windows mikrofon iznini kontrol et.") from None
            finally:
                self.on_ui(self.recording_ended)
            return self.brain.transcribe(audio) if audio else ""

        def recording_ended(self):
            self.recording = False
            self.mic.configure(text="Konuş")
            self.note.configure(text="Düşünüyorum…")

        def start(self, get_text, spoken):
            self.busy = True
            if not spoken:
                self.note.configure(text="Düşünüyorum…")

            def work():
                try:
                    text = get_text()
                    if text:
                        self.on_ui(self.add_message, "Sen", text)
                        reply = self.brain.ask(text)
                        self.on_ui(self.add_message, "Jarvis", reply)
                        self.on_ui(self.refresh_lists)
                        if self.settings["speak"]:
                            self.speaker.say(reply)
                    else:
                        self.on_ui(self.add_message, "Jarvis", "Seni duyamadım.")
                except core.JarvisError as error:
                    self.on_ui(self.add_message, "Uyarı", str(error))
                except Exception as error:
                    self.on_ui(self.add_message, "Uyarı", f"Beklenmeyen hata: {error}")
                finally:
                    self.on_ui(self.finish)
            threading.Thread(target=work, daemon=True).start()

        def finish(self):
            self.busy = False
            self.note.configure(text="Hazır")

        # -- telefon sayfası
        def show_pairing(self):
            import qrcode
            code = qrcode.make("jarvis://esles?kod=" + self.secrets.pairing_code(), box_size=6, border=2).get_image().convert("RGB")
            self.qr.configure(image=ctk.CTkImage(code, size=(230, 230)))
            self.backup.configure(state="normal")
            self.backup.delete(0, "end")
            self.backup.insert(0, self.link.backup_topic)
            self.backup.configure(state="readonly")

        def copy_code(self):
            self.clipboard_clear()
            self.clipboard_append(self.secrets.pairing_code())
            self.phone_status.configure(text="Kod kopyalandı. Kimseyle paylaşma.")

        def renew_code(self):
            self.stop_link.set()
            self.link = core.PhoneLink(self.secrets.pairing_code(renew=True), on_status=self.post_status)
            self.start_listening()
            self.show_pairing()
            self.phone_status.configure(text="Kod yenilendi; telefonla yeniden okut.")

        # -- uyarılar sayfası
        def save_limit(self, box, key):
            if box.get().isdigit():
                self.settings[key] = int(box.get())

        def watch_program(self):
            if self.program.get().strip():
                self.alert_note.configure(text=self.brain.tools.run("program_izle", {"ad": self.program.get()}))
                self.refresh_lists()

        def refresh_lists(self):
            for child in self.lists.winfo_children():
                child.destroy()
            rows = [("watched", p, f"{p} kapanınca") for p in self.settings["watched"]]
            rows += [("reminders", r, f"{r['zaman'][:16].replace('T', ' ')}  {r['metin']}") for r in self.settings["reminders"]]
            if not rows:
                ctk.CTkLabel(self.lists, text="Henüz bir şey yok. Sohbette \"19.00'da ilacımı almam için beni ara\" de.",
                             text_color=MUTED, wraplength=560).pack(pady=20)
            for key, item, text in rows:
                row = ctk.CTkFrame(self.lists, fg_color="transparent")
                row.pack(fill="x", pady=2)
                ctk.CTkLabel(row, text=text, wraplength=460, justify="left").pack(side="left")
                ctk.CTkButton(row, text="Sil", width=50, fg_color="#2A2F40", hover_color="#3A4056",
                              command=lambda k=key, i=item: self.remove(k, i)).pack(side="right")

        def remove(self, key, item):
            with self.settings.lock:
                self.settings[key] = [x for x in self.settings[key] if x != item]
            self.refresh_lists()

        # -- ayarlar sayfası
        def save_options(self):
            try:
                if self.key.get().strip():
                    self.secrets.set("gemini", self.key.get().strip())
                    self.brain.api_key = self.remote_brain.api_key = self.key.get().strip()
                    self.key.delete(0, "end")
                self.settings["ad"] = self.name.get().strip()
                self.settings["remote"] = bool(self.remote.get())
                self.settings["speak"] = bool(self.speak.get())
                set_startup(bool(self.startup.get()))
                self.saved.configure(text="Kaydedildi.")
            except Exception as error:
                self.saved.configure(text=f"Kaydedilemedi: {error}")

        # -- pencere ve tepsi
        def show(self):
            self.deiconify()
            self.lift()
            self.focus_force()

        def hide(self):
            """Pencere kapanınca Jarvis saatin yanında çalışmayı sürdürür."""
            try:
                if not self.tray:
                    import pystray
                    from PIL import Image, ImageDraw
                    icon = Image.new("RGBA", (64, 64))
                    draw = ImageDraw.Draw(icon)
                    draw.ellipse((4, 4, 60, 60), outline=ACCENT, width=7)
                    draw.ellipse((22, 22, 42, 42), fill=ACCENT)
                    self.tray = pystray.Icon("Jarvis", icon, "Jarvis", pystray.Menu(
                        pystray.MenuItem("Aç", lambda: self.on_ui(self.show), default=True),
                        pystray.MenuItem("Tamamen kapat", lambda: self.on_ui(self.quit_all))))
                    self.tray.run_detached()
                self.withdraw()
            except Exception:
                self.iconify()

        def quit_all(self):
            self.stop_all.set()
            self.stop_link.set()
            if self.tray:
                self.tray.stop()
            self.destroy()

    ctk.set_appearance_mode("dark")
    return App()


# ---------------------------------------------------------------- Windows ile açılma

def startup_enabled():
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY) as key:
            winreg.QueryValueEx(key, "Jarvis")
        return True
    except (ImportError, OSError):
        return False


def set_startup(on):
    if on == startup_enabled():
        return
    if not getattr(sys, "frozen", False):
        raise core.JarvisError("bu seçenek yalnızca Jarvis.exe sürümünde çalışır")
    import winreg
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER, RUN_KEY, 0, winreg.KEY_SET_VALUE) as key:
        if on:
            winreg.SetValueEx(key, "Jarvis", 0, winreg.REG_SZ, f'"{sys.executable}" --gizli')
        else:
            winreg.DeleteValue(key, "Jarvis")


def serve_instance(app, listener):
    """İkinci kez açılınca yeni pencere yerine çalışan Jarvis öne gelir."""
    while True:
        connection, _ = listener.accept()
        connection.close()
        app.on_ui(app.show)


def main():
    if "--ara" in sys.argv:
        message = " ".join(sys.argv[sys.argv.index("--ara") + 1:]).strip() or "Bilgisayarında önemli bir şey oldu."
        result = core.PhoneLink(core.Secrets().pairing_code()).call_and_track(message)
        sys.exit(1 if result == "hata" else 0)
    listener = socket.socket()
    try:
        listener.bind(("127.0.0.1", SINGLE_INSTANCE_PORT))
        listener.listen()
    except OSError:
        with socket.socket() as other:
            other.settimeout(2)
            other.connect_ex(("127.0.0.1", SINGLE_INSTANCE_PORT))
        return
    app = build_window()
    threading.Thread(target=serve_instance, args=(app, listener), daemon=True).start()
    if "--sinama" in sys.argv:  # derleme sunucusunda: pencere açılıyor mu, görüntüsünü al ve çık
        def shoot():
            from PIL import ImageGrab
            ImageGrab.grab().save("sinama.png")
            app.quit_all()
        app.tabs.set("Telefon")
        app.after(3000, shoot)
    if "--gizli" in sys.argv:
        app.after(300, app.hide)
    app.mainloop()


if __name__ == "__main__":
    main()
