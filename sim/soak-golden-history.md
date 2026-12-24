# CRTC soak golden hash

The fixed seed randomized CRTC soak uses this current expected hash:

| Hash | Set on | Scope |
|---|---|---|
| `0xb515ef481002966d` | 2026-12-24 | Type 1 [row end on entering IVM](../docs/evidence/classic.md#c1-ivm-stage-a-line-end), CPC 6128 disks 3, 6 and 7. The first difference is at character 39, where C4 no longer steps because C9 bit 0 differs from the frame parity. Type 0 is unchanged. See counts below for this and the two changes before it. |
| `0x1296bc3c5a49668d` | 2026-12-24 | Type 1 [C0 at a frame end under a held R0](../docs/evidence/classic.md#c1-held-rollover), CPC 6128 disk 7. The first difference is at character 130921, where C0 returns to 0 on a new frame although OUTI holds an R0 that would keep it counting. Type 0 is unchanged. |
| `0x05500fe071c25a75` | 2026-12-24 | Type 1 [C9 at a row end under a held R0](../docs/evidence/classic.md#c1-held-rollover), CPC 6128 disks 6 and 7. The first difference is at character 3896, where C9 goes from 3 to 4 instead of 0 because OUTI holds an R0 that keeps C0 counting. Type 0 is unchanged. |
| `0xe96423ee4c776c81` | 2026-12-24 | Type 0 [adjustment](../docs/evidence/classic.md#c0-ivm-odd-r9-entry) and [held R3 at a collision](../docs/evidence/classic.md#c0-r3-restart). Against `9d866399` every difference starts with a held R3 at the old width on C0=R2. See counts below. Native and common-image hashes agree. |
| `0x06f2c8457a076c81` | 2026-12-23 | Type 1 [VSYNC start and duration](../docs/evidence/classic.md#c1-probe-5) and [matches during a pulse](../docs/evidence/classic.md#c1-probe-4). With common v3 images from `e7060302`, Type 1 differs on 3,362,724 clocks. VSYNC differs on 631,900 clocks, logical VSYNC on 631,965 and the snapshot width counter on 3,089,958. These overlap. All Type 0 outputs, other Type 1 outputs and 29,890 CPU reads agree. The common-image hash is `0x05ebea1794876c81`. The native run restores its own VSYNC and width fields. |
| `0x620c9ad8c3076c81` | 2026-12-23 | Disk 3 V1/V2 and SHAKER AP. [Type 0](../docs/evidence/classic.md#c0-r6-char) changes paper at the next character and [Type 1](../docs/evidence/classic.md#c1-r6-live) before the next even byte. Against `2128ed29` only DE differs, for 1,656 clocks in 55 intervals on Type 0 and 7,911 clocks in 205 intervals on Type 1. All start with an R6 write. No CURSOR or CPU read change in this run. Common and native restore images give the same hash. |
| `0x80955d7056c76c81` | 2026-12-23 | CPC 6128 disk 3. The [address source](../docs/evidence/classic.md#c1-ma-source) changes MA and CURSOR, [R6 equality](../docs/evidence/classic.md#c1-held-rollover) changes status bit 5, and the [midpoint](../docs/evidence/classic.md#c1-mid-vsync-r8) changes VSYNC and its two snapshot fields. Against `2d929dc5` with common restore images, Type 0 keeps its previous differences and Type 1 differs on 4,861,586 clocks. Per-output difference counts and digests match the separate changes. Common-image hash `0x167813255e34ae81`. |
| `0x8376443cdde55219` | 2026-12-23 | Type 0 [line parity](../docs/evidence/classic.md#c0-ivm-parity-seed) and [additional line](../docs/evidence/classic.md#c0-add-line-decision), CPC 664 disk 3. Against `2d929dc5` the common-image hash is `0x42976ca4186cb419`. All 192 intervals begin at differences seen in the individual changes. 159 start at an R9 parity change on a doubled odd row and 31 at frame completion. Two first appear on MA after a register-only load that retains the saved address, at characters 504705 and 908525. Type 1 and all CPU reads match. |
| `0x75092ab39aefa181` | 2026-12-23 | [Type 1 release with R1 above R0 in IVM](../docs/evidence/classic.md#c1-ma-source). Native and common-image hashes agree. |
| `0xe00d8e67d9567aa9` | 2026-12-23 | [Type 1 MA source](../docs/evidence/classic.md#c1-ma-source) and [held RFD reload](../docs/evidence/classic.md#c1-rfd-parity). Native and common-image hashes agree. |
| `0xd8f55a05e2bc8149` | 2026-12-23 | [Type 0 byte masks and close](../docs/evidence/classic.md#c0-r6-write-aperture), [Type 1 held R1, R6 and status](../docs/evidence/classic.md#c1-held-rollover). Native and common-image hashes agree. |
| `0xaf94b107e8fc8149` | 2026-12-23 | [Type 0 address parity after IVM exit](../docs/evidence/classic.md#c0-ivm-odd-r9-exit), French §19.8.1 p.221. Against `cecfc26e` only RA bit 0 differs, on 40,704 clocks counted on either side of the edge. All 17 intervals begin with W9 on an odd row after exit, ten at +1 and seven at +9. The first starts at clock 1,220,353 with C4/C9/C0=1/1/199. R9=24 now leaves RA at 3 instead of moving it to 2. All 29,890 reads and snapshot ports agree. Reference and native saves give the same hash. Simplifying the line history matched `41a12f5c` before and after all 309,180,418 clocks. |
| `0xbf25e5ec9d150149` | 2026-12-23 | [Type 0 opening and stop](../docs/evidence/classic.md#c0-line-end-compare), [odd-R9 match](../docs/evidence/classic.md#c0-ivm-odd-r9-entry), [Type 1 rollover](../docs/evidence/classic.md#c1-held-rollover) and [live parity](../docs/evidence/classic.md#c1-ivm-stage-a-line-end). Counts below use common inputs. |
| `0x08f2d9c0a7729865` | 2026-12-23 | [Type 0 whole-line taps](../docs/evidence/classic.md#c0-vsync-pin-delay), [Type 1 live MID](../docs/evidence/classic.md#c1-mid-vsync-r8) and [field parity](../docs/evidence/classic.md#crtc-field). Compared with `2ef253c9` on both sides of every clock. Both sides give the same counts below. Native saves use the new chip's own history. |
| `0xda0f5c2159129865` | 2026-12-23 | [HSYNC sampling and held R3](../docs/evidence/classic.md#crtc-hs-window). Against `0e3eb691`, Type 0/1 differed on 145,792/95,623 clocks of HSYNC and its snapshot, 221,184/288,192 of C3, 0/643 of restart and 2,769/2,782 one-clock R3 stores. Every C3 divergence followed a difference in HSYNC at CLKEN. All other observations, including 29,890 CPU reads, matched. Moving the sequencers into the engines matched `72fb2718` on all 309,180,418 clocks with the same seed and projection. |
| `0xfdafabc744129865` | 2026-12-23 | [Classic Gate Array timing](README.md#comparing-classic-crtc-revisions). Move nCLKEN from phase 32 to phase 44 of 64. The production GA40010 with T80 releases OUTI at phase 33 before nCLKEN. With only the enable phase changed, the first difference was Type 0 DE at character 478 phase 33, low to high. At phase 44 the same stimulus matched `9ed85740` over all 309,180,418 clocks and 29,890 reads. RTL and observed ports are unchanged. |
| `0xc1dc7efa1f129865` | 2026-12-23 | [Board timing and snapshot replay](README.md#comparing-classic-crtc-revisions). Same output comparison and RTL. Added repeated data writes 4–7 characters apart and v3 replay from the reference. Every load now follows reset on CLKEN. Lockstep against `9ed85740` matched all 154,579,297 clocks and 14,902 reads on Type 0 and 154,601,121 clocks and 14,988 reads on Type 1. Inverting restored HCC bit 0 in a temporary model failed on the first clock after the first v3 apply, Type 0 character 5 phase 1. |
| `0x8841e4b0e61215a3` | 2026-12-23 | [Observable comparison](README.md#comparing-classic-crtc-revisions). New stimulus and projection, unchanged RTL. The previous bench reproduced `0x67947153c09553b2` on `9ed85740` over 2,845,246 character samples. Replaying the new driver in lockstep against that commit found zero differences over 149,352,353 system clocks and 15,200 CPU reads on Type 0, 149,817,313 clocks and 15,019 reads on Type 1. A temporary inversion of DO bit 0 only during selected reads away from CLKEN left the old hash unchanged. Lockstep caught it on Type 0 at character 327, phase 9. |
| `0x67947153c09553b2` | 2026-12-22 | The CRTC0 and CRTC1 changes below together. They were made on separate branches, so each of their hashes lacks the other type's changes. |
| `0xedfeeb7d4f5b0c8d` | 2026-12-22 | Projection only: CRTC0 no longer keeps "R5 was 0 at C0=2", and the flop leaves the sampled state. The previous RTL with that one `mix` line dropped gives this hash. |
| `0x4a3071c63356b260` | 2026-12-22 | The one-line VSYNC delay of CRTC0 in IVM takes the R9 parity of the row and the R7 written by the write that starts the pulse (French ACCC v1.11 §19.5.2 p.207). It took both from the registers before the write. |
| `0xb20f2a77386a48f9` | 2026-12-22 | CRTC0 derives ParityC9 from ParityFrame, C4 and the R9 parity of the row (French ACCC v1.11 §19.5.2 pp.206-208). IVM with even R9 now changes rasters every frame (§19.3.2.2 p.201), and CPC 664 probe batch Q13 with R9=6 to 5 becomes right. The R9 parity of the row joins the sampled state. |
| `0xf7e5746a9cd3c2e3` | 2026-12-22 | CPC 664 probe batch Q6 and Q12. The CRTC0 line mode follows R8 during C0=0, one formula gives the C9 limit in and around IVM, and R8 bit 0 at C0=2 decides the additional interlace line. Five history flops leave the sampled state and two join it. |
| `0x08cd796c8e6c37dd` | 2026-12-22 | CPC 664 probe batch Q4, Q5 and Q14. CRTC0 compares Last Line on additional lines too, then C9+1=R5, then C9=R9. The flop that remembered C4 leaving R4 is gone from the sampled state. |
| `0xabf41d3705214ad7` | 2026-12-22 | CPC 664 probe batch Q7. CRTC0 starts and counts VSYNC at line starts and delays only the pin in interlace. The four flops of the delayed copy join the sampled state. |
| `0x7601d37b05f341e8` | 2026-12-22 | CRTC0 decides the C4=R7 VSYNC with C0>=2 at the line end, and a blocked match uses up the VSYNC permission on row entry in both fields (French ACCC v1.11 §13.2.2 p.107, §16.4.1.2 p.170). Two history flops are gone. Replaying the soak stimulus against `0xe091e33d9e3a7679` gives no differing character. The count was taken before the R4 store of `0x9dbc3b557fd66e1f` was in the base. The hash changes because it no longer contains the two flops. Lockstep differs only on a line whose C0 wraps past 255, and in an even field when R0 lengthens the C4=R7 line after a line of one or two characters. Neither is measured. |
| `0xe091e33d9e3a7679` | 2026-12-22 | CRTC0 calculates one next C9 at C0=R0 and compares it with R5 (French ACCC v1.11 §11.2.2 pp.82-83, §11.3 p.87, §13.2.4 p.108). Last Line and armed adjustment are one flop each, and Last Line shares the live C9 target. Replaying the soak stimulus against `0x0137b01f354dd051` gives 128 differing characters in 2,845,088, all on type 0. The count was taken before the R4 store of `0x9dbc3b557fd66e1f` was in the base. They belong to the cases listed as open under C0-LINE-END-COMPARE, follow C0 wrapping from 255, or follow a register load, after which the line-end comparisons are made again (CRTC-SNA-LATCHES). The sampled state also changes. |
| `0x0137b01f354dd051` | 2026-12-22 | CRTC0 latches the IVM mode once per line, from R8 when C0 returns to 0, for the C9 comparison and the address (French ACCC v1.11 §19.8.1 p.220). R8 written during C0=0 now applies from the next line, which is unmeasured. The C0=0 comparison of the first doubled line uses the parity and toggle of that line, where it used those of the line before. Replaying the soak stimulus against `0xf11502070cc18202` gives 891 differing characters in 2,845,088, all on type 0. The count was taken before the R4 store of `0x9dbc3b557fd66e1f` was in the base. In lockstep at board write phases every difference follows one of these cases or C0 wrapping from 255. |
| `0x5549eb4c3354c595` | 2026-12-22 | CRTC1 no longer restarts C5 on a C4=R4, C9=R9 match during adjustment with R5>0 (French ACCC v1.11 §11.2.4 p.85). The projection loses `adj_entry_row_pending`, which is gone. The previous engine gives `0x5d972ecfdccdd9a8` with this projection. |
| `0xd133c2e0cc0f345b` | 2026-12-22 | CRTC1 ends the frame when a line ends with C4=R4, C9=R9 and R5=0, also during adjustment (French ACCC v1.11 §11.3.2 p.87), measured on a CPC 6128 with probe Q9 and Q11. The moment when R5 became 0 no longer matters. |
| `0xb14fb8196f5316dd` | 2026-12-22 | CRTC1 starts VSYNC at the half-line only while R8 is 1 or 3 (French ACCC v1.11 §19.7.2 p.219), measured on a CPC 6128 with probe Q10. With R8=0 it no longer follows the field left by an earlier interlace frame. |
| `0xffebdbd37fd2b976` | 2026-12-22 | CRTC1 interlace additional line continues the ordinary C9/C4 count (French ACCC v1.11 §19.6.2 p.217) instead of forcing a C4 step whenever R5 divides R9+1. |
| `0x9dbc3b557fd66e1f` | 2026-12-22 | `rtl/CRTC.v` owns the CRTC0 R4 store at the end of the write strobe, which the motherboard used to apply outside the module. The bench drives the pins directly, so its R4 writes now follow the rule too. With the old motherboard logic placed around the previous CRTC and the same bus traffic, both versions hash to `0xdb77b987dddb49e5` over 2,870,616 characters (without `register_write_d`, and with DO sampled outside writes only). |
| `0xf11502070cc18202` | 2026-12-22 | CRTC1 samples C0=R0, C4=R4 with C9=R9, and R5=0 at the start of the character, in place of four pending-write flops (French ACCC v1.11 §11.2.4 p.85, §11.6 pp.89-90, §13.7.1.2 p.126). Replaying the soak stimulus against `0x717199532f9b8cfe` gives 6 differing characters in 2,845,088, each an R5 write on the CLKEN edge itself during adjustment. The board stores no write on that edge. Lockstep at board write phases shows no difference. |
| `0x717199532f9b8cfe` | 2026-12-22 | Types 0 and 1 share one VSYNC line counter, and the type 1 countdown is removed. Replaying the soak stimulus against `0xc01815435dca6846` gives 6 differing characters in 2,845,088. In each the soak switches the CRTC type during a pulse, and only the end of that pulse moves. The core changes the type under reset. Lockstep at board write phases shows no difference on either type. |
| `0xc01815435dca6846` | 2026-12-22 | CRTC0 compares C0 with the live R0. The kept C0=R0 match and the extra C0=1 character on an R0 write at CLKEN are gone. Only an R0 write stored on CLKEN, or between nCLKEN and CLKEN, differs. The board holds such writes until the clock after CLKEN, so a late write still cannot cancel the line end (French ACCC v1.11 §13.6.1 p.124). A lockstep run at board write phases shows no difference. |
| `0xa8a65bf1749f8af4` | 2026-12-21 | CPC 6128 CRTC1 hardware batch (`B6C1`, `ARM2`/`ARM3`, `RFDTEST`): removes `r7_raster_carry` nonterminal R7 inhibition (French ACCC v1.11 §16.4.2 p.171), simplifies progressive `R5=0` adjustment retirement to `(\|c5) \|\| (hcc_last && crtc1_adj_end)` (§11.3.2 p.87), and latches RFD parity save-suppression at arm time (`(rfd_arm \| rfd_r0_arm) & ~parity_frame`, §11.6.1–11.6.2 pp.90–91). |
| `0x63ef653253c464b1` | 2026-12-20 | CPC 664 Z9/Z9V. CRTC0 tracks R9 changes from the start of the raster. Excluding only the three R9/IVM history samples gives `0x8538f0d39bf03b6f` before and after. The original programs exercise the visible difference. |
| `0x85cba2e812d01333` | 2026-12-20 | CPC 664 Z1 allows a same-line R4 rematch during CRTC0 adjustment. Removing only the `type0_adj_r4_broken` sample on `8457336c` gives the same hash. The fixed seed misses this transition, covered by t16n2 and classic-r4-rematch-test. |
| `0x5a2081114074b022` | 2026-12-14 | Projection only: `type0_r6_zero_origin_border` was removed as dead state and left the sampled set. `0x3a4ec71094c8bb51`'s RTL with that one `mix` line dropped gives this hash, so DE behaviour is unchanged. |
| `0x3a4ec71094c8bb51` | 2026-12-14 | CRTC0 R6=0 first-line conflict masks DE on the first half of each character (`!de_second_half`) and leaves `vde`/`vde_r` high until `C0=R1` closes display (French ACCC v1.11 §18.3.2 p.191; SHAKER AP `009C` 40 dashes, B7 `01BC`, AP `009D`/`009F`). Replaces the `vde`/`vde_r` half-character toggle (so unmeasured off-seam `C4=C9=0` landings keep their prior vertical gate) and removes the Gate Array `DISPEN_SAMPLE_NEXT` override. With R8 skew 1 or 2 the skewed taps sample the unmasked second half, so the conflict line now displays up to `C0=R1` (previously border; both unmeasured). |
| `0xc43d0355e0489d2f` | 2026-12-12 | Type 1 cancels an unissued HSYNC start when R3 width is zero (SHAKER BI `01E2`, French ACCC v1.11 §14.5.4.3 p.142). The pending bit first clears at zero-based sample 223,750. At 224,374 restoring width 8 with C0=5 and R2=195 no longer starts a pulse. Across 2,845,088 samples only 20 HSYNC pin values change, including a pulse realigned to a fresh R2 match at 716,830. Other pins and the projection are unchanged. |
| `0x55f5f7eef0be785f` | 2026-11-26 | CRTC0 uses the live adjusted odd R9 target on the departing ordinary IVM raster (SHAKER B1 `013A`/inherited `03ED`). The first saved VMA changes at zero-based sample 186,669, where R9=3 and outgoing RA=4. At sample 186,674 the next raster is C4/C9=2/0 instead of 1/3, with MA=2 instead of 16383. The projection and 2,845,088-sample count are unchanged. |
| `0x0ad6b1feb4ad39a2` | 2026-11-26 | CRTC0 captures the first video address owner at the actual raster rollover (SHAKER B1 `010C/0119/0182`, French ACCC §19.8.1 pp.220–221). The old projection yields `0xfaaf3f167d8f6ca0`. The new projection includes the address owner, which persists through the first character even if R0 freezes C0. |
| `0x8537bd9e65d4fc14` | 2026-11-26 | CRTC0 ordinary terminal R9 row step (SHAKER E `0403/0404`, French ACCC §10.3.1.2 pp.76–77). The previous projection first differs at zero-based sample 1,332,459. A terminal R9 write at C0=R0=3 advances C4 from 39 to 40 while C9 continues from 3 to 4. The new projection samples both strobe history and pending row ownership. |
| `0xc562452fcee0d70b` | 2026-11-26 | CRTC0 progressive off-strobe R7.JIT pin onset (SHAKER DT `02EC/02ED`, French ACCC §16.2.1 pp.161–162). In the prior projection, only the published VSYNC pin changes at seven CLKEN samples, first at 54,225 (C0=22, C4/C9=0/0). The new projection also samples the pending publication latch. |
| `0xcd159e582e4f3e12` | 2026-11-26 | Combined paired odd-R9/IVM entry and CRTC0 late R3 terminal restart (SHAKER DH, French ACCC §15.3.3 p.151). The late restart retains C3l across CCLK and expires at the new terminal width if its raw pin is still low. |
| `0xcdadadb1e6b70a2e` | 2026-11-26 | CRTC0 paired odd-R9/IVM entry (SHAKER B1 R9E57). At sample 1,598,046 the first raster after an even entry compares raw C9=1, advancing C4 and resetting C9 where the former IVM comparison continued. The projection also samples the three pending-comparison latches. |
| `0xfc229b889c5013ce` | 2026-11-26 | CRTC0 frozen-origin R6 border hold (SHAKER BU `021B`). The earlier pin and state projection matches `0x0bd50d6b801e1607`. The new hash includes the ownership state; the directed pin test covers both restore orders. |
| `0x0bd50d6b801e1607` | 2026-11-26 | CRTC0 selects the incoming progressive phase at the committed origin (French ACCC §19.7.2 p.219, SHAKER B1). At sample 125,462 the departing field flag remains high while `R8=0`. The corrected path asserts raw VSYNC at the origin and latches the line phase. The sampled counters and input mode agree throughout. |
| `0x8155f94fb1bf9cd7` | 2026-11-26 | CRTC0 resumes a newly entered R0=0 adjustment with the ordinary C9+1 versus R5 comparison (French ACCC §13.2.6 p.110, SHAKER A7). The fixed-seed soak first changes the obsolete short-line latch at sample 2 while all sampled pins remain identical. |
| `0x1238e17cd6ec9d3a` | 2026-11-26 | Type1 carries the outgoing C4=R6=0 equality through an actual frame origin (French ACCC §18.2.3 p.190, SHAKER 039C–039F). The first state change is the open sticky gate with DE still low. The first sampled pin change is DE reopening when R6 is rewritten unequal. |
| `0x6e49dbfaaa09912a` | 2026-11-26 | Type0 compares elapsed VSYNC lines against live R3h (SHAKER 02EA, French ACCC §14.2 p.133). The first difference is a pulse at C3h=15 wrapping with live R3h=5 where the previous loaded width expired. |
| `0xc16b325bacbe0cab` | 2026-11-26 | Combined CRTC0 03FA and 02DD fixes with CRTC1 03FC. The soak also samples the pending first adjustment row in CRTC1. |
| `0xb344ce3e9c337d99` | 2026-11-26 | Standalone CRTC1 deferred first adjustment row (SHAKER 03FC, French ACCC v1.11 §11.2.4 p.85) with the earlier soak projection. |
| `0xdbb46a42dd22fd14` | 2026-11-26 | Combined CRTC0 odd-R9 IVM entry parity (SHAKER 02DD) and ordinary R5 adjustment exit (SHAKER 03FA). |
| `0x7248cd9cba31b96b` | 2026-11-26 | CRTC0 ordinary adjustment entry ends when the R9 rollover produces C9=0 and R5 has been cleared (SHAKER 03FA). |
| `0x4ee3a069c36fb412` | 2026-11-26 | CRTC0 odd-R9 IVM entry seeds C9 parity from the current C4 and frame parity on ordinary rows (SHAKER 02DD, French ACCC §19.5.2 pp.206,208). |
| `0x8860eabba62aca89` | 2026-11-26 | Combined classic CRTC changes with the provisional nonterminal R7 write aperture at a raster carry. |
| `0x9e40e4b32dd115e2` | 2026-11-26 | Provisional CRTC1 R7 onset at a nonterminal raster carry (B26, AmSpirit B6C1 fifth-slot control) |
| `0xcd4b8f6d197f3dbd` | 2026-11-26 | Combined classic write aperture, CRTC1 S recovery and CRTC0 E6 held R4 rematch and scoped added-line handling. |
| `0xe9ea082db65fd953` | 2026-11-26 | Sample CRTC0's held R4 equality through adjustment rematch. The held comparator choice follows the AmSpirit E6C0 result pending an original CRTC0 probe. |
| `0xe95c30878c236016` | 2026-11-24 | CRTC0 dual C9/R9 and C9/R5 comparator in ordinary additional management: R4 restored to C4 re-enables the C9==R9 reset and C4 increment, R5 endpoint keeps priority; excluded on exact-R0 R9 owner lines and IVM/R8-toggle lines; a rematch landing on R6 captures ParityR6; bounded B26 candidate for SHAKER E6 0409 cases 27/28 (French ACCC 11.2.2 pp82-83, 13.2.4 p108) |
| `0xa3cb8ff67dfa5a42` | 2026-11-24 | CRTC0 R7=C4 write at C0=R0 of a row's last line blocked when the next row's C4 differs (French ACCC 16.4 and 16.4.1.1 p170; SHAKER 019D) |
| `0x6bb49f9262b5c886` | 2026-11-13 | CRTC1 active VSYNC width held at R0=0; bounded B26 candidate for original SHAKER AI/008D high samples, with C4/C9 still advancing (French ACCC 13.3 p115) |
| `0x974e5c048eb7f877` | 2026-11-06 | Current type 0 and type 1 behaviour |

Run `make -C sim soak SOAK_EXPECT=<hash in the top row>` to compare a change. If a behaviour preserving refactor changes the hash, investigate the difference. For an intentional behaviour change, add a new top row with the source or hardware basis and affected behaviour.

## CPC 6128 Disk 7, 24 December 2026

Each change against the revision before it, and all three against
`cc4fbd85`, with the reference's v3 images. All 154,579,297 Type 0 clocks
match in every comparison. The table counts Type 1 clocks out of
154,601,121.

| Change | Clocks that differ | Intervals | C0 | C4 | C9 | MA | VSYNC | DE | HSYNC |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| C9 counts on when a held R0 stops C0 | 5,211,938 | 197 | 0 | 3,341,475 | 3,560,674 | 2,952,320 | 463,266 | 172,415 | 0 |
| A frame end wraps C0 | 539,968 | 6 | 492,864 | 374,144 | 161,216 | 534,208 | 35,443 | 33,272 | 45,691 |
| Row end on entering IVM | 2,090,242 | 96 | 9,408 | 1,605,890 | 837,083 | 905,664 | 152,094 | 76,097 | 315 |
| All three | 7,401,380 | 278 | 485,376 | 5,003,173 | 4,475,517 | 4,046,144 | 595,131 | 263,480 | 45,568 |

The intervals of the first change start on C9 under a held R0 (109), or on
MA (87) or FIELD (1) after an earlier one. Those of the second all start on
C0 under a held R0. Those of the third start on C4 (52), or on MA alone (44)
through private state. CRTC data on the CPU bus follows the counters and
differs on 1,320, 880, 616 and 1,056 clocks.

## CPC 664 Disk 6, 24 December 2026

With the reference's v3 images, 2,883 Type 0 clocks differ out of
154,579,297. Sampling both sides of each rising edge gives the same
counts. Each of 19 collisions delays the snapshot R3 byte by one clock.
One changes only the high nibble. Fifteen change the width to a
different nonzero value. HSYNC falls and rises 16 clocks later with C3
intact. Three change widths 1, 2 and 4 to zero. HSYNC stays low while
the reference counts through wrap for 960, 896 and 768 clocks. Only
those three runs change snapshot C3. In total HSYNC and its snapshot
differ for 2,864 clocks. The zero cases are unmeasured on the CPC.

All other outputs, all 154,601,121 Type 1 clocks and all 29,890 CPU
reads match. No restore captured a difference. The seed shows no
change from the adjustment rule. The measured entry at C0=1 is
covered by Disks 1, 2, 3 and 6.

## Release with R1 above R0, 23 December 2026

Compared against `60484b47` before and after every rising CLOCK
using the reference's v3 images. All 154,579,297 Type 0 clocks
matched. Across 154,601,121 Type 1 clocks only MA (1,509,888) and
CURSOR (5,760) differed, with equal counts on both sides of the edge.
All 29,890 CPU reads and every snapshot output matched.

Each MA difference began at CLKEN with the reference loading the live
base and the new version VMA', or with both loading different VMA'.

| First changed load | Intervals | Clocks |
|---|---:|---:|
| The row end releases the source | 631 | 1,256,960 |
| The same, with an R5 arm on that edge | 2 | 6,528 |
| Source already released on an earlier row end | 10 | 125,376 |
| VMA' holds a previously different MA | 26 | 120,960 |
| Release on the first clock of a reset | 1 | 64 |
| Total | 670 | 1,509,888 |

A diagnostic replay read the release terms in both versions. The new
version released on 14,704 more character edges and kept every earlier
release. Each addition had IVM, R1 above R0, a vertical step and a row
match without direct raster equality. Outside IVM the two comparisons
never differed. Save enables matched throughout.

Of the 633 differences starting on such a row end, 398 fell on even
frames with odd R9 and 230 on odd frames with even R9. The other five
were two odd frames with odd R9 and three even frames with even R9.
Nine of the 633 had saves inhibited by an even RFD arm.

All 38 CURSOR intervals fell within MA differences. The reference
asserted CURSOR in 37 and the new version in one. The first difference
followed clock 13,376, where row 1 starts at MA=0000h instead of 0003h.

## Address and cursor comparison, 23 December 2026

Compared against `c1cc3f7d` before and after every rising CLOCK
using the reference's v3 images. All Type 0 samples matched
(154,579,297 clocks). Across 154,601,121 Type 1 clocks only MA and
CURSOR differed. All 29,890 CPU reads and both DE bytes matched.
Each post-edge difference reappeared at the next pre-edge sample.

Each Type 1 MA difference began at CLKEN with incoming C0=0.
The table groups consecutive clocks with unequal MA by the first
load. Later loads can change the difference within an interval.

| First load | Intervals | Clocks |
|---|---:|---:|
| Live base retained outside row zero | 632 | 1,460,032 |
| Incoming row zero on horizontal wrap | 166 | 67,648 |
| Row zero at bare 255→0 | 96 | 937,152 |
| Restoring previously different VMA' | 87 | 360,960 |
| Held R5 misses the current reload | 37 | 105,920 |
| Legacy load supplies the base on row-one adjustment entry | 3 | 31,296 |
| Simultaneous save releases the source on this wrap | 2 | 11,712 |
| Total | 1,023 | 2,974,720 |

A diagnostic replay compared the reload operands and save enables.
Type 1 save timing matched throughout. Of the 632 retained-source
starts, 622 were IVM row matches without direct raster equality.
Four matched both comparisons and six matched neither. None saved
MA or released the source on that edge. The row-zero wrap count
includes two starts under reset. The three register-only loads
forwarded the loaded base just as a row-zero reload already did.
V3 still seeds both pointers.

All 38 CURSOR intervals (5,760 clocks) fell within MA differences
that began with the live base retained outside row zero. The new
version asserted CURSOR at 37 interval starts and the reference
at one. On every differing sample, only the version asserting
CURSOR had MA equal to R14/R15. The first difference followed
clock 13,376 when Type 1 entered row 1 at MA=0003h instead of 0000h.

## Display, cursor and status, 23 December 2026

Compared both chips against `860397e8` (same RTL as `81937806`).
Both used the same reference v3 images on both sides of 309,180,418
rising system clocks. The earlier comparison before the IVM exit
correction gave the same differences on the same clocks. The
counts include overlaps. DE and CURSOR counts agree before and after
each edge. The two fetch rows use the levels before nCLKEN and CLKEN.

The seed misses the write spanning origin that set status too early.
The four `type1_r6_status_origin` cases cover OUT and OUTI from rows 0
and 3, each at C0=62 and 63. Sharing the held-data sample for R6
matched the separate qualifier on both sides of all 154,601,121
Type 1 clocks.

| Differing clocks | Type 0 | Type 1 |
|---|---:|---:|
| DE | 1,388,902 | 1,106,433 |
| DE at even fetch | 23,361 | 17,267 |
| DE at odd fetch | 18,047 | 17,332 |
| CURSOR | 3,584 | 4,096 |
| CPU status bit 5 before / after edge | 0 | 10,328 / 10,329 |

All other observed bits agree, including MA, RA, syncs, field outputs,
all snapshot fields, register reads and bus release. Type 0 first differs
at character 105164 phase 1. With R6=0, R1 was zero at origin. Opening
horizontal display later no longer bypasses the vertical close. Subsequent
differences include zero persisting past raster zero without an R1 hit
and matches stored between byte fetches. The first Type 1 difference at
10421 phase 1 lasts one clock. A held R1=0 at wrap closes horizontal
display before the enabled store. Both chips suppress cursor pulses
when their respective display gates close.

On Type 1, 118 of 14,988 reads change from 00 to 20h, first at character
23188 phase 9 after a held R6 match. 117 differ for all 88 clocks.
One spans publication at tick 117469312, leaving 32 pre-edge and 33
post-edge samples with bit 5 set. Type 0's 14,902 reads all agree.
The soak checks propagation. The pin and CPU suites distinguish held
from enabled strobes, definitive from reversible blanking, and early
publication from regular line-end sampling.

## Vertical counters and write timing, 23 December 2026

Compared with `c6d8f14b` on both sides of 309,180,418 rising system
clocks. Both revisions receive the reference's v3 images. The new chip
then hashes to `0xaae9be454e11aaf5`. The top row uses each chip's own
saves. The pin and production suites provide the hardware checks.

| Differing clocks, overlaps included | Type 0 | Type 1 |
|---|---:|---:|
| MA | 8,707,200 | 15,746,944 |
| RA | 9,220,683 | 27,935,778 |
| VSYNC pin | 666,321 | 2,130,144 |
| DE | 449,435 | 1,165,417 |
| FIELD | 268,834 | 2,405,892 |
| FRAME_FIELD | 736,993 | 1,709,570 |
| CURSOR | 896 | 3,466 |
| CPU bus before / after edge | 0 | 3,600 / 3,597 |
| C4 | 7,207,335 | 17,909,547 |
| C9 | 7,395,720 | 27,935,778 |
| SNAP_C5 | 7,936 | 3,668,385 |
| Adjustment | 840,578 | 2,369,763 |
| Logical VS | 739,728 | 2,130,354 |
| Elapsed lines (AF) | 1,501,853 | 4,106,180 |
| R0 | 0 | 22,200 |
| R5 | 0 | 21,128 |
| Any difference counted once | 14,644,875 | 38,217,201 |

Counts are identical before and after the edge except for CPU data.
HSYNC, restart, saved HSYNC and elapsed width, C0, index and all other
registers match. Of 29,890 reads, 43 Type 1 status reads differ in bit 5
alone. In 42 the difference is present at selection (+9), in one it starts
at CLKEN. In 39 the difference lasts to deselection (+33). These 81
changes at the bus boundaries account for every difference between a
post-edge comparison and the following pre-edge comparison.

Count each run of unequal outputs once, by its first changed observation
after a rising edge. Further differences can overlap that run.

* Type 0 has 974 runs. The first starts at clock 64,192. With R9=3
  the old row advances to 3/0 and the new counters reach 2/4. In all,
  182 begin at CLKEN with a counter or adjustment change and 205 with
  MA alone. W8 changes RA at zero in 265 more and exposes different
  field parity once. W9 changes RA on odd rows in 200. On 118 v3 loads the old
  SNAP_C5 copied AD while the new chip drives zero. Three register-only
  loads change RA.
* Type 1 has 6,766 runs. The first starts at clock 1,721 on held R5=6
  with R0=0. The next CLKEN uses the old zero R5 and takes origin.
  Held R0 and R5 account for 2,089 and 2,024 starts. Including overlaps,
  all 2,775 R0 and 2,641 R5 bank differences last eight clocks, from +57
  through CLKEN. W9 changes RA and AC on odd rows in 161 runs. W8 exposes
  different parity in ten. Register-only loads begin 38 runs. Six begin
  with MA at reset, where the saved pointer can still feed MA. At the
  other CLKEN starts, 1,556 include a counter or adjustment change,
  638 show only MA, 243 include logical VS or AF and one exposes FIELD.
  The VS sequencer still uses the stored R0 for MID. A held R0 now
  leaves that value unchanged through the outgoing comparison.

## VSYNC and field comparison, 23 December 2026

Using the [board stimulus](README.md#comparing-classic-crtc-revisions), replay
the reference's v3 files on both revisions. Record changes in each output
word's XOR before and after each rising CLOCK instead of stopping at the first
difference. Every post-edge change in that XOR is present one sample later
on the pre-edge side. Over 309,180,418 clocks all other bits matched, including
both display bytes, cursor, horizontal sync, the register bank and 29,890 CPU
reads. The common-input run hashes to `0xbc9b31c4c0929865` on the new chip.

| Differing clocks, overlaps included | Type 0 | Type 1 |
|---|---:|---:|
| FIELD | 5,377,041 | 2,576,869 |
| FRAME_FIELD | 5,582,309 | 1,195,873 |
| VSYNC pin | 1,181,077 | 9,233,321 |
| Logical VS (B0.0) | 166,655 | 9,234,176 |
| Elapsed lines (AF) | 127,104 | 14,469,867 |
| Any difference counted once | 8,555,514 | 17,988,023 |

* All frame tag differences begin at a character edge. Live FIELD can
  also change on enabled R8 writes. Both now follow raster parity.
* Type 0 has six intervals of logical disagreement. Twice a consumed
  comparison prevents replacement at an unchanged row-zero origin.
  Twice a change to row 1 permits an immediate match. Two equal-row v3
  loads now suppress a subsequent match, once on W7 and once on an
  unchanged origin. AF differences follow these starts or expiries.
  Pin differences begin on publication after CLKEN (569), after W7
  (140) or W8 (21), or on reset (324). Reset clears the pin directly,
  removing one residual clock when the old pin source was high.
* Type 1 logical differences start at zero (1,301), at the previous or
  new midpoint (615 and 499), or on an enabled W7 (112). Six more start
  on a legacy register load advancing to h=1. The old bank has R0=1
  and the live MID comparison can already match there. Every pin
  difference starts five clocks after the logical one. All 9,292 AF
  intervals begin on an active pulse at CLKEN or W7. AF counts pairs of
  ticks, including across total changes, and holds its last value at expiry.
