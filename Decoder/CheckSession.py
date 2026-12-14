#!/usr/bin/env python3
# Copyright © 2026 Humble Meteor Studio
# SPDX-License-Identifier: GPL-3.0-or-later
"""Check persistent AVI reads against isolated --block runs on generated clips.

Run with an AVIDecoder and a local development FFmpeg with lavfi and libmp3lame.
The selected helper inventory determines whether DivX 3 and WMA are also tested.
"""

import argparse
import array
import os
import random
import select
import signal
import struct
import subprocess
import tempfile
import time
from contextlib import contextmanager
from pathlib import Path


def generate(ffmpeg, path, video, audio, fps, rate):
    # Motion distinguishes stale pictures. The corner flashes at tone onsets.
    flash = "between(mod(t,2),1,1.2)"
    picture = (f"testsrc2=s=160x96:r={fps}:d=16,drawbox=w=32:h=32:c=black:t=fill,"
               f"drawbox=w=32:h=32:c=white:t=fill:enable='{flash}'")
    sound = f"aevalsrc='if({flash},0.7*sin(2*PI*702*t),0)':s={rate}:d=16"
    codec = "msmpeg4" if video == "DIV3" else "mpeg4"
    if audio == "mp3-vbr":
        # A continuous tone catches missing bit-reservoir preroll on PCM-only seeks.
        sound = f"aevalsrc='sin(2*PI*701*t)*(0.6+0.35*cos(PI*t))':s={rate}:d=16"
        track = ["-ac", "1", "-c:a", "libmp3lame", "-q:a", "4"]
    else:
        track = ["-ac", "2", "-c:a", audio, "-b:a", "128k"] if audio else ["-an"]
    subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-f", "lavfi", "-i", picture,
                    "-f", "lavfi", "-i", sound, "-c:v", codec, "-vtag", video,
                    "-g", "126", "-sc_threshold", "1000000000", "-q:v", "4",
                    "-bf", "0" if codec == "msmpeg4" else "2", *track, path],
                   check=True, timeout=30)
    raw = path.read_bytes()
    index = raw.rindex(b"idx1")
    entries = struct.iter_unpack("<4sIII", raw[index + 8:])
    flags = [bits for kind, bits, _, _ in entries if kind == b"00dc"]
    keys = [n for n, bits in enumerate(flags) if bits & 16]
    if len(keys) < 2 or max(b - a for a, b in zip(keys, keys[1:])) < 100:
        raise ValueError(f"{path.name} did not exercise a long indexed GOP")
    if codec == "mpeg4" and not any(p and p[0] >> 6 == 2 for p in raw.split(b"\0\0\1\xb6")[1:]):
        raise ValueError(f"{path.name} has no B pictures")


def without_index(path):
    # Omit the terminal idx1 chunk and clear AVIF_HASINDEX in the RIFF header.
    raw = bytearray(path.read_bytes())
    end = raw.rindex(b"idx1")
    struct.pack_into("<I", raw, 4, end - 8)
    flags = raw.index(b"avih") + 8 + 12
    raw[flags] &= ~0x10
    other = path.with_name("unindexed-" + path.name)
    other.write_bytes(raw[:end])
    return other


def missing_picture(path, frame):
    # Simulate lost media in a future GOP without changing its AVI index.
    raw = bytearray(path.read_bytes())
    entries = struct.iter_unpack("<4sIII", raw[raw.rindex(b"idx1") + 8:])
    offset, size = [(p, n) for kind, _, p, n in entries if kind == b"00dc"][frame]
    start = raw.index(b"movi") + offset
    if not size or raw[start:start + 4] != b"00dc":
        raise ValueError("Unexpected AVI index entry")
    raw[start + 8:start + 8 + size] = bytes(size)
    other = path.with_name("incomplete-" + path.name)
    other.write_bytes(raw)
    return other


def receive(process, length):
    data = bytearray()
    deadline = time.monotonic() + 22
    while len(data) < length:
        if not select.select([process.stdout], [], [], max(0, deadline - time.monotonic()))[0]:
            raise TimeoutError(f"Stalled at byte {len(data)} of {length}")
        chunk = os.read(process.stdout.fileno(), min(65536, length - len(data)))
        if not chunk:
            raise EOFError(f"Session exited with {process.wait(timeout=2)} at byte {len(data)} of {length}")
        data.extend(chunk)
    return data


@contextmanager
def session(helper, path, probe, exit_code=0, container="avi"):
    # Feed commands to child fd 2. Media stays on a read-only regular fd 0.
    reader, writer = os.pipe()
    with os.fdopen(writer, "wb", buffering=0) as commands:
        with os.fdopen(reader, "rb") as control, path.open("rb") as media:
            child = subprocess.Popen([helper, "--serve", container], stdin=media,
                                     stdout=subprocess.PIPE, stderr=control, bufsize=0)
        try:
            if receive(child, len(probe)) != probe:
                raise ValueError("Timeline changed in session mode")
            yield child, commands
            commands.close()
            if child.wait(timeout=4) != exit_code:
                raise ValueError(f"Unexpected session exit {child.returncode}")
            if exit_code == 0 and child.stdout.read(1):
                raise ValueError("Unexpected trailing output")
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=3)
            child.stdout.close()


def framed(child, commands, size, cancel=False):
    """Cancel during the first output chunk, then drain through the marker."""
    data = bytearray()
    while len(data) < size:
        n = int.from_bytes(receive(child, 4), "little")
        if not n and cancel and data:
            return data
        if n <= 0 or n > size - len(data):
            raise ValueError(f"Unexpected chunk of {n} bytes at {len(data)} of {size}")
        if cancel and not data:
            commands.write(b"X\n")
        data.extend(receive(child, n))
    if cancel:
        raise ValueError("The decoder ignored cancellation")
    return data


def check_markers(read, path, num, stride, channels, rate):
    offsets = []
    for second in (1, 13, 3, 7):
        luma, pcm = [], array.array("h")
        for start in (second * num - 8, second * num):
            video, audio = read(start, 8, stream=True)
            luma.extend(video[1::stride])
            pcm.frombytes(audio)
        flash = next((i for i, y in enumerate(luma) if y > 128), None)
        tone = next((i for i, v in enumerate(pcm[::channels]) if abs(v) > 4096), None)
        if flash != 8 or tone is None:
            raise ValueError(f"{path.name} missed marker at {second} s")
        offsets.append(1000 * (tone / rate - flash / num))
    tolerance = 30 if "mp3" in path.name else 2
    if max(map(abs, offsets)) > tolerance or max(offsets) - min(offsets) > 2:
        raise ValueError(f"{path.name} marker offsets in ms {offsets}")
    return offsets


def check_preroll(commands, compare, frames, channels, indexed, interval):
    # Preroll never sends a reply and must yield to any real request.
    for kind in ("V", "S", "A") if channels else ("V", "S"):
        commands.write(b"P 210\n")
        compare(kind, 210)
    commands.write(b"P 210\nX\nP 210\nW 0\n")
    compare("V", 0)
    commands.write(f"P {frames}\n".encode())
    compare("S", interval)
    if indexed:
        for target in (210, 216, 205):
            commands.write(b"P 210\n")
            time.sleep(0.10)
            if channels:
                compare("A", target)
            compare("V", target)
            commands.write(b"P 80\n")
            compare("V", target + interval)
            compare("S", 13)


def check_continuity(helper, path, probe, cold, stride, pcm_offset, frames, channels):
    checks = cancellations = 0
    # The same seek bug could affect both paths. Decode long indexed ranges
    # and compare each short request with the corresponding continuous slice.
    pictures, audio = bytearray(), bytearray()
    for start, end in [(0, frames // 2), (frames // 2, frames)]:
        data = cold("--block", str(start), str(end - start))
        boundary = stride * (end - start)
        pictures.extend(data[:boundary])
        audio.extend(data[boundary:])
    interval = 17
    starts = list(range(0, frames, interval))
    shuffled = starts.copy()
    random.Random(42).shuffle(shuffled)
    incomplete = missing_picture(path, 155) if path.name == "XVID-libmp3lame.avi" else None
    for clip in [path, without_index(path)] + ([incomplete] if incomplete else []):
        with session(helper, clip, probe) as (child, commands):
            def compare(kind, start, count=interval):
                nonlocal checks
                end = min(start + count, frames)
                commands.write(f"{kind} {start} {end - start}\n".encode())
                reference = bytearray()
                if kind != "A":
                    reference.extend(pictures[start * stride:end * stride])
                if kind != "V":
                    reference.extend(audio[pcm_offset(start):pcm_offset(end)])
                if framed(child, commands, len(reference)) != reference:
                    raise ValueError(f"{clip.name} {kind} discontinuity at frame {start}")
                checks += 1

            if clip == incomplete:
                # Damage encountered during speculative preroll must not
                # interrupt ongoing playback of the intact opening GOP.
                compare("V", 0)
                commands.write(b"P 210\n")
                time.sleep(0.12)
                compare("V", interval)
                compare("A", 0)
                compare("S", 0)
                continue

            # AVFoundation can request a long run of audio before the first
            # picture, then switch between tracks and seek in either direction.
            if channels:
                for i in range(14):
                    compare("A", 126 + 18 * i, 18)
                compare("V", 126, 18)
                for start in (144, 162, 85, frames - 1, 0, 237):
                    compare("A", start)
                    compare("V", start)
                    compare("S", start)
                for start in range(0, 4 * interval, interval):
                    compare("V", start)
                    compare("A", frames - interval - start)
                commands.write(b"A 126 128\nX\n")
                if receive(child, 4) != bytes(4):
                    raise ValueError("Audio request ignored immediate cancellation")
                cancellations += 1
                compare("A", 126)

            commands.write(b"V 126 128\n")
            partial = framed(child, commands, 128 * stride, cancel=True)
            if not pictures[126 * stride:].startswith(partial):
                raise ValueError("Interrupted video request returned stale pictures")
            cancellations += 1
            compare("V", frames - 1)
            for start in starts + shuffled:
                compare("S", start)

            check_preroll(commands, compare, frames, channels, clip == path, interval)
    return checks, cancellations


def verify(helper, path):
    def cold(*args):
        with path.open("rb") as media:
            return subprocess.check_output([helper, *args, "avi"], stdin=media, timeout=22)

    probe = cold("--probe")
    w, h, num, den, frames, rate, channels, duration = map(int, probe.split())
    if not 15900 <= duration <= 16100 or (w, h) != (160, 96):
        raise ValueError(f"{path.name} unexpected timeline {probe!r}")

    def pcm_offset(frame):
        return (frame * rate * den // num) * channels * 2

    stride = 2 * w * h
    checks = 0
    with session(helper, path, probe) as (child, commands):
        def read(start, count, stream=False, cancel=False):
            nonlocal checks
            picture_bytes = stride * count
            size = picture_bytes + pcm_offset(start + count) - pcm_offset(start)
            commands.write(f"{'S ' if stream else ''}{start} {count}\n".encode())
            actual = framed(child, commands, size, cancel) if stream else receive(child, size)
            reference = cold("--block", str(start), str(count))
            if cancel:
                if not reference.startswith(actual):
                    raise ValueError("Cancelled output did not match the requested interval")
                return
            if actual != reference:
                section = "picture" if actual[:picture_bytes] != reference[:picture_bytes] else "PCM"
                raise ValueError(f"{path.name} {section} mismatch at frame {start} for {count} frames")
            checks += 1
            return actual[:picture_bytes], actual[picture_bytes:]

        # Forward, reverse, overlap, drain to EOF, rewind and repeat.
        for start, count in [(0, 18), (18, 18), (143, 18), (268, 18), (143, 18),
                             (147, 7), (125, 3), (frames - 1, 1), (0, 1),
                             (frames - 18, 18), (1, 18), (142, 1), (142, 1), (0, 18)]:
            read(start, count)

        # A late X must not cancel the next read. An early X must not leave
        # stale output in the next block, including when seeking back to zero.
        for start in (7, 126, 234, 0):
            commands.write(f"W {start}\n".encode())
            read(start, 128, stream=True, cancel=True)
            read(start + 1, 16, stream=True)
            commands.write(b"X\n")
            read(0, 3)

        offsets = []
        if channels and num == 25 and den == 1:
            offsets = check_markers(read, path, num, stride, channels, rate)
    detail = f", A/V {min(offsets):+.3f} to {max(offsets):+.3f} ms" if offsets else ""
    with session(helper, path, probe, exit_code=-signal.SIGTERM) as (child, commands):
        commands.write(b"0 128\n")
        receive(child, 1)
        child.terminate()
    with session(helper, path, probe, exit_code=2) as (child, commands):
        commands.write(f"{frames} 1\n".encode())

    more, cancelled = check_continuity(helper, path, probe, cold, stride, pcm_offset, frames, channels)
    print(f"PASS {path.name} with and without idx1, {checks + more} matching blocks, "
          f"{4 + cancelled} cancellations, stop and bounds{detail}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("helper")
    parser.add_argument("ffmpeg")
    args = parser.parse_args()
    inventory = subprocess.check_output([args.helper, "--inventory"], timeout=4).splitlines()
    profiles = [("XVID", "mp3-vbr", "24000/1001", 22050),
                ("XVID", "libmp3lame", "25", 44100), ("XVID", "pcm_s16le", "25", 48000),
                ("DX50", "libmp3lame", "30000/1001", 48000), ("XVID", None, "25", 48000)]
    if b"decoder msmpeg4" in inventory:
        profiles += [("DIV3", "libmp3lame", "25", 48000), ("DIV3", "pcm_s16le", "25", 44100)]
    if b"decoder wmav2" in inventory:
        profiles.append(("XVID", "wmav2", "25", 48000))
        if b"decoder msmpeg4" in inventory:
            profiles.append(("DIV3", "wmav2", "25", 44100))
    with tempfile.TemporaryDirectory(prefix="videonest-session-") as directory:
        for video, audio, fps, rate in profiles:
            path = Path(directory) / f"{video}-{audio or 'silent'}.avi"
            generate(args.ffmpeg, path, video, audio, fps, rate)
            verify(args.helper, path)


if __name__ == "__main__":
    main()
