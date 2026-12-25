"""Check raw production T80 GX4000 frames from plus_sprite.asm (ASIC-SPRITE-ROW)."""
import argparse

RED, WHITE, BLUE, DARK = 0xf00, 0xfff, 0x04f, 0x001
BANDS = [WHITE, BLUE, WHITE, WHITE] + [BLUE]*4 + [WHITE]*8


def read_frame(path):
    with open(path, 'rb') as capture:
        headers = []
        for line in capture:
            if not line.startswith(b'#'):
                break
            headers.append(line)
        header = b''.join(headers)
        if b'production_t80pa' not in header or b'plus_model_i=1 (GX4000)' not in header:
            raise ValueError('expected a production T80 GX4000 frame')
        rgb = line.split().index(b'rgb')
        samples = [int(row.split()[rgb]) for row in capture if row.startswith(b'0 ')]
    if len(samples) != 312 * 4096:
        raise ValueError('expected one 312-line frame at 64 MHz')
    # The first red sample is the start of the left rail, eight dots
    # before the common area. A physical dot lasts four clocks.
    origin = samples.index(RED) + 8 * 4

    def dot(x, y):
        i = origin + y * 4096 + x * 4
        value = samples[i]
        if samples[i:i+4] != [value]*4:
            raise ValueError(f'colour changed inside dot {x},{y}')
        return value

    return dot


def check(dots, x, y, expected):
    if dots(x, y) != expected:
        raise ValueError(f'wrong colour at {x},{y}, expected {expected:03x}')


def yrow(dots):
    # IMG_5308/5309: the entire 60-line overlap alternates between
    # opposite four-line bands, with no red between them.
    sequence = [0]*32 + [1]*80 + [0]*48 + [1]*48
    for y in range(60):
        colours = [BLUE, WHITE] if y % 8 < 4 else [WHITE, BLUE]
        for x in range(-8, 0):
            check(dots, x, y, RED)
            check(dots, x+72, y, RED)
        for x in range(64):
            check(dots, x-96, y, colours[0])
            check(dots, x+96, y, colours[1])
            yield x-16*y, dots(x, y), colours, sequence


def mag(dots):
    # IMG_5350/5353/5354: 80 dots at 4x and 128 at 2x. The width
    # stores follow the height stores by two microseconds (32 dots).
    sequence = [1]*80 + [0]*128
    for top, delay in [(0, 0), (88, 32)]:
        for line in range(64):
            y = top + line
            for x in range(64, 96):
                rail = top == 0 and line < 32 and x < 72
                check(dots, x, y, RED if rail else DARK)
            for x in range(-8, 0):
                check(dots, x, y, RED if top or line < 32 else DARK)
            for x in range(64):
                offset = x if top else line
                small = BANDS[offset//2] if offset < 32 else DARK
                large = BANDS[offset//4]
                check(dots, x-96, y, small)
                check(dots, x+96, y, large)
                if top and 32 <= x < 40:
                    small = RED  # the exposed right rail behind the lower sprite
                yield x-16*y-delay, dots(x, y), (small, large), sequence


def grade(name, path):
    # Boot phase is free. A scanline takes 1024 dots, -16 modulo 208.
    # A single phase must explain both axes and every visible change.
    phases = set(range(208))
    for offset, actual, colours, sequence in (mag if name == 'MAG' else yrow)(read_frame(path)):
        phases = {p for p in phases if colours[sequence[(offset-p) % 208]] == actual}
        if not phases:
            raise ValueError(f'{name}: no common phase matches the GX4000 pattern')
    print(f'PASS {name}, start {sorted(phases)}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', choices=['YROW', 'MAG'])
    parser.add_argument('frame')
    args = parser.parse_args()
    grade(args.probe, args.frame)
