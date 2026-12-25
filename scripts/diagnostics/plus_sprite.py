"""Check raw production T80 GX4000 sprite probe frames (ASIC-SPRITE-ROW)."""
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
    # Set x=0 just past the first eight-dot red rail. A dot lasts four clocks.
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


def starts(samples, period):
    # The boot phase is free. Keep only loop starts that explain every dot.
    phases = set(range(period))
    for offset, actual, colours, sequence in samples:
        phases = {p for p in phases if colours[sequence[(offset-p) % period]] == actual}
        if not phases:
            break
    return phases


# XMOVE (IMG_5367–5369). One line advances 1024 mod 416 = 192 dots.
# The upper origin is (280,24). Both controls and the rulers use these bars.
BARS = ([WHITE]*8 + [BLUE]*8)*4
RAIL = [RED]*8


def check_rows(dots, left, top, height, row):
    for y in range(top, top+height):
        for x, colour in enumerate(row, left):
            check(dots, x, y, colour)


def xmove_x(dots):
    check_rows(dots, -96, 0, 64, BARS)
    check_rows(dots, 104, 0, 64, BARS)
    check_rows(dots, -8, 0, 64, RAIL)
    check_rows(dots, 72, 0, 64, RAIL)

    # The two X=280 intervals start 11 us apart and last 6 us each.
    # Include both eight-dot wings so a latched position cannot pass.
    sequence = [0]*96 + [1]*80 + [0]*96 + [1]*144
    positions = list(zip(BARS + [DARK]*8, [DARK]*8 + BARS))
    samples = []
    red = 0
    for y in range(64):
        for x, colours in enumerate(positions):
            actual = dots(x, y)
            if 8 <= x < 64 and actual == RED:
                red += 1
            samples.append((x+192*y, actual, colours, sequence))
    phases = starts(samples, 416)
    if not phases:
        raise ValueError(f'no live X phase, {red}/3584 red overlap dots')
    return f'start {sorted(phases)}'


def xmove_ym(dots):
    # The 6 us between Y and M writes cancels the 96-dot panel spacing.
    # State 0 (Y=120 or 4x) lasts 11 us, state 1 (Y=88 or 2x) lasts 15 us.
    sequence = [0]*176 + [1]*240
    panels = (-40, 56)
    for left in panels:
        check_rows(dots, left, 88, 8, BARS)
        check_rows(dots, left-8, 96, 64, RAIL)
        check_rows(dots, left+64, 96, 64, RAIL)
        check_rows(dots, left, 96, 4, [BLUE]*64)

    def samples(left, lines):
        for y in lines:
            if y < 32:
                colours = (WHITE, BLUE) if 8 <= y < 16 else (BLUE, WHITE)
            else:
                colours = (BLUE, DARK)
            for x in range(64):
                actual = dots(left+x, 96+y)
                # Measure coverage only below line 31. Both pens have full blue.
                if y >= 32 and actual == WHITE:
                    actual = BLUE
                yield x+192*y, actual, colours, sequence

    # MODEL LIMIT [ASIC-SPRITE-ROW]. Take the measured lag as exactly
    # four dots, with one start for both source colour and coverage.
    common = set(range(416))
    results = []
    for label, lines in [('colour', range(4, 32)), ('coverage', range(32, 64))]:
        y, m = [starts(samples(left, lines), 416) for left in panels]
        common &= y & {(p-4) % 416 for p in m}
        results.append(f'{label} Y {sorted(y)} M {sorted(m)}')
    detail = ', '.join(results)
    if not common:
        raise ValueError(f'{detail}, expected one Y start and M at Y+4')
    return detail


def xentry(dots):
    # IMG_5370. The Y window starts at (184,80), X at (344,80).
    # Include the dark guard over the far wing beyond the right rail.
    for top in (-8, 60):
        check_rows(dots, -8, top, 8, [DARK]*8 + BARS + [DARK]*96 + BARS + [DARK]*64)
    for left in (-8, 64, 152, 224):
        check_rows(dots, left, 0, 60, RAIL)
    check_rows(dots, 232, 0, 60, [DARK]*56)

    # Y=80 matches the striped key for 5 us, Y=76 inverts it for 8 us.
    sequence = [0]*80 + [1]*128
    samples = []
    for y in range(60):
        colours = (WHITE, BLUE) if y % 8 < 4 else (BLUE, WHITE)
        key = [colours[0]]*16 + [DARK]*16 + [BLUE]*16 + [WHITE]*16
        check_rows(dots, 72, y, 1, [DARK]*8 + key + [DARK]*8)
        for x in range(64):
            samples.append((x-16*y, dots(x, y), colours, sequence))
    phases = starts(samples, 208)
    if len(phases) != 1:
        raise ValueError(f'expected one Y phase, got {sorted(phases)}')
    phase, = phases

    # MODEL LIMIT [ASIC-SPRITE-ROW]. Take X and Y as exactly in phase.
    # The 160-dot spacing plus 48 dots from X to Y is one whole loop.
    # At X=344 the halves are blue/white, at X=376 they are red/blue.
    positions = [(BLUE, RED)]*32 + [(WHITE, BLUE)]*32
    timing = []
    targets, entries = [], []
    wrong = 0
    for y in range(60):
        inward = (phase+16*y) % 208
        outward = (inward+80) % 208
        row = [dots(160+x, y) for x in range(64)]
        if 8 <= inward <= 24:
            targets.append(y)
            if (row[3:7] == [RED]*4 and row[25:29] == [BLUE]*4
                    and row[40:56] == [WHITE]*16):
                entries.append(y)
        # Measure X timing separately on moves well inside the common half,
        # where both positions already cover the beam. Check every dot too.
        for x, colours in enumerate(positions):
            if x >= 32 and (40 <= inward <= 56 or 40 <= outward <= 56):
                timing.append((x-16*y, row[x], colours, sequence))
            if row[x] != colours[sequence[(x-inward) % 208]]:
                wrong += 1
    x_phases = starts(timing, 208)
    detail = f'Y {phase}, active X {sorted(x_phases)}, late entries {entries}'
    if entries != targets or x_phases != phases or wrong:
        raise ValueError(f'{detail}, expected entries {targets}, {wrong}/3840 wrong X dots')
    return detail


def grade(name, path):
    dots = read_frame(path)
    checks = {'XMOVE': [('X', xmove_x), ('Y/M', xmove_ym)], 'XENTRY': [('X/Y', xentry)]}
    if name in checks:
        failed = False
        for label, test in checks[name]:
            try:
                print(f'PASS {name} {label}, {test(dots)}')
            except ValueError as error:
                print(f'FAIL {name} {label}, {error}')
                failed = True
        if failed:
            raise SystemExit(1)
        return

    # A scanline takes 1024 dots, -16 modulo 208.
    phases = starts((mag if name == 'MAG' else yrow)(dots), 208)
    if not phases:
        raise ValueError(f'{name}: no common phase matches the GX4000 pattern')
    print(f'PASS {name}, start {sorted(phases)}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('probe', choices=['YROW', 'MAG', 'XMOVE', 'XENTRY'])
    parser.add_argument('frame')
    args = parser.parse_args()
    grade(args.probe, args.frame)
