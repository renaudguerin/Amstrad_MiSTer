// Disk 5 (scripts/diagnostics/crtc_probe5.asm) against a CPC 6128. See C1-PROBE-5 in
// docs/evidence/classic.md. The replay, its options and what passes are in
// classic_vsync_probe.h.
#include "classic_vsync_probe.h"
#include <iterator>

namespace {
using namespace vsync_probe;
constexpr int kRows = 20;

// Two bytes of BITS, VSYNC at eight characters in a row, the first in bit 7. On rows 0
// to 18 they show the start and the end of the pulse. On row 19 the second byte has one
// read for each position of the R7 write, and the first is not used.
//
// HARDWARE VERIFIED [C1-PROBE-5]: CPC 6128, CRTC 1, 2026-12-23. IMG_5214 and IMG_5215
// are two runs of two passes and show the same 20 rows.
constexpr Row kMeasured[] = {
    {"R0=0  E",              {0x1f, 0xf0, 0}},  // 00
    {"R0=0  O",              {0x3f, 0xe0, 0}},
    {"R0=0  E R8=0",         {0x3f, 0xe0, 0}},
    {"R0=1  E",              {0x1f, 0xf0, 0}},  // 03
    {"R0=1  O",              {0x3f, 0xe0, 0}},
    {"R0=2  E",              {0x0f, 0xf8, 0}},
    {"R0=2  O",              {0x3f, 0xc0, 0}},
    {"R0=3  E",              {0x0f, 0xf0, 0}},  // 07
    {"R0=3  O",              {0x3f, 0xc0, 0}},
    {"R0=0  E R7+33",        {0x1f, 0xf0, 0}},  // 09
    {"R0=0  E R7+34",        {0x1f, 0xff, 0}},
    {"R0=0  E R7+35",        {0x1f, 0xf3, 0}},
    {"R0=0  O R7+33",        {0x3f, 0xff, 0}},
    {"R0=0  O R7+34",        {0x3f, 0xef, 0}},
    {"R0=42 E",              {0x00, 0x1f, 0}},  // 14
    {"R0=43 E",              {0x00, 0x0f, 0}},
    {"R0=43 O",              {0x00, 0x3f, 0}},
    {"R0=63 E",              {0x0f, 0xf0, 0}},  // 17
    {"R0=63 O",              {0x0f, 0xf0, 0}},
    {"R0=63 R7=32 AT 28-35", {0x00, 0x0f, 0}},
};
static_assert(std::size(kMeasured) == kRows);

// CHECK at the end of the page is a weighted sum of every value on it. Both photographs
// read B680, so a wrong digit in the table does not compile.
constexpr unsigned check() {
    unsigned sum = 0;
    for (int i = 0; i < kRows; ++i) {
        const Reading& r = kMeasured[i].cpc;
        sum += (i + 1) * (r.first + 3 * r.second + 7 * r.changes);
    }
    return sum & 0xffff;
}
static_assert(check() == 0xb680);

// The 13 rows where the RTL differs from the CPC, with what it gives. Correct the RTL,
// not this list, and delete the rows that become right.
constexpr Known kKnown[] = {
    {0, {0x3f, 0xc0, 0}},  {1, {0x3f, 0xc0, 0}},  {2, {0x3f, 0xc0, 0}},
    {3, {0x1f, 0xe0, 0}},  {4, {0x3f, 0xc0, 0}},  {5, {0x1f, 0xe0, 0}},
    {9, {0x3f, 0xdf, 0}},  {10, {0x3f, 0xcf, 0}}, {11, {0x3f, 0xc7, 0}},
    {12, {0x3f, 0xdf, 0}}, {13, {0x3f, 0xcf, 0}},
    {14, {0x00, 0x3f, 0}}, {19, {0x00, 0x07, 0}},
};
// Every row makes eight runs.
constexpr Disk kDisk{kMeasured, kRows, kKnown, std::size(kKnown), kRows, false};
}

int main(int argc, char** argv) { return run_disk(kDisk, argc, argv); }
