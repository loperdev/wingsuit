"""Stands in for the Wingsuit app: streams spoken audio to the sidecar, answers tool calls, saves
what comes back. Usage: testclient.py [--barge second.wav] first.wav

Prints every JSON event with a timestamp; the received audio is written to out.wav.
"""

import argparse
import asyncio
import json
import sys
import time
import wave

import websockets

IN_RATE = 16000
CHUNK_MS = 20


def read_pcm(path: str) -> bytes:
    with wave.open(path, "rb") as w:
        assert w.getframerate() == IN_RATE and w.getnchannels() == 1 and w.getsampwidth() == 2, path
        return w.readframes(w.getnframes())


STREAMING = False


async def stream(ws, pcm: bytes, label: str):
    global STREAMING
    STREAMING = True
    step = IN_RATE * CHUNK_MS // 1000 * 2
    t0 = time.time()
    for i in range(0, len(pcm), step):
        await ws.send(pcm[i : i + step])
        await asyncio.sleep(max(0, (i // step + 1) * CHUNK_MS / 1000 - (time.time() - t0)))
    STREAMING = False
    print(f"{time.time() - T0:6.2f}  >> streamed {label} ({len(pcm) / IN_RATE / 2:.1f}s)")


T0 = time.time()


async def main(a):
    first = read_pcm(a.wav)
    second = read_pcm(a.barge) if a.barge else None
    silence = bytes(IN_RATE * CHUNK_MS // 1000 * 2)
    audio = bytearray()
    first_audio_at = None
    done = asyncio.Event()

    async with websockets.connect(f"ws://127.0.0.1:{a.port}", max_size=None) as ws:
        await ws.send(json.dumps({"type": "audio_rate", "rate": IN_RATE}))

        async def reader():
            nonlocal first_audio_at
            async for m in ws:
                if isinstance(m, (bytes, bytearray)):
                    if first_audio_at is None:
                        first_audio_at = time.time()
                        print(f"{first_audio_at - T0:6.2f}  << first audio")
                    audio.extend(m)
                    continue
                msg = json.loads(m)
                t = msg.get("type")
                if t == "transcript" and not msg.get("final"):
                    continue
                print(f"{time.time() - T0:6.2f}  << {json.dumps(msg)[:160]}")
                if t == "final?":
                    # Stand in for the app's instant path: "open safari" is handled without the model.
                    handled = "open safari" in msg["text"].lower()
                    await ws.send(json.dumps({"type": "final", "id": msg["id"], "handled": handled}))
                    if handled:
                        await asyncio.sleep(0.4)
                        await ws.send(json.dumps({"type": "final_reply", "id": msg["id"], "reply": "Opened Safari.", "quiet": a.quiet}))
                elif t == "context?":
                    await ws.send(json.dumps({"type": "context", "text": "Front app: Finder\nNow: Tuesday 4 November 2026, 09:40"}))
                elif t == "tool_call":
                    name = msg["name"]
                    out = {"open_app": "Opened Safari.", "run_shell": "Tue  4 Nov 2026 09:40:12 GMT"}.get(name, f"{name} done.")
                    if name in ("screenshot", "zoom") and a.screenshot:
                        import base64
                        with open(a.screenshot, "rb") as f:
                            out = [{"type": "image", "source": {"type": "base64", "media_type": "image/jpeg", "data": base64.b64encode(f.read()).decode()}}]
                    await asyncio.sleep(0.3)
                    await ws.send(json.dumps({"type": "tool_result", "id": msg["id"], "content": out, "is_error": False, "quiet": a.quiet and msg["input"].get("last") is True}))
                elif t == "idle":
                    done.set()

        async def keepalive():
            # Like the app: once a session is open the mic streams continuously, silence included.
            while not done.is_set():
                if not STREAMING:
                    await ws.send(silence)
                await asyncio.sleep(CHUNK_MS / 1000)

        r = asyncio.create_task(reader())
        k = asyncio.create_task(keepalive())
        await ws.send(json.dumps({"type": "session", "open": True}))
        await asyncio.sleep(0.5)
        await stream(ws, first, a.wav)
        if second is not None:
            # Wait until the bot is audibly replying, then talk over it.
            while first_audio_at is None and time.time() - T0 < 20:
                await asyncio.sleep(0.05)
            await asyncio.sleep(a.barge_after)
            print(f"{time.time() - T0:6.2f}  >> barging in")
            await stream(ws, second, a.barge)
        try:
            await asyncio.wait_for(done.wait(), timeout=a.timeout)
        except asyncio.TimeoutError:
            print("timed out waiting for idle")
        k.cancel()
        r.cancel()

    with wave.open("out.wav", "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(24000)
        w.writeframes(bytes(audio))
    print(f"saved out.wav: {len(audio) / 48000:.1f}s of bot audio")


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("wav")
    p.add_argument("--barge")
    p.add_argument("--barge-after", type=float, default=1.5)
    p.add_argument("--port", type=int, default=47842)
    p.add_argument("--timeout", type=float, default=40)
    p.add_argument("--screenshot", help="JPEG to return for screenshot/zoom tool calls")
    p.add_argument("--quiet", action="store_true", help="honour last: true and quiet instant replies, as the app does by default")
    asyncio.run(main(p.parse_args()))
