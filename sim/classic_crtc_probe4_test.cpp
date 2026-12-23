// Disk 4 (scripts/diagnostics/crtc_probe4.asm) against a CPC 6128. See C1-PROBE-4 in
// docs/evidence/classic.md. The replay, its options and what passes are in
// classic_vsync_probe.h.
#include "classic_vsync_probe.h"
#include <iterator>

namespace {
using namespace vsync_probe;
constexpr int kRows = 29;

// The first value is READS, VSYNC on rows 30 to 37, one bit each. Rows 10 to 28 take
// none: the page prints "--" and the program stores 0. The second is MASK, 16 samples
// 32 us apart from line 75.
//
// HARDWARE VERIFIED [C1-PROBE-4]: CPC 6128, CRTC 1, 2026-12-23. IMG_5212 and IMG_5213
// are two runs of two passes and show the same 29 rows.
constexpr Row kMeasured[] = {
    {"GAP   E R7=34 IN A,(C)", {0xfc, 0x0000, 0}},  // 00
    {"GAP   E R7=34 INI",      {0xfc, 0x0000, 0}},
    {"GAP   E R7=34 IN A,(n)", {0xfc, 0x0000, 0}},
    {"REF   E R7=35 IN A,(C)", {0xfc, 0x0000, 0}},  // 03
    {"REF   E R7=35 INI",      {0xfc, 0x0000, 0}},
    {"REF   E R7=35 IN A,(n)", {0xfc, 0x0000, 0}},
    {"END   E NO MATCH",       {0xfc, 0x0000, 0}},  // 06
    {"CONT  E R8=0 R7=34",     {0xf8, 0x0000, 0}},
    {"REF   E R8=0 R7=35",     {0xff, 0xfff0, 0}},
    {"GAP   O R7=34",          {0xf8, 0x0000, 0}},
    {"START E R8=0 ON 29",     {0, 0xff00, 0}},     // 10
    {"START E R8=0 ON 30",     {0, 0xff00, 0}},
    {"START E R8=0 ON 31",     {0, 0x0000, 0}},
    {"START O R8=0 ON 29",     {0, 0xff00, 0}},     // 13
    {"START O R8=0 ON 30",     {0, 0xff00, 0}},
    {"START O R8=0 ON 31",     {0, 0xff00, 0}},
    {"CUT   E R8=0 ON 33",     {0, 0x0000, 0}},     // 16
    {"CUT   E R8=0 ON 34",     {0, 0x0000, 0}},
    {"CUT   E R8=0 ON 35",     {0, 0x0000, 0}},
    {"CUT   O R8=0 ON 34",     {0, 0x0000, 0}},
    {"LATE  E R7=32 ON 32",    {0, 0x0000, 0}},     // 20
    {"LATE  E R7=33 ON 33",    {0, 0x0000, 0}},
    {"LATE  E R7=34 ON 34",    {0, 0x0000, 0}},
    {"LATE  E R7=35 ON 35",    {0, 0x0000, 0}},
    {"R0=63 R7=32 AT C0=30",   {0, 0x0000, 0}},     // 24
    {"R0=63 R7=32 AT C0=31",   {0, 0x0000, 0}},
    {"R0=63 R7=32 AT C0=32",   {0, 0xffff, 0}},
    {"R0=63 R7=32 AT C0=33",   {0, 0xffff, 0}},
    {"R0=63 R7=32 AT C0=34",   {0, 0xffff, 0}},
};
static_assert(std::size(kMeasured) == kRows);

// The page ends with CHECK, a weighted sum of every value on it. Both photographs read
// EAAA, so a wrong digit in the table does not compile.
constexpr unsigned check() {
    unsigned sum = 0;
    for (int i = 0; i < kRows; ++i) {
        const Reading& r = kMeasured[i].cpc;
        sum += (i + 1) * (r.first + (r.second >> 8) + 3 * (r.second & 0xff) + 7 * r.changes);
    }
    return sum & 0xffff;
}
static_assert(check() == 0xeaaa);

// The 22 rows where the RTL differs from the CPC, with what it gives. Correct the RTL,
// not this list, and delete the rows that become right.
constexpr Known kKnown[] = {
    {0, {0xff, 0xffe0, 0}},  {1, {0xff, 0xffe0, 0}},  {2, {0xff, 0xffe0, 0}},
    {3, {0xf7, 0xfff0, 0}},  {4, {0xf7, 0xfff0, 0}},  {5, {0xf7, 0xfff0, 0}},
    {6, {0xf0, 0x0000, 0}},  {7, {0xff, 0xffe0, 0}},  {8, {0xf7, 0xfff0, 0}},
    {9, {0xff, 0xffe0, 0}},
    {10, {0, 0xfe00, 0}},    {11, {0, 0x0000, 0}},    {12, {0, 0xfe00, 0}},
    {13, {0, 0xfe00, 0}},    {14, {0, 0xfe00, 0}},    {15, {0, 0xfe00, 0}},
    {16, {0, 0xffe0, 0}},    {18, {0, 0xffe0, 0}},    {19, {0, 0xffe0, 0}},
    {22, {0, 0xffe0, 0}},    {23, {0, 0xfff0, 0}},
    {26, {0, 0x0000, 0}},
};
// Rows 0 to 9 make eight runs.
constexpr Disk kDisk{kMeasured, kRows, kKnown, std::size(kKnown), 10, true};
}

int main(int argc, char** argv) { return run_disk(kDisk, argc, argv); }
