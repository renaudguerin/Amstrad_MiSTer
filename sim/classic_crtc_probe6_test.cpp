// Disk 6 (scripts/diagnostics/crtc_probe6.asm) against a CPC 664 (CRTC 0) and a CPC 6128
// (CRTC 1). See C0-PROBE-6 and C1-PROBE-6 in docs/evidence/classic.md. The replay, its
// options and what passes are in classic_row_probe.h.
#include "classic_row_probe.h"
#include <iterator>

namespace {
using namespace row_probe;

// HARDWARE VERIFIED [C0-PROBE-6]: CPC 664, CRTC 0, 2026-12-24. IMG_5272 and IMG_5273 are
// two runs of 16 passes. Every pass gave these values.
constexpr Row kType0[] = {
    {0x0, "E R9=6 AT 1",           {0x0000, 0x150}},
    {0x1, "E R9=6 AT 2",           {0x0000, 0x168}},
    {0x2, "O R9=5 AT 1",           {0x0000, 0x168}},
    {0x3, "O R9=5 AFTER IVM AT 1", {0x0000, 0x168}},
    {0x4, "O R9=5 AFTER IVM AT 2", {0x0000, 0x168}},
    {0x5, "E R9=7 AT 1",           {0x0000, 0x148}},
    {0x6, "E R9=7 AFTER IVM AT 1", {0x0000, 0x148}},
    {0x7, "R2=60 14-15 AT 58",     {0x0000, 0x138}},
    {0x8, "R2=60 14-15 AT 59",     {0x0001, 0x138}},
    {0x9, "R2=59 13-15 AT 58",     {0x0001, 0x138}},
    {0xa, "R2=59 14-15 AT 58",     {0x0000, 0x138}},
    {0xb, "R2=59 R3=14",           {0x0000, 0x138}},
    {0xc, "R2=46 15-14 AT 60",     {0x0000, 0x138}},
    {0xd, "R2=46 R3=15",           {0x0001, 0x138}},
};

// HARDWARE VERIFIED [C1-PROBE-6]: CPC 6128, CRTC 1, 2026-12-24. IMG_5265 to IMG_5267 are
// three runs of 16 passes. Row 00 alternates between two values, one for each field. The
// page does not name the field. Rows 01 and 02 make the same write in a chosen one.
constexpr Row kType1[] = {
    {0x0, "R8=3 AT 62, one field", {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x0, "R8=3 AT 62, the other", {0x0000, 0x26e}},
    {0x1, "O R8=3 AT 62",          {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x2, "E R8=3 AT 62",          {0x0000, 0x26e}},
    {0x3, "O R8=3 AT 63",          {0xffff, 0x270}},
    {0x4, "E R8=3 AT 63",          {0x3fff, 0x272}},
    {0x5, "R0=87 AT 22.63",        {0x0001, 0x26f}},  // And kEarly05, below.
    {0x6, "O R0=87 AT 23.63",      {0x0003, 0x29f}, Reading{0x0003, 0x26f}},
    {0x7, "E R0=87 AT 23.63",      {0x0003, 0x29f}, Reading{0x0003, 0x26f}},
    {0x8, "O R0=87 AT 23.62",      {0x0001, 0x271}},
    {0x9, "O R0=87 AT 24.0",       {0x0003, 0x270}},
};
// Passes 1 to 4 and 6 of the first run after power-on gave this on row 05. The other 11
// passes and both later runs gave the value in the table, and only that one is accepted.
constexpr Reading kEarly05{0x0000, 0x271};

constexpr unsigned check1(const Varying& row00, const Varying& row05) {
    Sum sum;
    sum.row(row00);
    for (const Row& r : kType1) if (r.number) sum.row(r.number == 5 ? row05 : Varying{r.cpc, {0, 0}, 0});
    return sum.total;
}
constexpr Reading kOne = kType1[0].cpc, kOther = kType1[1].cpc, kStable05 = kType1[6].cpc;
static_assert(check(kType0) == 0xab92);                                                   // IMG_5272, 5273
static_assert(check1({kOther, kOne, 0x3e00}, {kEarly05, kStable05, 0x0bff}) == 0x78e6);  // IMG_5265
static_assert(check1({kOne, kOther, 0x41ff}, {kStable05, {0, 0}, 0}) == 0xb1d3);         // IMG_5266
static_assert(check1({kOther, kOne, 0x3e00}, {kStable05, {0, 0}, 0}) == 0x6a12);         // IMG_5267
}

int main(int argc, char** argv) {
    return run_pages({{0, std::begin(kType0), std::end(kType0)}, {1, std::begin(kType1), std::end(kType1)}},
                     argc, argv);
}
