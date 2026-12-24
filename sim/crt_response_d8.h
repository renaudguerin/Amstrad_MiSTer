#pragma once
#include <cmath>

// SHAKER 2.6 D8 measured CTM644 return after missing HSYNC, central ruler.
// HARDWARE VERIFIED [VID-CTM-GAP]: CPC 6128 (CRTC 1) driving a
// CTM644 monitor, SHAKER 2.6 D8 (R2=#FF for #08..#40 lines, so no
// HSYNC), photographs IMG_4599..IMG_4604 of 2026-12-21 in the maintainer's
// capture set crtc1-ctm644-20261221, extraction v1-ctm644-optics-2026-12-21.csv
// (neither redistributed). Each row gives the horizontal position, Mode-2
// dots positive rightward, of the central 440-dot ROM-digit ruler matched by
// normalized correlation, per scanline t of the return. t=0 is the last
// drifted line (paper line 81+gap); t=1 is the first line corrected by the
// first returning HSYNC. t=6 and t=14 fall on blank rasters between rows.
// Registration: about one dot on clean features, more during steep changes;
// not a confidence interval. They replace older glyph-edge estimates of
// the gap end (-19.1, -45.2 and -58.7 dots at 24, 48 and 64 lines), which
// disagree with this ruler by more than their own tolerance.
static constexpr double kBlank = NAN;
struct D8Ruler { int gap; double dots[17]; };
static const D8Ruler kD8Ruler[] = {
    {8, {-7, -6.5, -3.75, -1.75, -1.25, -1.25, kBlank, 0.25, 0.75, 0.25, 0.25, 0.25, 0.5, 0.25, kBlank, 0.25, 0.25}}, // IMG_4599
    {16, {-14.75, -13, -8, -4, -2.5, -2, kBlank, 0.25, 1, 0.5, 0.5, 0.5, 0.75, 0.5, kBlank, 0.25, 0.5}}, // IMG_4600
    {24, {-23.5, -20.75, -14.25, -8.25, -5.25, -4.25, kBlank, -0.5, 0.75, 0.5, 0.5, 0.5, 0.5, 0.5, kBlank, 0, 0}}, // IMG_4601
    {32, {-31, -28.25, -21.25, -15, -10.5, -7.5, kBlank, -1.25, 0.5, 0.75, 1, 1.25, 1.5, 1.25, kBlank, 1, 0.75}}, // IMG_4602
    {48, {-47.25, -44.5, -37.75, -31, -26.25, -22, kBlank, -9.75, -4.75, -2.25, -1, 0, 1.25, 1.5, kBlank, 1.25, 1}}, // IMG_4603
    {64, {-64, -61.5, -54.5, -47.75, -42.75, -38.25, kBlank, -25.5, -19, -13.75, -8.75, -4.75, -2, -0.75, kBlank, 0.5, 0.5}}, // IMG_4604
};
