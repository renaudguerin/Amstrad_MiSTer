#pragma once

// PULSE.DSK: measured CTM644 response to GA pulses of unequal width.
// HARDWARE VERIFIED [VID-CTM-WEAK]: CPC 6128 (CRTC 1) driving a
// CTM644 monitor, PULSE.DSK pages 01..07, photographs
// IMG_4851..IMG_4857 of 2026-12-21 in the maintainer's capture set
// crtc1-ctm644-20261221/pulse (not redistributed). Each row gives the
// horizontal position of a vertical ruler in Mode 2 dots, positive rightward,
// relative to paper lines 22..77 and 219..228, on every second paper line from
// 80 to 214. Lines are counted from the ruler's brightness; the printed code
// supports the count at 6 to 11 places per page, least well on page 07.
// The static shape of the ruler is removed three ways (cubic, quadratic, page
// 06 as template) and the values are their mean; one choice differs from the
// mean by up to 1.8 dots (page 07). Page 06 supplies its own template, so only
// the two polynomial fits test it: it stays within 1.1 dots under the cubic.
//
// Stimulus, R3 6/5/4/3 being 256/197/133/69 clocks: the primary has R3
// `primary` on every line and `band` instead on the band lines when nonzero.
// `extras` further pulses of R3 `extra` ride the band lines, 16 us and then
// 29 us after the primary. The band starts at CRTC 79 and has `lines` lines.
struct PulsePage { int page, primary, extras, extra, band, lines; double dots[68]; };
// Pulse width in clocks at the Gate Array pin on CRTC 1. Simulated on this
// core. No CPC has been traced.
static inline int ga_width(int r3) { return r3==6 ? 256 : r3==5 ? 197 : r3==4 ? 133 : 69; }
// The pins on one line of a page. Line 0 starts at the CRTC VSYNC. Offsets are
// clocks after the primary's place, so the second extra can fall on the next
// raster. VS hides every pulse of its lines. The receiver bench drives these
// pins, and classic_pair06_pulses_test.cpp compares page 06 with the board.
struct GaPulse { int offset, width; };
struct PageLine { bool vs; int count; GaPulse pulse[3]; };
static inline PageLine page_line(const PulsePage& p,int f) {
    PageLine line{f>=(p.primary==6 ? 2 : 1) && f<=5,0,{}};
    const bool band=f>=151 && f<151+p.lines;
    if(!band || p.band>=0) line.pulse[line.count++]={0,ga_width(band && p.band ? p.band : p.primary)};
    for(int k=0;band && k<p.extras;k++) line.pulse[line.count++]={(k ? 29 : 16)*64,ga_width(p.extra)};
    return line;
}
static const PulsePage kPulse[] = {
    {1, 6, 1, 4, 0, 64, {
        0.1, -3, -5.4, -5.9, -6.6, -6.4, -6.4, -6.3, -6.2, -6.3, -6.2, -6.2, -6.2, -6.3, -6.2, -6.2, -6.3,
        -6.1, -6.3, -6.2, -6.2, -6.2, -6.4, -6.2, -6.3, -6.3, -6.3, -6.3, -6.3, -6.3, -6.4, -6.4, -6.4, -3.4,
        -1.1, -0.2, 0.3, 0.3, 0.2, 0.1, 0.1, -0.1, 0, -0.1, -0.1, 0, -0.1, -0.1, -0.1, -0.2, -0.1,
        -0.2, -0.2, -0.2, -0.1, -0.1, -0.3, 0.1, 0, -0.1, -0.1, 0, 0, -0.1, -0.1, 0, 0.1, 0}}, // IMG_4851
    {2, 5, 1, 3, 0, 64, {
        0, 0.1, 0, 0, 0, 0, 0, 0, 0.2, 0.1, 0.1, 0.2, 0.3, 0.1, 0.2, 0.2, 0.1,
        0.2, 0.2, 0, 0.3, 0.2, 0.3, 0.3, 0.3, 0.2, 0.3, 0.2, 0.3, 0.3, 0.2, 0.2, 0.2, 0.2,
        0.2, 0.2, 0.2, 0.1, 0.1, 0.1, 0, 0.1, 0.1, 0.1, 0.1, -0.1, -0.1, 0, 0, 0.1, 0.1,
        0.3, 0.3, 0.1, 0.2, 0, 0.2, 0.3, 0.3, 0.3, 0.2, 0.1, 0.1, 0.1, 0, 0.1, 0.1, 0.2}}, // IMG_4852
    {3, 4, 1, 3, 0, 64, {
        0, -0.3, -0.5, -0.6, -0.6, -0.7, -0.8, -0.8, -0.8, -0.6, -0.7, -0.7, -0.7, -0.7, -0.9, -0.8, -0.8,
        -0.8, -0.9, -0.8, -1, -1, -1, -1.1, -1, -0.9, -0.9, -0.9, -0.7, -1, -1, -0.9, -1.1, -0.5,
        -0.2, -0.1, -0.1, -0.2, -0.2, -0.2, -0.1, -0.1, 0, 0.1, 0.2, 0.2, 0.2, 0.4, 0.1, 0.2, 0,
        0.2, 0.2, 0.3, 0.2, 0.1, 0.2, 0.2, 0.2, 0.1, 0.2, 0.1, 0.1, 0.1, 0.1, -0.1, 0, -0.1}}, // IMG_4853
    {4, 6, 1, 5, 0, 64, {
        0, -6.8, -11.9, -13.4, -14.8, -14.8, -14.6, -14.8, -14.6, -14.5, -14.5, -14.5, -14.4, -14.5, -14.5, -14.4, -14.8,
        -14.6, -14.5, -14.4, -14.5, -14.5, -14.5, -14.4, -14.6, -14.5, -14.3, -14.5, -14.4, -14.3, -14.5, -14.4, -14.3, -8.3,
        -2.7, -1.2, 0.4, 0.4, 0.2, 0.1, 0, 0, -0.1, -0.2, -0.2, -0.2, -0.2, -0.3, -0.3, -0.3, -0.3,
        -0.3, -0.3, -0.4, -0.4, -0.5, -0.4, -0.2, -0.4, -0.5, -0.5, -0.2, -0.3, -0.2, -0.2, -0.1, 0, -0.2}}, // IMG_4854
    {5, 6, 0, 0, 3, 64, {
        0, -1.3, -3.1, -4.7, -6.6, -8.3, -9.9, -11.9, -13.5, -15.4, -17.1, -18.8, -20.6, -22.3, -24.2, -25.7, -27.2,
        -29.2, -30.8, -32.6, -34.4, -36.2, -38, -39.8, -41.6, -43.3, -45.1, -46.7, -48.3, -50, -51.6, -53.2, -54.6, -45.7,
        -32.8, -22.1, -9.7, -2.4, 0.4, 1.3, 1, 0.9, 0.7, 0.3, 0.3, 0.4, 0.5, 0.3, 0.4, 0.4, 0.4,
        0.3, 0.3, 0.2, 0.2, 0.1, 0.1, 0, 0, 0, -0.1, 0, -0.1, -0.2, -0.1, -0.2, -0.2, -0.1}}, // IMG_4855
    {6, 6, 2, 3, 0, 64, {
        0, 0.1, 0.1, 0, 0.1, 0.1, 0.1, 0.1, 0.1, 0, 0.1, 0.1, 0, 0.1, 0.1, 0, 0.1,
        0.1, 0.1, 0, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0.1, 0, 0.1, 0.2, 0.1, 0.1, 0.2,
        0.1, 0.1, 0.1, 0.1, 0.1, 0, 0.1, 0.1, 0, 0, -0.1, 0, -0.1, -0.1, -0.1, -0.2, -0.1,
        -0.2, -0.2, -0.1, -0.2, -0.2, -0.2, -0.1, -0.1, -0.1, -0.1, 0, 0, -0.1, -0.1, 0, 0.1, -0.1}}, // IMG_4856
    {7, 3, 1, 6, 0, 8, {
        -0.6, -13.4, -29.2, -44.5, -59.8, -64, -64, -65.6, -64.8, -65, -64.9, -64.7, -64.6, -64.3, -64.1, -63.8, -63.5,
        -63.4, -62.9, -62.4, -62.2, -61.8, -61.2, -60.8, -60, -59.5, -59, -58.2, -57.5, -56.6, -56.2, -55, -54.3, -53.3,
        -52.2, -51.1, -49.8, -48.8, -47.8, -46.3, -45, -43.8, -42.5, -41, -39.3, -37.9, -36.1, -34.4, -32.7, -31, -29,
        -27.3, -25.5, -23.7, -21.8, -19.6, -17.4, -15.2, -13.2, -11, -8.4, -6.4, -4.3, -2.6, -1.2, -0.4, 0.1, 0.3}}, // IMG_4857
};
