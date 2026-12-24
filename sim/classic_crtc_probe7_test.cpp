// Disk 7 (scripts/diagnostics/crtc_probe7.asm) against a CPC 6128 with CRTC 1. See
// C1-PROBE-7 in docs/evidence/classic.md. The replay, its options and what passes are in
// classic_row_probe.h.
#include "classic_row_probe.h"
#include <iterator>

namespace {
using namespace row_probe;

// HARDWARE VERIFIED [C1-PROBE-7]: CPC 6128, CRTC 1, 2026-12-24. IMG_5292 is one run of 8
// passes. Every pass gave these values.
constexpr Row kType1[] = {
    {0x00, "O R9=7 C9=6 AT 62",     {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x01, "E R9=7 C9=6 AT 62",     {0x0000, 0x26e}},
    {0x02, "O R9=7 C9=7 AT 62",     {0xffff, 0x26e}},
    {0x03, "E R9=7 C9=7 AT 62",     {0x0000, 0x2b0}, Reading{0x0000, 0x270}},
    {0x04, "O R9=7 C9=6 AT 61",     {0x0000, 0x26e}},
    {0x05, "E R9=6 C9=6 C4 EVEN",   {0x0000, 0x26e}},
    {0x06, "O R9=6 C9=6 C4 EVEN",   {0x0000, 0x2ae}, Reading{0xffff, 0x26e}},
    {0x07, "E R9=6 C9=6 C4 ODD",    {0x0000, 0x2ae}},
    {0x08, "O R9=6 C9=6 C4 ODD",    {0x0000, 0x2ae}},
    {0x09, "O R9=6 C9=5 C4 EVEN",   {0xffff, 0x26a}},
    {0x0a, "E R9=6 C9=4 C4 ODD",    {0x0000, 0x26a}},
    {0x0b, "O R9=6 C9=7 C4 ODD",    {0xffff, 0x26e}},
    {0x0c, "R0=87 ROW END",         {0x0003, 0x29f}, Reading{0x0003, 0x26f}},
    {0x0d, "R0=87 FRAME END R5=0",  {0x0003, 0x270}, Reading{0x0003, 0x26f}},
    {0x0e, "R0=87 FRAME END R5=4",  {0x0003, 0x278}, Reading{0x0003, 0x277}},
    {0x0f, "R0=87 BEFORE R5 LINES", {0x0000, 0x28f}, Reading{0xffff, 0x28f}},
    {0x10, "R5=16 NO R0 WRITE",     {0xffff, 0x290}},
};
static_assert(check(kType1) == 0x243b);
}

int main(int argc, char** argv) {
    return run_pages({{1, std::begin(kType1), std::end(kType1)}}, argc, argv);
}
