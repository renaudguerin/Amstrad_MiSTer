#pragma once

// Classic GA40010 S=03 drives CLKEN. S=E0 drives nCLKEN eleven
// 16 MHz steps later. Each step lasts four system clocks.
// The production T80 OUTI fixture checks this against the GA pins.
constexpr unsigned kClassicCharacterClocks = 64;
constexpr unsigned kClassicNClkEnPhase = 44;
