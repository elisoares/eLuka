#!/usr/bin/env python3
"""Helper do eLuka: sintetiza um trecho com as vozes neurais da Microsoft (edge-tts).

Grava o MP3 em --out e imprime, uma por linha, as fronteiras de palavra em JSON:
{"t": <segundos>, "w": "<palavra>"}
Erros vão para stderr com código de saída 1.
"""
import argparse
import asyncio
import json
import sys

import edge_tts


async def run(args):
    with open(args.text_file, encoding="utf-8") as f:
        text = f.read()
    comm = edge_tts.Communicate(
        text, args.voice, rate=args.rate, pitch=args.pitch, boundary="WordBoundary"
    )
    got_audio = False
    with open(args.out, "wb") as out:
        async for chunk in comm.stream():
            if chunk["type"] == "audio":
                out.write(chunk["data"])
                got_audio = True
            elif chunk["type"] == "WordBoundary":
                print(json.dumps({"t": chunk["offset"] / 1e7, "w": chunk["text"]},
                                 ensure_ascii=False), flush=True)
    if not got_audio:
        raise RuntimeError("nenhum áudio recebido")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--voice", required=True)
    p.add_argument("--rate", default="+0%")
    p.add_argument("--pitch", default="+0Hz")
    p.add_argument("--text-file", required=True)
    p.add_argument("--out", required=True)
    args = p.parse_args()
    try:
        asyncio.run(run(args))
    except Exception as e:  # noqa: BLE001
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
