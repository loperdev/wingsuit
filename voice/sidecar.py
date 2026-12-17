"""Wingsuit's voice sidecar: ears, mouth, turn-taking and the Claude loop, built on Pipecat.

The Wingsuit Mac app keeps the microphone and speaker (with Apple's echo cancellation) and every
tool. It connects here over a loopback WebSocket:

  binary frames  →  16-bit mono PCM from the mic (rate announced in {"type":"audio_rate"})
  text frames    →  JSON messages from the app (tool results, context, hotkey events)
  ←  binary      24 kHz 16-bit mono PCM to play
  ←  text        JSON events: transcript, bot, state, tool_call, interrupt, idle, context?

Config (system prompt, tools, model, voice) comes from a JSON file written by the app.
"""

import argparse
import asyncio
import json
import math
import os
import re
import sys
import time

from loguru import logger

import follow
import patches

patches.apply()

from pipecat.adapters.llm.schemas.function_schema import FunctionSchema
from pipecat.adapters.llm.schemas.tools_schema import ToolsSchema
from pipecat.audio.vad.silero import SileroVADAnalyzer
from pipecat.audio.vad.vad_analyzer import VADParams
from pipecat.frames.frames import (
    FunctionCallResultProperties,
    BotStartedSpeakingFrame,
    BotStoppedSpeakingFrame,
    Frame,
    FunctionCallsStartedFrame,
    InputAudioRawFrame,
    InputTransportMessageFrame,
    InterimTranscriptionFrame,
    InterruptionFrame,
    InterruptionWorkerFrame,
    LLMFullResponseEndFrame,
    LLMFullResponseStartFrame,
    LLMMessagesAppendFrame,
    LLMTextFrame,
    MetricsFrame,
    OutputAudioRawFrame,
    OutputTransportMessageFrame,
    OutputTransportMessageUrgentFrame,
    TranscriptionFrame,
    TTSSpeakFrame,
    TTSTextFrame,
    UserIdleTimeoutUpdateFrame,
    UserStartedSpeakingFrame,
    VADUserStartedSpeakingFrame,
)
from pipecat.metrics.metrics import LLMUsageMetricsData, TTSUsageMetricsData
from pipecat.pipeline.pipeline import Pipeline
from pipecat.pipeline.worker import PipelineParams, PipelineWorker
from pipecat.workers.runner import WorkerRunner
from pipecat.processors.aggregators.llm_context import LLMContext
from pipecat.processors.aggregators.llm_response_universal import (
    LLMContextAggregatorPair,
    LLMUserAggregatorParams,
)
from pipecat.processors.frame_processor import FrameDirection, FrameProcessor
from pipecat.serializers.base_serializer import FrameSerializer
from pipecat.services.anthropic.llm import AnthropicLLMService
from pipecat.services.elevenlabs.stt import CommitStrategy, ElevenLabsRealtimeSTTService
from pipecat.services.elevenlabs.tts import ElevenLabsTTSService
from pipecat.services.llm_service import FunctionCallParams
from pipecat.transcriptions.language import Language
from pipecat.turns.empty_user_turn import EmptyUserTurnConfig
from pipecat.turns.user_start import BaseUserTurnStartStrategy, TranscriptionUserTurnStartStrategy
from pipecat.turns.user_turn_strategies import UserTurnStrategies
from pipecat.transports.websocket.server import (
    SingleClientWebsocketServerParams,
    SingleClientWebsocketServerTransport,
)

OUT_RATE = 24000


class MacSerializer(FrameSerializer):
    """Binary = PCM audio, text = JSON. Nothing else to parse on the Swift side."""

    def __init__(self):
        super().__init__()
        self.in_rate = 16000

    async def serialize(self, frame: Frame) -> str | bytes | None:
        if isinstance(frame, OutputAudioRawFrame):
            return frame.audio
        if isinstance(frame, InterruptionFrame):
            return json.dumps({"type": "interrupt"})
        if isinstance(frame, (OutputTransportMessageFrame, OutputTransportMessageUrgentFrame)):
            return json.dumps(frame.message)
        return None

    async def deserialize(self, data: str | bytes) -> Frame | None:
        if isinstance(data, (bytes, bytearray)):
            return InputAudioRawFrame(audio=bytes(data), sample_rate=self.in_rate, num_channels=1)
        try:
            msg = json.loads(data)
        except (ValueError, TypeError):
            return None
        if msg.get("type") == "audio_rate":
            self.in_rate = int(msg.get("rate", 16000))
            logger.info(f"mic audio at {self.in_rate} Hz")
            return None
        return InputTransportMessageFrame(message=msg)


FILLER = {
    "i", "a", "an", "the", "to", "of", "and", "or", "but", "so", "in", "on", "at", "it", "is", "are", "was",
    "be", "do", "did", "you", "your", "me", "my", "we", "he", "she", "they", "that", "this", "what", "can",
    "could", "would", "will", "just", "tell", "um", "uh", "yeah", "yes", "no", "ok", "okay", "like", "for",
    "with", "not", "have", "has", "if", "then", "there", "here", "now", "something", "anything", "its", "it's",
}


# Sounds people make while listening; they don't stop a job that's under way.
MURMURS = {"wilco", "mm", "mmm", "hm", "hmm", "mhm", "uh", "huh", "um", "ah", "oh", "okay", "ok", "yeah", "yes", "right", "cool", "nice", "good", "great", "thanks", "easy"}


INTERRUPT_WORDS = {"stop", "wait", "cancel", "no", "yes", "hold", "pause", "enough", "quiet", "never", "mind"}


def words(s: str) -> list[str]:
    return re.findall(r"[a-z0-9']+", s.lower())


class HoldLeadIn(FrameProcessor):
    """Between Claude and text-to-speech: a reply is only spoken once it's known not to be a lead-in
    to a tool call ("Let me check that…"). Text that precedes a tool call is dropped; the outcome
    Claude reports after the tool is what gets said."""

    def __init__(self, link: "Link"):
        super().__init__()
        self._link = link
        link.mouthpiece = self
        self._held: list[Frame] = []
        self._tool = False

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, LLMFullResponseStartFrame):
            self._held = []
            self._tool = False
        elif isinstance(frame, LLMTextFrame):
            self._held.append(frame)
            return
        elif isinstance(frame, FunctionCallsStartedFrame):
            self._tool = True
        elif isinstance(frame, LLMFullResponseEndFrame):
            held, self._held = self._held, []
            if self._tool:
                if held:
                    logger.debug(f"lead-in dropped: {''.join(f.text for f in held)[:80]}")
            elif held:
                # Everything before a line of --- is spoken; the rest is shown, not read out.
                text = "".join(f.text for f in held)
                again = follow.unfinished(text.partition("\n---")[0], self._link.turn_tools, self._link.sent_back, self._link.turn_text)
                if again and self._link.ears is not None:
                    kind, note = again
                    self._link.sent_back.add(kind)
                    logger.info(f"sent back ({kind}): {text[:120]}")
                    await self.push_frame(frame, direction)
                    await self._link.ears.push_frame(
                        LLMMessagesAppendFrame(messages=[{"role": "user", "content": f"(A note from the Mac app, not the user: {note})"}], run_llm=True), FrameDirection.DOWNSTREAM
                    )
                    return
                spoken, sep, detail = text.partition("\n---")
                if sep:
                    await self._link.send({"type": "detail", "text": detail.strip("-\n ")})
                out = LLMTextFrame(text=spoken.rstrip())
                out.skip_tts = self._link.mute or None
                await self.push_frame(out, direction)
                if self._link.mute and spoken.strip():
                    await self._link.send({"type": "bot", "text": spoken.strip()})
                    await self._link.hushed(30.0 if spoken.rstrip().endswith("?") else 12.0)
                await self._link.turn_done(spoken.strip())
        elif isinstance(frame, InterruptionFrame):
            self._held = []
        await self.push_frame(frame, direction)


class Voice:
    """Whose voice is this? A speaker embedding of the user, learnt from the first thing they say
    after pressing the hotkey, kept on disk; turns that don't match it are someone else's."""

    THRESHOLD = 0.42
    MIN_SAMPLES = 3
    ENOUGH = 4 * 16000 * 2  # bytes: four seconds

    def __init__(self, model_path: str, profile_path: str, enabled: bool):
        self.enabled = enabled
        self.extractor = None
        self.profile_path = profile_path
        self.embedding = None
        self.samples = 0
        if not enabled:
            return
        try:
            import sherpa_onnx  # noqa: F401

            cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=model_path, num_threads=1)
            if cfg.validate():
                self.extractor = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
        except Exception as e:  # the feature degrades to "everyone is the user"
            logger.warning(f"speaker model unavailable: {e}")
        try:
            with open(profile_path) as f:
                p = json.load(f)
            self.embedding = p.get("embedding")
            self.samples = int(p.get("samples", 0))
            logger.info(f"voice profile: {self.samples} samples")
        except (OSError, ValueError):
            pass

    @property
    def ready(self) -> bool:
        return self.extractor is not None

    @property
    def knows_user(self) -> bool:
        return self.embedding is not None and self.samples >= self.MIN_SAMPLES

    def embed(self, pcm16: bytes):
        if not self.extractor or len(pcm16) < 2 * 16000 * 0.8:
            return None
        import numpy as np

        wave = np.frombuffer(pcm16, dtype=np.int16).astype(np.float32) / 32768
        s = self.extractor.create_stream()
        s.accept_waveform(sample_rate=16000, waveform=wave)
        s.input_finished()
        e = np.array(self.extractor.compute(s), dtype=np.float32)
        n = float(np.linalg.norm(e))
        return (e / n).tolist() if n > 0 else None

    def score(self, emb) -> float:
        if emb is None or self.embedding is None:
            return 1.0
        return float(sum(a * b for a, b in zip(emb, self.embedding)))

    def learn(self, emb, weight: float = 1.0):
        if emb is None:
            return
        if self.embedding is None:
            self.embedding = list(emb)
        else:
            w = weight / (self.samples + 1) if self.samples < 10 else 0.1 * weight
            self.embedding = [a * (1 - w) + b * w for a, b in zip(self.embedding, emb)]
        self.samples += 1
        try:
            os.makedirs(os.path.dirname(self.profile_path), exist_ok=True)
            with open(self.profile_path, "w") as f:
                json.dump({"embedding": self.embedding, "samples": self.samples}, f)
        except OSError as e:
            logger.warning(f"voice profile not saved: {e}")


class Link:
    """What the app needs to know, and what it tells us."""

    def __init__(self, transport, system_msg: dict, system_text: str, voice: Voice):
        self._transport = transport
        self._system_msg = system_msg
        self._system_text = system_text
        self.voice = voice
        # The first thing said after the hotkey opens a session is the user, by construction.
        self.first_turn = False
        # Instant handling: the app may claim a final transcript (a learned shortcut or a built-in
        # command) and answer it itself, with no model in the loop.
        self.final_seq = 0
        self.claims: dict[int, asyncio.Future] = {}
        self.replies: dict[int, asyncio.Future] = {}
        # The turn in progress, so the app can learn a shortcut from it when it completes.
        self.turn_text = ""
        self.turn_tools: list[dict] = []
        # Kinds of unfinished reply already sent back to Claude this turn, and the pace of "On it".
        self.sent_back: set[str] = set()
        self.pace = follow.Pace()
        self._pacer: asyncio.Task | None = None
        self.pending: dict[str, asyncio.Future] = {}
        # Steps the user talked over: the app finishes them, and its answer goes into the conversation.
        self.talked_over: set[str] = set()
        self.settle = lambda call_id, msg: None
        # The Ears processor, so text typed on the phone can enter the conversation as the user.
        self.ears = None
        # Where words that aren't part of the conversation ("On it") go in to be spoken.
        self.mouthpiece = None
        self.last_user_text = ""
        self.last_user_at = 0.0
        # What Wingsuit has said lately, and whether it's saying it now: the echo guard's reference.
        self.bot_recent: list[tuple[float, str]] = []
        self.bot_speaking = False
        self.bot_stopped_at = 0.0
        # The app's permission pop-up is up: the next words answer it.
        self.asking = False
        self.asked_until = 0.0
        # A job is running on screen: only real words should stop it.
        self.working = False
        # "Never speak": replies are shown as captions and no speech is made.
        self.mute = False
        # A turn that ends without speech never starts pipecat's idle timer, so it has its own.
        self._hush: asyncio.Task | None = None
        # Headphones: no speaker-to-mic path, so no echo to guard against.
        self.headset = False

    def new_turn(self, text: str):
        self.turn_text = text
        self.turn_tools = []
        self.sent_back = set()
        self.pace.reset(time.time())

    def keep_company(self):
        """While steps run and nobody is speaking, say a few words so the silence isn't dead."""
        if self._pacer and not self._pacer.done():
            return

        async def run():
            while self.pending:
                await asyncio.sleep(0.2)
                now = time.time()
                if self.mute or self.asking or self.bot_speaking:
                    if self.asking or self.bot_speaking:
                        self.pace.since = max(self.pace.since, now - self.pace.FIRST / 2)
                    continue
                name = self.turn_tools[-1]["name"] if self.turn_tools else ""
                said = self.pace.due(now, name) if self.pending else None
                if said and self.mouthpiece is not None:
                    await self.mouthpiece.push_frame(TTSSpeakFrame(text=said, append_to_context=False), FrameDirection.DOWNSTREAM)

        self._pacer = asyncio.create_task(run())

    async def turn_done(self, reply: str):
        if self.turn_text:
            await self.send({"type": "turn_done", "text": self.turn_text, "tools": self.turn_tools, "reply": reply})
        self.turn_text = ""
        self.turn_tools = []

    def busy(self):
        if self._hush:
            self._hush.cancel()
            self._hush = None

    async def hushed(self, wait: float = 12.0):
        """The turn is over and nothing was said aloud: back to listening, and idle if nobody speaks."""
        self.busy()
        await self.send({"type": "state", "value": "listening"})

        async def later():
            await asyncio.sleep(wait)
            await self.send({"type": "idle"})

        self._hush = asyncio.create_task(later())

    async def send(self, msg: dict):
        await self._transport.output().send_message(OutputTransportMessageUrgentFrame(message=msg))

    def set_context(self, text: str):
        # The app's snapshot of what's on screen: part of the system prompt for the next reply.
        self._system_msg["content"] = f"{self._system_text}\n\n[Context now]\n{text}"

    def spoke(self, text: str):
        now = time.time()
        self.bot_recent.append((now, text))
        self.bot_recent = [(t, s) for t, s in self.bot_recent if now - t < 25]

    def echo_window(self) -> bool:
        if self.headset:
            return False
        return self.bot_speaking or time.time() - self.bot_stopped_at < 1.5

    def is_echo(self, text: str) -> bool:
        """Does this look like Wingsuit's own voice coming back through the mic?"""
        said = {w for _, s in self.bot_recent for w in words(s)} - FILLER
        stems = {x[:4] for x in said if len(x) >= 4}
        w = [x for x in words(text) if x not in FILLER]
        if not w or not said:
            return False
        hits = sum(1 for x in w if x in said or (len(x) >= 4 and x[:4] in stems))
        if len(w) == 1:
            return hits == 1
        return hits >= 2 and hits / len(w) >= 0.6


class Ears(FrameProcessor):
    """Between speech-to-text and the turn aggregator (which keeps transcripts to itself).

    Also the echo guard: while Wingsuit is speaking, words that match what it is saying are its own
    voice leaking past echo cancellation, and are dropped before they can start a turn.
    """

    # Mic loudness on a 0..1 scale (-55 dBFS → 0, -15 dBFS → 1). Echo that gets past cancellation
    # meters around 0.2; a person at normal distance 0.5 and up.
    ECHO_BAR = 0.45

    def __init__(self, link: Link):
        super().__init__()
        self._link = link
        link.ears = self
        self._levels: list[tuple[float, float]] = []
        self._last_final_words: set[str] = set()
        self._last_final_at = 0.0
        # Seconds of mic audio seen so far: the same clock the recogniser stamps words with.
        self._clock = 0.0
        self._clock_levels: list[tuple[float, float]] = []
        self._ring: list[tuple[float, bytes]] = []  # the last 30 s of mic audio, by clock
        self._offset = 0.0
        self._bot_from: float | None = None
        self._bot_spans: list[tuple[float, float]] = []

    def _meter(self, frame: InputAudioRawFrame):
        n = len(frame.audio) // 2
        if n == 0:
            return
        total = 0
        for i in range(0, len(frame.audio) - 1, 2):
            v = int.from_bytes(frame.audio[i : i + 2], "little", signed=True)
            total += v * v
        rms = (total / n) ** 0.5 / 32768
        db = 20 * math.log10(max(rms, 1e-6))
        now = time.time()
        level = min(1.0, max(0.0, (db + 55) / 40))
        self._levels.append((now, level))
        self._levels = [(t, v) for t, v in self._levels if now - t <= 1.0]
        self._clock_levels.append((self._clock, level))
        if len(self._clock_levels) > 1500:  # ~30 s of 20 ms frames
            del self._clock_levels[:500]

    def _sustained(self) -> bool:
        now = time.time()
        window = [v for t, v in self._levels if now - t <= 0.5]
        return len(window) >= 3 and sum(1 for v in window if v >= self.ECHO_BAR) / len(window) >= 0.6

    async def _offer_to_app(self, text: str) -> bool:
        """Let the app take a final transcript it can handle without the model (a learned
        shortcut, 'open Safari'). It claims within a quarter second and answers when done."""
        link = self._link
        link.final_seq += 1
        seq = link.final_seq
        loop = asyncio.get_running_loop()
        link.claims[seq] = loop.create_future()
        link.replies[seq] = loop.create_future()
        await link.send({"type": "final?", "id": seq, "text": text})
        try:
            claimed = await asyncio.wait_for(link.claims[seq], timeout=0.25)
        except asyncio.TimeoutError:
            claimed = False
        finally:
            link.claims.pop(seq, None)
        if not claimed:
            link.replies.pop(seq, None)
            return False
        logger.debug(f"instant: app took [{text}]")
        self.create_task(self._speak_instant_reply(seq, text))
        return True

    async def _speak_instant_reply(self, seq: int, text: str):
        link = self._link
        link.working = True
        try:
            reply = await asyncio.wait_for(link.replies[seq], timeout=280)
        except asyncio.TimeoutError:
            reply = {"reply": "That didn't finish."}
        finally:
            link.working = False
            link.replies.pop(seq, None)
        quiet = bool(reply.get("quiet"))
        reply = str(reply.get("reply") or "").strip()
        # The exchange goes into the conversation so follow-ups make sense, but doesn't run the model.
        await self.push_frame(
            LLMMessagesAppendFrame(messages=[{"role": "user", "content": f"(Already done by the Mac app itself, before you saw it; nothing to do or say about it. Asked: \u201c{text}\u201d Result: {reply or 'Done.'} The user has moved on: don't bring up earlier finished jobs you hadn't reported, unless one failed or they ask.)"}], run_llm=False)
        )
        if reply and not quiet and not link.mute:
            await self.push_frame(TTSSpeakFrame(text=reply, append_to_context=False))
        else:
            if reply and not quiet:
                await link.send({"type": "bot", "text": reply})
            await link.hushed()

    def _audio_for(self, frame: TranscriptionFrame) -> bytes | None:
        """The mic audio behind a final transcript, from its word timestamps."""
        words_ = (frame.result or {}).get("words") if isinstance(frame.result, dict) else None
        timed = [w for w in (words_ or []) if isinstance(w, dict) and "start" in w and "end" in w]
        if not timed:
            return None
        s = float(timed[0]["start"]) + self._offset - 0.35
        e = float(timed[-1]["end"]) + self._offset - 0.05
        chunks = [a for c, a in self._ring if c + len(a) / 32000 >= s and c <= e]
        return b"".join(chunks) if chunks else None

    async def _is_user(self, frame: TranscriptionFrame) -> bool:
        """Learn the user's voice from the first turn after the hotkey; afterwards, keep only turns
        that sound like them."""
        voice = self._link.voice
        if not voice.ready:
            return True
        # A few seconds are enough to know a voice; off the loop, so nothing else waits for it.
        audio = self._audio_for(frame)
        emb = await asyncio.to_thread(voice.embed, audio[: voice.ENOUGH]) if audio else None
        if self._link.first_turn:
            self._link.first_turn = False
            if emb is not None:
                voice.learn(emb)
                logger.info(f"voice: learnt from first turn ({voice.samples} samples)")
                if voice.samples == voice.MIN_SAMPLES:
                    await self._link.send({"type": "voice", "status": "learnt"})
            return True
        if emb is None or not voice.knows_user:
            return True
        score = voice.score(emb)
        if score < voice.THRESHOLD:
            logger.debug(f"voice: someone else ({score:.2f}): {frame.text}")
            await self._link.send({"type": "other", "text": frame.text, "score": round(score, 2)})
            return False
        voice.learn(emb, weight=0.5)
        logger.debug(f"voice: user ({score:.2f})")
        return True

    def _without_echo_words(self, frame: TranscriptionFrame) -> TranscriptionFrame | None:
        """Drop the words that were spoken while Wingsuit's own voice was playing.

        A sentence the user starts right after cutting Wingsuit off arrives with the tail of Wingsuit's
        echo glued to its front. Word timestamps say which words fell inside Wingsuit's speech."""
        words_ = (frame.result or {}).get("words") if isinstance(frame.result, dict) else None
        if self._link.headset or not words_ or not self._bot_spans:
            return frame
        timed = [w for w in words_ if isinstance(w, dict) and w.get("type", "word") == "word" and "start" in w and "end" in w]
        if not timed:
            return frame
        # The recogniser's clock restarts when its connection does; re-anchor if it drifted.
        last_end = float(timed[-1]["end"]) + self._offset
        if abs(self._clock - last_end) > 3.0:
            self._offset = self._clock - float(timed[-1]["end"]) - 0.4
        logger.debug(
            f"echo trim check: clock {self._clock:.2f} offset {self._offset:.2f} words {float(timed[0]['start']):.2f}-{float(timed[-1]['end']):.2f} "
            f"spans {[(round(a, 2), round(b, 2)) for a, b in self._bot_spans[-3:]]}"
        )
        keep = [True] * len(timed)
        spans: list[tuple[float, float]] = []
        for i, w in enumerate(timed):
            # Measured: the recogniser stamps words about 0.2 s later than the mic clock.
            s, e = float(w["start"]) + self._offset - 0.2, float(w["end"]) + self._offset - 0.2
            spans.append((s, e))
            if any(s < b_end + 0.4 and e > b_start for b_start, b_end in self._bot_spans):
                # Inside Wingsuit's speech: echo unless the mic was clearly louder than echo gets
                # for a good part of the word, which is a person talking over it.
                lv = [v for c, v in self._clock_levels if s - 0.15 <= c <= e + 0.15]
                ratio = sum(1 for v in lv if v >= self.ECHO_BAR) / len(lv) if lv else 0
                keep[i] = ratio >= 0.4
        # The first word of an interruption ("Yes", "Stop") starts in the lead-in silence and can
        # fail the loudness test; a yes/no/stop word right before the first kept word is restored.
        first = next((i for i, k in enumerate(keep) if k), None)
        if first is not None:
            j = first - 1
            while j >= 0 and not keep[j] and spans[first][0] - spans[j][1] <= 0.35 and (
                set(words(timed[j].get("text", ""))) & (INTERRUPT_WORDS | {"yeah", "yep", "okay", "ok", "sure", "go"})
            ):
                keep[j] = True
                first = j
                j -= 1
        kept = [w.get("text", "") for w, k in zip(timed, keep) if k]
        text = " ".join(t for t in kept if t).strip()
        if all(keep):
            return frame
        logger.debug(f"echo words trimmed: [{frame.text}] → [{text}]")
        if not text:
            return None
        return TranscriptionFrame(text=text, user_id=frame.user_id, timestamp=frame.timestamp, language=frame.language, result=frame.result, finalized=frame.finalized)

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, InputAudioRawFrame):
            self._meter(frame)
            self._ring.append((self._clock, frame.audio))
            if len(self._ring) > 1500:
                del self._ring[:500]
            self._clock += len(frame.audio) / 2 / max(1, frame.sample_rate)
        elif isinstance(frame, BotStartedSpeakingFrame):
            self._link.bot_speaking = True
            self._bot_from = self._clock
        elif isinstance(frame, BotStoppedSpeakingFrame):
            self._link.bot_speaking = False
            self._link.bot_stopped_at = time.time()
            if self._bot_from is not None:
                self._bot_spans.append((self._bot_from, self._clock))
                self._bot_spans = self._bot_spans[-20:]
                self._bot_from = None
        elif isinstance(frame, (TranscriptionFrame, InterimTranscriptionFrame)):
            if self._link.asking:
                # The waiting step takes the answer itself; as a new turn it would cancel that step.
                if isinstance(frame, TranscriptionFrame) and await self._is_user(frame):
                    await self._link.send({"type": "answer", "text": frame.text})
                return
            if time.time() < self._link.asked_until and set(words(frame.text)) <= MURMURS | {"no", "allow", "sure", "don't"}:
                logger.debug(f"late answer dropped: {frame.text}")
                return
            if self._link.working and set(words(frame.text)) <= MURMURS:
                logger.debug(f"murmur dropped while working: {frame.text}")
                return
            if isinstance(frame, TranscriptionFrame):
                if self._bot_from is not None:
                    self._bot_spans.append((self._bot_from, self._clock))  # still speaking: open span
                trimmed = self._without_echo_words(frame)
                if self._bot_from is not None:
                    self._bot_spans.pop()
                if trimmed is None:
                    return
                frame = trimmed
                if not await self._is_user(frame):
                    return
                if await self._offer_to_app(frame.text):
                    return
                self._link.new_turn(frame.text)
            # After a commit the recogniser often re-emits the tail of the same utterance ("for
            # me.", "Fox."); as a new turn it would cut off the reply to the utterance itself.
            fresh = set(words(frame.text)) - FILLER
            if time.time() - self._last_final_at < 2.5 and fresh and fresh <= self._last_final_words:
                logger.debug(f"tail dropped: {frame.text}")
                return
            # Wingsuit's own words coming back are not the user, but only in the seconds after it
            # speaks: later, "the Virgin one" is the user answering with Wingsuit's own words.
            if (self._link.bot_speaking or time.time() - self._link.bot_stopped_at < 3.0) and self._link.is_echo(frame.text):
                logger.debug(f"echo dropped (words): {frame.text}")
                return
            if self._link.echo_window():
                all_words = words(frame.text)
                distinct = [x for x in all_words if x not in FILLER]
                stop_phrase = len(all_words) <= 3 and bool(set(all_words) & INTERRUPT_WORDS)
                # While Wingsuit talks (and just after), its voice leaks past echo cancellation as
                # quiet, garbled speech. A person cutting in is louder than that (or says a short
                # stop word); a partial like "The" or "it's" can't be told apart either way.
                too_little = not distinct and not stop_phrase
                # A final transcript arrives a second after the words; its loudness was judged
                # word by word above. The live gate is for partials, which arrive as they're said.
                quiet = isinstance(frame, InterimTranscriptionFrame) and not self._sustained() and not stop_phrase
                if too_little or quiet:
                    logger.debug(f"echo dropped ({'quiet' if quiet else 'little'}): {frame.text}")
                    return
            final = isinstance(frame, TranscriptionFrame)
            if final:
                self._link.last_user_text = frame.text
                self._link.last_user_at = time.time()
                self._last_final_words = set(words(frame.text)) - FILLER
                self._last_final_at = time.time()
            await self._link.send({"type": "transcript", "text": frame.text, "final": final})
        elif isinstance(frame, UserStartedSpeakingFrame):
            self._link.busy()
            await self._link.send({"type": "state", "value": "hearing"})
        await self.push_frame(frame, direction)


class QuietVADStartStrategy(BaseUserTurnStartStrategy):
    """Voice activity starts a turn only while Wingsuit is quiet. While it speaks, the echo of its own
    voice is activity too, so a turn then needs recognised words (the transcription strategy),
    which the echo guard has already vetted. The same goes while a job or any step runs: a cough isn't "stop"."""

    def __init__(self, link: Link, **kwargs):
        super().__init__(**kwargs)
        self._link = link

    async def process_frame(self, frame: Frame):
        if isinstance(frame, VADUserStartedSpeakingFrame) and not self._link.echo_window() and not self._link.working and not self._link.pending and not self._link.asking:
            await self.report_user_turn_started()


class Mouth(FrameProcessor):
    """After text-to-speech: captions by the sentence, speaking state, and the app's messages."""

    def __init__(self, link: Link):
        super().__init__()
        self._link = link
        self._words: list[str] = []

    async def _flush(self):
        if self._words:
            await self._link.send({"type": "bot", "text": " ".join(self._words)})
            self._words = []

    async def process_frame(self, frame: Frame, direction: FrameDirection):
        await super().process_frame(frame, direction)
        if isinstance(frame, InputTransportMessageFrame):
            await self._handle(frame.message)
        elif isinstance(frame, TTSTextFrame):
            self._words.append(frame.text)
            self._link.spoke(frame.text)
            if frame.text.rstrip().endswith((".", "!", "?")):
                await self._flush()
        elif isinstance(frame, MetricsFrame):
            # Token and speech counts for the app's usage page.
            for d in frame.data:
                if isinstance(d, LLMUsageMetricsData):
                    v = d.value
                    await self._link.send({"type": "usage", "prompt": v.prompt_tokens, "completion": v.completion_tokens, "cache_read": v.cache_read_input_tokens or 0})
                elif isinstance(d, TTSUsageMetricsData):
                    await self._link.send({"type": "usage", "tts_chars": d.value})
        elif isinstance(frame, LLMFullResponseStartFrame):
            self._link.busy()
            await self._link.send({"type": "state", "value": "thinking"})
        elif isinstance(frame, (LLMFullResponseEndFrame, InterruptionFrame)):
            await self._flush()
        elif isinstance(frame, BotStartedSpeakingFrame):
            self._link.busy()
            await self._link.send({"type": "state", "value": "speaking"})
        elif isinstance(frame, BotStoppedSpeakingFrame):
            await self._flush()
            await self._link.send({"type": "state", "value": "listening"})
            # After a question Wingsuit waits longer for the answer than after a statement.
            last = self._link.bot_recent[-1][1] if self._link.bot_recent else ""
            asked = last.rstrip().endswith("?")
            await self.push_frame(UserIdleTimeoutUpdateFrame(timeout=30.0 if asked else 12.0), FrameDirection.UPSTREAM)
        await self.push_frame(frame, direction)

    async def _handle(self, msg: dict):
        kind = msg.get("type")
        if kind == "tool_result":
            fut = self._link.pending.get(msg.get("id", ""))
            if fut and not fut.done():
                fut.set_result(msg)
            elif msg.get("id") in self._link.talked_over:
                self._link.talked_over.discard(msg["id"])
                self._link.settle(msg["id"], msg)
        elif kind == "context":
            self._link.set_context(msg.get("text", ""))
        elif kind == "device":
            self._link.headset = bool(msg.get("headset"))
            logger.info(f"output device: {'headset' if self._link.headset else 'speakers'}")
        elif kind == "final":
            fut = self._link.claims.get(int(msg.get("id", 0)))
            if fut and not fut.done():
                fut.set_result(bool(msg.get("handled")))
        elif kind == "final_reply":
            fut = self._link.replies.get(int(msg.get("id", 0)))
            if fut and not fut.done():
                fut.set_result(msg)
        elif kind == "interrupt":
            # The hotkey while Wingsuit talks: same as the user cutting in.
            await self.push_frame(InterruptionWorkerFrame(), FrameDirection.UPSTREAM)
        elif kind == "asking":
            self._link.asking = bool(msg.get("on"))
            # Clicking Allow and saying "yes" as well: the words arrive just after the pop-up has gone.
            self._link.asked_until = 0.0 if self._link.asking else time.time() + 4
        elif kind == "mute":
            self._link.mute = bool(msg.get("on"))
        elif kind == "say" and self._link.mute:
            await self._link.send({"type": "bot", "text": msg.get("text", "")})
        elif kind == "say":
            # A filler while a tool runs: spoken, but not part of the conversation Claude sees.
            await self.push_frame(TTSSpeakFrame(text=msg.get("text", ""), append_to_context=False), FrameDirection.UPSTREAM)
        elif kind == "user_text":
            # Typed on the phone (or an answer tapped there): enters the conversation as if spoken.
            text = str(msg.get("text", "")).strip()
            if text and self._link.ears is not None:
                logger.debug(f"user text: {text}")
                self._link.new_turn(text)
                await self._link.ears.push_frame(LLMMessagesAppendFrame(messages=[{"role": "user", "content": text}], run_llm=True), FrameDirection.DOWNSTREAM)
        elif kind == "session":
            logger.info(f"session {'open' if msg.get('open') else 'closed'}")
            if msg.get("open"):
                self._link.first_turn = True
                # After a while unused, macOS has moved the voice model out of memory: fetch it back
                # while the user is still talking, not once they've finished.
                if self._link.voice.ready:
                    self._waking = asyncio.create_task(asyncio.to_thread(self._link.voice.embed, b"\0" * self._link.voice.ENOUGH))


def make_tools(defs: list[dict], provider_tools: list[dict]) -> ToolsSchema:
    tools = []
    for t in defs:
        if "name" not in t:
            continue
        schema = t.get("input_schema", {})
        tools.append(
            FunctionSchema(
                name=t["name"],
                description=t.get("description", ""),
                properties=schema.get("properties", {}),
                required=schema.get("required", []),
            )
        )
    # Provider-side tools (the computer toolset) go through as written; see patches.
    return ToolsSchema(standard_tools=tools, custom_tools={patches.ANTHROPIC_TOOLS: provider_tools} if provider_tools else None)


def port_free(port: int) -> bool:
    import socket

    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        try:
            s.bind(("127.0.0.1", port))
            return True
        except OSError:
            return False


async def reachable(host: str) -> bool:
    try:
        _, w = await asyncio.wait_for(asyncio.open_connection(host, 443), 4)
        w.close()
        return True
    except (OSError, asyncio.TimeoutError):
        return False


async def watch_parent(pid: int):
    """Exit when the app that started us is gone, however it went."""
    while True:
        await asyncio.sleep(2)
        try:
            os.kill(pid, 0)
        except OSError:
            logger.info("app process gone; exiting")
            os._exit(0)


async def main(args):
    if not port_free(args.port):
        logger.error(f"port {args.port} is already in use")
        sys.exit(3)
    if args.parent:
        asyncio.get_running_loop().create_task(watch_parent(args.parent))
    with open(args.config) as f:
        cfg = json.load(f)
    anthropic_key = os.environ.get("ANTHROPIC_API_KEY") or cfg.get("anthropic_api_key")
    eleven_key = os.environ.get("ELEVENLABS_API_KEY") or cfg.get("elevenlabs_api_key")
    if (cfg.get("provider", "anthropic") == "anthropic" and not anthropic_key) or not eleven_key:
        logger.error("ANTHROPIC_API_KEY and ELEVENLABS_API_KEY are required")
        sys.exit(2)

    transport = SingleClientWebsocketServerTransport(
        params=SingleClientWebsocketServerParams(
            audio_in_enabled=True,
            audio_out_enabled=True,
            serializer=MacSerializer(),
            allowed_origins=[],
        ),
        host="127.0.0.1",
        port=args.port,
    )

    # ElevenLabs commits segments on its own silence detection: a stray echo fragment becomes its
    # own (dropped) segment instead of being glued onto the front of the user's next sentence.
    stt = ElevenLabsRealtimeSTTService(
        api_key=eleven_key,
        commit_strategy=CommitStrategy.VAD,
        include_timestamps=True,
        settings=ElevenLabsRealtimeSTTService.Settings(
            language=Language.EN, keyterms=["Wilco", "Wingsuit"], vad_silence_threshold_secs=0.5
        ),
    )
    tts = ElevenLabsTTSService(
        api_key=eleven_key,
        sample_rate=OUT_RATE,
        settings=ElevenLabsTTSService.Settings(
            voice=cfg.get("voice_id", "b7MDAvO8w5EIC2H7xdXI"),
            model=cfg.get("tts_model", "eleven_flash_v2_5"),
        ),
    )
    provider = cfg.get("provider", "anthropic")
    if provider == "anthropic":
        llm = AnthropicLLMService(
            api_key=anthropic_key,
            settings=AnthropicLLMService.Settings(
                model=cfg.get("model", "claude-haiku-5-5"),
                max_tokens=1024,
                enable_prompt_caching=True,
                thinking=AnthropicLLMService.ThinkingConfig(type="disabled"),
                # Pipecat keeps one tool call per response; batches would lose all but the last.
                extra={"tool_choice": {"type": "auto", "disable_parallel_tool_use": True}},
            ),
        )
    else:
        from pipecat.services.openai.llm import OpenAILLMService

        llm = OpenAILLMService(
            api_key=os.environ.get(cfg.get("key_name") or "", "") or "none",
            base_url=cfg.get("base_url"),
            settings=OpenAILLMService.Settings(model=cfg["model"]),
        )

    system_text = cfg["system"]
    system_msg = {"role": "system", "content": system_text}
    context = LLMContext(messages=[system_msg], tools=make_tools(cfg.get("tools", []), cfg.get("custom_tools", [])))
    here = os.path.dirname(os.path.abspath(__file__))
    voice = Voice(
        model_path=os.path.join(here, "models", "wespeaker_en_voxceleb_resnet34_LM.onnx"),
        profile_path=cfg.get("voice_profile", os.path.expanduser("~/Library/Application Support/Wingsuit/voice.json")),
        enabled=bool(cfg.get("only_me", True)),
    )
    link = Link(transport, system_msg, system_text, voice)

    # Pipecat stops trying after three failed reconnections (a long sleep, a train tunnel) and the
    # engine is deaf or dumb from then on. The app starts a fresh one when this one goes.
    async def start_afresh(processor, usable):
        if usable:
            return
        logger.warning(f"{processor} gave up reconnecting; starting afresh once the network is back")
        while not await reachable("api.elevenlabs.io"):
            await asyncio.sleep(2)
        os._exit(4)

    stt.add_event_handler("on_usable_changed", start_afresh)
    tts.add_event_handler("on_usable_changed", start_afresh)

    async def on_tool(params: FunctionCallParams):
        call_id = params.tool_call_id
        if params.function_name in patches.COMPUTER_MEMBERS:
            patches.computer_ids.add(call_id)
        step = {"name": params.function_name, "input": params.arguments}
        link.turn_tools.append(step)
        fut: asyncio.Future = asyncio.get_running_loop().create_future()
        link.pending[call_id] = fut
        link.working = params.function_name in ("screen_job", "show_me")
        await link.send({"type": "tool_call", "id": call_id, "name": params.function_name, "input": params.arguments})
        link.keep_company()
        try:
            res = await asyncio.wait_for(fut, timeout=280 if params.function_name == "screen_job" else 120)
        except asyncio.TimeoutError:
            res = {"content": "That took too long and was abandoned.", "is_error": True}
        except asyncio.CancelledError:
            # The user cut in. The app closes any question and stops a long job; a step already under
            # way finishes, and what came of it is still told to Claude.
            if fut.done() and not fut.cancelled():
                link.settle(call_id, fut.result())
            else:
                link.talked_over.add(call_id)
            await link.send({"type": "tool_cancel", "id": call_id})
            raise
        finally:
            link.working = False
            link.pending.pop(call_id, None)
        content = res.get("content", "")
        step["failed"] = bool(res.get("is_error"))
        step["seen"] = bool(res.get("seen"))
        if res.get("is_error") and isinstance(content, str):
            content = f"Error: {content}"
        if res.get("say"):
            # The hands' report is already worded for speech: say it as it is.
            await params.result_callback(content, properties=FunctionCallResultProperties(run_llm=False))
            await link.turn_done(res["say"])
            if link.mute:
                await link.send({"type": "bot", "text": res["say"]})
                await link.hushed(30.0 if res["say"].rstrip().endswith("?") else 12.0)
            else:
                await params.llm.push_frame(TTSSpeakFrame(text=res["say"], append_to_context=True))
            return
        if res.get("quiet"):
            # The action finished the request and the user can see it: no second call to Claude.
            await params.result_callback(content, properties=FunctionCallResultProperties(run_llm=False))
            await link.turn_done("Done.")
            await link.hushed()
            return
        await params.result_callback(content)
        if isinstance(content, list):
            patches.prune_screenshots(params.context)

    link.settle = lambda call_id, msg: patches.settle_late(context, call_id, msg.get("content", ""), bool(msg.get("is_error")))
    llm.register_function(None, on_tool, timeout_secs=300)

    aggregators = LLMContextAggregatorPair(
        context,
        user_params=LLMUserAggregatorParams(
            vad_analyzer=SileroVADAnalyzer(params=VADParams(stop_secs=0.2)),
            user_idle_timeout=float(cfg.get("idle_seconds", 8)),
            # A turn that started on a noise and never got words shouldn't hang for long.
            user_turn_stop_timeout=2.5,
            # An empty turn that cut Wingsuit off (a cough, or a command the app handled itself)
            # gets no "sorry, I didn't catch that"; Wingsuit simply stops and listens.
            empty_user_turn=EmptyUserTurnConfig(interrupted_prompt=None),
            user_turn_strategies=UserTurnStrategies(
                start=[QuietVADStartStrategy(link), TranscriptionUserTurnStartStrategy()],
            ),
        ),
    )

    @aggregators.user().event_handler("on_user_turn_started")
    async def on_turn_started(*_):
        await link.send({"type": "context?"})

    @aggregators.user().event_handler("on_user_turn_idle")
    async def on_idle(*_):
        # Silence while a job runs or a question is up isn't the user leaving.
        if link.working or link.asking:
            return
        await link.send({"type": "idle"})

    @transport.event_handler("on_client_connected")
    async def on_connected(*_):
        logger.info("app connected")

    @transport.event_handler("on_client_disconnected")
    async def on_disconnected(*_):
        logger.info("app disconnected")
        for fut in link.pending.values():
            if not fut.done():
                fut.set_result({"content": "The app disconnected.", "is_error": True})

    pipeline = Pipeline(
        [
            transport.input(),
            stt,
            Ears(link),
            aggregators.user(),
            llm,
            HoldLeadIn(link),
            tts,
            Mouth(link),
            transport.output(),
            aggregators.assistant(),
        ]
    )
    worker = PipelineWorker(
        pipeline,
        params=PipelineParams(audio_in_sample_rate=16000, audio_out_sample_rate=OUT_RATE),
        idle_timeout_secs=None,
        enable_rtvi=False,
    )
    runner = WorkerRunner(handle_sigint=True)
    await runner.add_workers(worker)
    logger.info(f"Wingsuit sidecar listening on ws://127.0.0.1:{args.port}")
    await runner.run()


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--config", required=True)
    p.add_argument("--port", type=int, default=47842)
    p.add_argument("--parent", type=int, default=0, help="pid of the app; exit when it does")
    p.add_argument("--verbose", action="store_true")
    a = p.parse_args()
    logger.remove()
    logger.add(sys.stderr, level="DEBUG" if a.verbose else "INFO")
    asyncio.run(main(a))
