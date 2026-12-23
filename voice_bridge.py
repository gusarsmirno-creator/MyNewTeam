#!/usr/bin/env python3
# -*- coding: utf-8 -*-
r"""
Голосовой мост между микрофоном и агентом QwenBro через MindServer.

Как работает:
  1. Удерживаешь горячую клавишу (по умолчанию V) — идёт запись с микрофона.
  2. Отпускаешь — запись распознаётся faster-whisper (CPU, int8, русский язык).
  3. Распознанный текст отправляется агенту через MindServer
     (socket.io-событие send-message, как из веб-интерфейса).
  4. Ответы агента собираются из событий bot-output и печатаются в консоль.
     Озвучка отключена по умолчанию; включить можно флагом --tts
     (edge-tts, голос ru-RU-DmitryNeural, воспроизведение через pygame).

Требования:
  - запущенный mindcraft с QwenBro (MindServer на http://localhost:8080),
    то есть сначала start_and_test.ps1, потом этот мост;
  - зависимости: pip install -r requirements_voice.txt;
  - при первом распознавании скачается модель Whisper (~460 МБ для "small").

Выбор микрофона: список входных устройств печатается при старте;
нужный индекс задаётся флагом --mic N (по умолчанию — MIC_DEVICE из файла).

Запуск: .\start_voice.ps1  или  python voice_bridge.py --help
Остановка: Ctrl+C (отсоединяется от MindServer, но НЕ выключает его).
"""

import argparse
import asyncio
import io
import queue
import re
import sys
import threading
import time


def _fail(msg):
    print(f"[Голосовой мост] Ошибка: {msg}", file=sys.stderr, flush=True)
    sys.exit(1)


# --- Зависимости: проверяются сразу с понятным сообщением об установке ---
try:
    import numpy as np
except ImportError:
    _fail("не найден numpy. Установи: pip install -r requirements_voice.txt")
try:
    import sounddevice as sd
except ImportError:
    _fail("не найден sounddevice. Установи: pip install -r requirements_voice.txt")
try:
    import keyboard
except ImportError:
    _fail("не найден keyboard. Установи: pip install -r requirements_voice.txt")
try:
    from faster_whisper import WhisperModel
except ImportError:
    _fail("не найден faster-whisper. Установи: pip install -r requirements_voice.txt")
try:
    import socketio
except ImportError:
    _fail("не найден python-socketio. Установи: pip install -r requirements_voice.txt")
try:
    import edge_tts
except ImportError:
    _fail("не найден edge-tts. Установи: pip install -r requirements_voice.txt")

SAMPLE_RATE = 16000      # Whisper ожидает монопоток 16 кГц
MIN_RECORD_SEC = 0.4     # короче — считаем случайным нажатием клавиши
MIC_DEVICE = 1           # микрофон по умолчанию; переопределяется аргументом --mic N
                         # (полный список устройств печатается при старте)


class VoiceBridge:
    def __init__(self, args):
        self.args = args
        self.stop_flag = threading.Event()
        self.busy = False                 # идёт ли обработка (распознавание/озвучка)
        self.job_queue = queue.Queue()    # записи, ожидающие обработки
        self.output_queue = queue.Queue() # события bot-output от MindServer
        self.agents_status = {}           # имя агента -> {in_game, ...} из agents-status
        self.chunks = []                  # куски записи микрофона
        self.stream = None
        self.tts_ready = False
        self.pygame = None

        self._init_microphone()
        self._init_whisper()
        self._init_socket()
        self._init_audio_playback()

    # ---------- инициализация ----------

    def _init_microphone(self):
        """Печатает список входных устройств и подсвечивает выбранный микрофон.
        Индекс берётся из --mic, если задан, иначе из константы MIC_DEVICE."""
        self.mic_device = getattr(self.args, "mic", None)
        if self.mic_device is None:
            self.mic_device = MIC_DEVICE
        try:
            devices = sd.query_devices()
            default_in = sd.default.device[0] if sd.default.device else None
        except Exception as e:
            print(f"[Голосовой мост] ВНИМАНИЕ: не удалось получить список устройств: {e}",
                  flush=True)
            devices, default_in = [], None
        print("[Голосовой мост] Доступные входные устройства:", flush=True)
        listed = False
        for i, d in enumerate(devices):
            if d.get("max_input_channels", 0) <= 0:
                continue
            listed = True
            mark = ""
            if i == self.mic_device:
                mark = "  <-- выбран"
            elif i == default_in:
                mark = "  (системный по умолчанию)"
            print(f"  #{i}: {d['name']} (входных каналов: {d['max_input_channels']}){mark}",
                  flush=True)
        if not listed:
            print("  (входных устройств не найдено)", flush=True)
        # проверяем, что выбранный индекс реально годится для записи
        try:
            dev = sd.query_devices(device=self.mic_device, kind="input")
            print(f"[Голосовой мост] Микрофон #{self.mic_device}: {dev['name']} "
                  f"(входных каналов: {dev['max_input_channels']}).", flush=True)
        except Exception as e:
            print(f"[Голосовой мост] ВНИМАНИЕ: микрофон #{self.mic_device} недоступен: {e}. "
                  f"Выбери другой индекс из списка выше через --mic N.", flush=True)

    def _init_whisper(self):
        print(f"[Голосовой мост] Загружаю модель Whisper ({self.args.model}, cpu, int8)... "
              f"при первом запуске она скачивается (~460 МБ).", flush=True)
        try:
            self.whisper = WhisperModel(self.args.model, device="cpu", compute_type="int8")
        except Exception as e:
            _fail(f"не удалось загрузить Whisper: {e}")
        print("[Голосовой мост] Whisper готов.", flush=True)

    def _init_socket(self):
        self.sio = socketio.Client(reconnection=True, logger=False, engineio_logger=False)

        @self.sio.on("bot-output")
        def on_bot_output(name, message):
            # обработчик выполняется в фоновом потоке сокета — только кладём в очередь
            self.output_queue.put((name, message, time.time()))

        @self.sio.on("agents-status")
        def on_agents_status(agents):
            try:
                self.agents_status = {a["name"]: a for a in agents}
            except Exception:
                pass

        @self.sio.on("disconnect")
        def on_disconnect(*_args):
            print("[Голосовой мост] Соединение с MindServer потеряно (пробую переподключиться)...",
                  flush=True)

        print(f"[Голосовой мост] Подключаюсь к MindServer: {self.args.server} ...", flush=True)
        while not self.stop_flag.is_set():
            try:
                self.sio.connect(self.args.server, transports=["websocket", "polling"])
                break
            except Exception as e:
                print(f"[Голосовой мост] Нет ответа ({e}). Запусти mindcraft (start_and_test.ps1). "
                      f"Повторю через 2 секунды...", flush=True)
                self.stop_flag.wait(2.0)
        if not self.sio.connected:
            _fail("не удалось подключиться к MindServer.")
        print("[Голосовой мост] Подключено к MindServer.", flush=True)
        self._check_agent_registered()

    def _check_agent_registered(self):
        # разовая проверка: знает ли MindServer агента и в игре ли он сейчас
        try:
            res = self.sio.call("get-agent-statuses", timeout=5) or []
            in_game = {r.get("name") for r in res if isinstance(r, dict)}
            if self.args.agent in in_game:
                print(f"[Голосовой мост] Агент {self.args.agent} в игре.", flush=True)
            else:
                extra = "" if self.args.agent in self.agents_status \
                    else " (возможно, MindServer его ещё не знает — проверь --agent)"
                print(f"[Голосовой мост] ВНИМАНИЕ: {self.args.agent} сейчас не в игре{extra}; "
                      f"голосовые сообщения могут не доходить.", flush=True)
        except Exception:
            pass  # не критично: мост работает и без этой проверки

    def _init_audio_playback(self):
        if not self.args.tts:
            return
        try:
            import pygame
        except ImportError:
            print("[Голосовой мост] pygame не найден — ответы только печатаются в консоль "
                  "(pip install -r requirements_voice.txt).", flush=True)
            return
        self.pygame = pygame
        try:
            pygame.mixer.pre_init(44100, -16, 2, 512)
            pygame.mixer.init()
            self.tts_ready = True
        except Exception as e:
            print(f"[Голосовой мост] Аудиовыход недоступен ({e}). "
                  f"Ответы только печатаются в консоль.", flush=True)

    # ---------- запись с микрофона ----------

    def _audio_callback(self, indata, frames, time_info, status):
        self.chunks.append(indata.copy())

    def _start_recording(self):
        self.chunks = []
        try:
            self.stream = sd.InputStream(
                samplerate=SAMPLE_RATE, channels=1, dtype="int16",
                device=self.mic_device, callback=self._audio_callback)
            self.stream.start()
            return True
        except Exception as e:
            self.stream = None
            print(f"[Голосовой мост] Ошибка микрофона: {e}", flush=True)
            return False

    def _stop_recording(self):
        if self.stream is not None:
            try:
                self.stream.stop()
                self.stream.close()
            except Exception:
                pass
            self.stream = None
        if not self.chunks:
            return np.zeros(0, dtype=np.int16)
        return np.concatenate(self.chunks, axis=0).flatten()

    def _key_down(self):
        try:
            return keyboard.is_pressed(self.args.hotkey)
        except Exception as e:
            _fail(f"ошибка библиотеки keyboard: {e}. "
                  f"Попробуй запустить от администратора или выбери другую клавишу (--hotkey).")

    def _hotkey_loop(self):
        print(f"[Голосовой мост] Держи [{self.args.hotkey.upper()}] — говори,пусти — отправлю. "
              f"Выход: Ctrl+C.", flush=True)
        while not self.stop_flag.is_set():
            if not self._key_down():
                self.stop_flag.wait(0.03)
                continue
            if self.busy:
                print("[Голосовой мост] Занят: обрабатываю предыдущую команду. "
                      "Дождись окончания.", flush=True)
                while self._key_down():
                    self.stop_flag.wait(0.05)
                continue
            print("[Голосовой мост] ● Запись... (отпусти клавишу)", flush=True)
            if not self._start_recording():
                while self._key_down():
                    self.stop_flag.wait(0.05)
                continue
            while self._key_down() and not self.stop_flag.is_set():
                self.stop_flag.wait(0.03)
            audio = self._stop_recording()
            duration = len(audio) / SAMPLE_RATE
            if duration < MIN_RECORD_SEC:
                print("[Голосовой мост] Слишком короткая запись — игнорирую.", flush=True)
                continue
            self.busy = True
            self.job_queue.put(audio)

    # ---------- обработка: распознать -> отправить -> дождаться -> озвучить ----------

    def _worker_loop(self):
        while not self.stop_flag.is_set():
            try:
                audio = self.job_queue.get(timeout=0.2)
            except queue.Empty:
                continue
            try:
                self._process_recording(audio)
            except Exception as e:
                print(f"[Голосовой мост] Ошибка при обработке: {e}", flush=True)
            finally:
                self.busy = False

    def _process_recording(self, audio):
        text = self._transcribe(audio)
        if not text:
            print("[Голосовой мост] Ничего не распознано (тишина или невнятная речь).", flush=True)
            return
        print(f"[Голосовой мост] >> {text}", flush=True)

        # вычищаем старые события, чтобы не собрать в ответ болтовню до нашей команды
        self._drain_outputs()

        status = self.agents_status.get(self.args.agent)
        if status is not None and not status.get("in_game"):
            print(f"[Голосовой мост] ВНИМАНИЕ: {self.args.agent} сейчас не в игре.", flush=True)

        # ВАЖНО: python-socketio передаёт несколько аргументов события только
        # через кортеж во втором параметре (data); иначе dict попала бы в namespace
        self.sio.emit("send-message",
                      (self.args.agent,
                       {"from": self.args.from_name, "message": text}))
        print("[Голосовой мост] Отправлено. Жду ответ...", flush=True)

        answer = self._collect_response()
        if not answer:
            print("[Голосовой мост] Ответа не пришлось дождаться.", flush=True)
            return
        print(f"[Голосовой мост] << {answer}", flush=True)
        self._speak(answer)

    def _transcribe(self, audio):
        if len(audio) == 0:
            return ""
        audio_f32 = audio.astype(np.float32) / 32768.0
        segments, _info = self.whisper.transcribe(
            audio_f32, language="ru", beam_size=5,
            condition_on_previous_text=False)
        parts = []
        for seg in segments:
            # отсев "галлюцинаций" Whisper на тишине и шуме
            if seg.no_speech_prob < 0.65 and seg.avg_logprob > -1.2:
                parts.append(seg.text.strip())
        return " ".join(p for p in parts if p).strip()

    def _drain_outputs(self):
        while True:
            try:
                self.output_queue.get_nowait()
            except queue.Empty:
                return

    def _collect_response(self):
        """Собирает bot-output агента: ждёт первое сообщение, потом тишину duration
        response_gap секунд. Бот может отвечать несколькими сообщениями подряд."""
        texts = []
        started = time.time()
        first_deadline = started + self.args.response_timeout
        hard_deadline = started + self.args.response_timeout * 2
        gap_deadline = None
        while not self.stop_flag.is_set():
            now = time.time()
            if now > hard_deadline:
                break
            wait = (gap_deadline - now) if gap_deadline is not None \
                else (first_deadline - now)
            if wait <= 0:
                break
            try:
                name, message, t = self.output_queue.get(timeout=min(wait, 0.5))
            except queue.Empty:
                continue
            if name != self.args.agent:
                continue
            message = str(message).strip()
            if message:
                texts.append(message)
                gap_deadline = t + self.args.response_gap
        return " ".join(texts)

    def _speak(self, text):
        if not self.tts_ready:
            return
        # убираем разметку и синтаксис команд, чтобы не озвучивать звёздочки
        clean = re.sub(r"[*_`~#>|]", "", text)
        clean = re.sub(r"\s+", " ", clean).strip()
        if not clean:
            return
        try:
            mp3 = asyncio.run(self._synthesize(clean))
        except Exception as e:
            print(f"[Голосовой мост] Ошибка синтеза речи: {e}. "
                  f"Переключаюсь на офлайн-голос Windows...", flush=True)
            self._speak_offline(clean)
            return
        if not mp3:
            return
        try:
            sound = self.pygame.mixer.Sound(file=io.BytesIO(mp3))
            channel = sound.play()
            while channel.get_busy() and not self.stop_flag.is_set():
                time.sleep(0.05)
        except Exception as e:
            print(f"[Голосовой мост] Ошибка воспроизведения: {e}", flush=True)

    async def _synthesize(self, text):
        """edge-tts с повторами: сервер иногда отвечает close code 1006
        (рейт-лимит или временный сбой) — пробуем до 3 раз с паузами."""
        last_err = None
        for attempt in range(3):
            try:
                communicate = edge_tts.Communicate(text, self.args.voice)
                data = []
                async for chunk in communicate.stream():
                    if chunk["type"] == "audio":
                        data.append(chunk["data"])
                if data:
                    return b"".join(data)
                last_err = RuntimeError("сервер вернул пустое аудио")
            except Exception as e:
                last_err = e
            if attempt < 2 and not self.stop_flag.is_set():
                time.sleep(1.5 * (attempt + 1))
        raise last_err or RuntimeError("аудио не получено")

    def _speak_offline(self, text):
        """Запасной вариант без интернета: системный голос Windows (SAPI)."""
        try:
            import pyttsx3
        except ImportError:
            print("[Голосовой мост] Офлайн-голос недоступен (pip install pyttsx3), "
                  "ответ только в консоли.", flush=True)
            return
        try:
            engine = getattr(self, "_sapi_engine", None)
            if engine is None:
                engine = pyttsx3.init()
                # выбираем русский голос, если есть
                try:
                    for v in engine.getProperty("voices"):
                        langs = [str(x).lower() for x in (v.languages or [])]
                        if any("russian" in x or "ru-ru" in x or x == "ru" for x in langs) \
                                or "russian" in v.name.lower():
                            engine.setProperty("voice", v.id)
                            break
                except Exception:
                    pass
                self._sapi_engine = engine
            engine.say(text)
            engine.runAndWait()
        except Exception as e:
            print(f"[Голосовой мост] Офлайн-синтез тоже не удался: {e}", flush=True)

    # ---------- главный цикл ----------

    def run(self):
        worker = threading.Thread(target=self._worker_loop, daemon=True)
        worker.start()
        try:
            self._hotkey_loop()
        except KeyboardInterrupt:
            pass
        finally:
            self.stop_flag.set()
            try:
                if self.stream is not None:
                    self.stream.close()
            except Exception:
                pass
            try:
                # только отключаемся; событие 'shutdown' НЕ отправляем —
                # оно выключило бы MindServer и всего бота
                if self.sio.connected:
                    self.sio.disconnect()
            except Exception:
                pass
            try:
                if self.pygame is not None and self.tts_ready:
                    self.pygame.mixer.quit()
            except Exception:
                pass
            print("[Голосовой мост] Завершение.", flush=True)


def parse_args():
    p = argparse.ArgumentParser(
        description="Голосовой мост: микрофон -> MindServer -> QwenBro -> озвучка",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter)
    p.add_argument("--server", default="http://localhost:8080",
                   help="адрес MindServer")
    p.add_argument("--agent", default="QwenBro",
                   help="имя агента, которому говорим")
    p.add_argument("--from-name", dest="from_name", default="Голос",
                   help="имя отправителя, под которым бот увидит сообщение")
    p.add_argument("--hotkey", default="v",
                   help="клавиша удержания (record-to-talk)")
    p.add_argument("--mic", type=int, default=None,
                   help="индекс входного устройства (микрофона) из списка при старте; "
                        "по умолчанию — MIC_DEVICE из файла")
    p.add_argument("--model", default="small",
                   help="модель faster-whisper (tiny/base/small/medium/large-v3)")
    p.add_argument("--voice", default="ru-RU-DmitryNeural",
                   help="голос edge-tts для озвучки ответов")
    p.add_argument("--response-timeout", dest="response_timeout", type=float, default=40,
                   help="секунд ожидания ПЕРВОГО сообщения агента")
    p.add_argument("--response-gap", dest="response_gap", type=float, default=6,
                   help="секунд тишины после сообщений — ответ считается законченным")
    p.add_argument("--tts", dest="tts", action="store_true",
                   help="включить озвучку ответов (по умолчанию — только текст)")
    return p.parse_args()


if __name__ == "__main__":
    VoiceBridge(parse_args()).run()