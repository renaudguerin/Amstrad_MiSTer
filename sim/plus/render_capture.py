"""Project one complete P10 or D5 capture field to a raw RGB raster."""

import argparse
from array import array
import gzip
from pathlib import Path

from PIL import Image


TICKS_PER_DOT = 4
MAX_FIELD_SAMPLES = 16_000_001  # VSYNC boundary sample plus the producer's tick limit.
MAX_RASTER_PIXELS = 16 * 1024 * 1024


def read_field(capture, frame):
    if capture.readline().strip() != "# p10_frame_capture version=1":
        raise ValueError("expected a version 1 P10/D5 capture")

    samples = array("H")
    starts = []
    clock_hz = 0
    first_hs = previous_hs = 0
    columns = None
    for line in capture:
        if line.startswith("# clock_hz="):
            clock_hz = int(line.partition("=")[2])
        elif line.startswith("# frame_summary "):
            summary = dict(field.split("=", 1) for field in line.split()[2:])
            if int(summary["frame"]) != frame:
                continue
            if not samples or int(summary["samples"]) != len(samples):
                raise ValueError(f"sample count differs from the summary for frame {frame}")
            rises = int(summary["selected_hsync_rises"])
            # The summary includes the transition from the preceding field.
            if first_hs and rises == len(starts) + 1:
                starts.insert(0, 0)
            if rises != len(starts):
                raise ValueError(f"HSYNC rise count differs from the summary for frame {frame}")
            return samples, starts
        elif line.startswith("#"):
            continue
        elif columns is None:
            if clock_hz != 64_000_000:
                raise ValueError("expected a 64 MHz capture clock")
            columns = line.split()
            required = ("frame", "sample", "selected_hsync", "rgb")
            if any(columns.count(field) != 1 for field in required):
                raise ValueError("capture is missing required sample columns")
            frame_column, index_column, hs_column, rgb_column = (columns.index(field) for field in required)
        else:
            values = line.split()
            if len(values) != len(columns):
                raise ValueError("capture sample has the wrong number of fields")
            index = int(values[frame_column])
            if index < frame:
                continue
            if index > frame:
                break
            if int(values[index_column]) != len(samples) or len(samples) >= MAX_FIELD_SAMPLES:
                raise ValueError(f"invalid sample sequence for frame {frame}")
            hs, rgb = int(values[hs_column]), int(values[rgb_column])
            if hs not in (0, 1) or not 0 <= rgb <= 0xfff:
                raise ValueError("invalid HSYNC or RGB sample")
            if not samples:
                first_hs = hs
            elif previous_hs == 0 and hs == 1:
                starts.append(len(samples))
            previous_hs = hs
            samples.append(rgb)
    raise ValueError(f"capture has no complete summary for frame {frame}")


def raster(samples, starts):
    if not starts:
        raise ValueError("field has no selected HSYNC rising edges")
    ends = starts[1:] + [starts[0] + len(samples)]
    longest = max(end - start for start, end in zip(starts, ends))
    width = (longest + TICKS_PER_DOT - 1) // TICKS_PER_DOT
    height = len(starts)
    if width * height > MAX_RASTER_PIXELS:
        raise ValueError("projected raster exceeds the image size limit")

    palette = [bytes(((rgb >> 8) * 17, ((rgb >> 4) & 15) * 17, (rgb & 15) * 17))
               for rgb in range(4096)]
    pixels = bytearray(width * height * 3)
    for row, (start, end) in enumerate(zip(starts, ends)):
        line = b"".join(palette[samples[i % len(samples)]] for i in range(start, end, TICKS_PER_DOT))
        offset = row * width * 3
        pixels[offset:offset + len(line)] = line
    return Image.frombytes("RGB", (width, height), bytes(pixels))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("capture", type=Path, help="capture text or gzip-compressed text")
    parser.add_argument("output", type=Path, help="new PNG file")
    parser.add_argument("--frame", type=int, default=0, help="zero-based field index")
    args = parser.parse_args()
    if args.frame < 0:
        parser.error("--frame must be non-negative")

    opener = gzip.open if args.capture.suffix == ".gz" else open
    try:
        with opener(args.capture, "rt", encoding="utf-8") as capture:
            samples, starts = read_field(capture, args.frame)
        image = raster(samples, starts)
        stream = args.output.open("xb")
        try:
            with stream:
                image.save(stream, format="PNG")
        except BaseException:
            args.output.unlink(missing_ok=True)
            raise
    except (OSError, EOFError, KeyError, ValueError) as error:
        parser.exit(1, f"render_capture: {error}\n")
    print(f"Frame {args.frame} rendered as {image.width} × {image.height} dots")


if __name__ == "__main__":
    main()
