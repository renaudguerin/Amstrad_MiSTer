# Roadmap

The two original goals of this rewrite — cycle-accurate classic CPC timing (CRTC 0 and 1, Gate Array, FDC) and full Amstrad Plus / GX4000 support — are complete, with no known compatibility issues in real software.

## Current focus

- **Upstream adoption:** Bring this unified CPC, Plus and GX4000 core to the official [MiSTer-devel/Amstrad_MiSTer](https://github.com/MiSTer-devel/Amstrad_MiSTer) repository so everyone gets it through `update_all`.
- **MiSTer Main integration:** Contribute native support for saving `.SNA` snapshots and creating blank `.DSK` images to upstream MiSTer Main (currently available in an optional test build).
- **CTM-644 monitor simulation:** Refine horizontal recovery and vertical loss-of-lock behaviour in the experimental CTM-644 video sync mode, and tune the companion HDMI presets.

## Future work

- **More monitor simulations:** Model additional Amstrad CRT monitors (such as the GT-65 green screen or CM-14) with dedicated sync-response profiles and photo-based HDMI presets alongside the CTM-644.
- **CRTC 2 (Motorola MC6845) and CRTC 4 (Amstrad 40226):** Measure physical machines when hardware becomes available to verify interlace, vertical adjustment and mid-frame edge cases beyond published references.
- **Additional expansions:** Explore community-requested hardware such as M4 Board support (which will also require MiSTer Main / network integration).
