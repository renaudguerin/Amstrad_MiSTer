// Production-T80 diagnostic: complete CRTC-origin frames, passive bus/timing taps.
// Images and traces are implementation observations, not hardware expectations.
#define main p10_unused_main
#include "p10_boot_test.cpp"
#undef main
#include <charconv>
#include <fstream>
#include <sstream>

int main(int argc, char **argv) {
	try {
		Verilated::commandArgs(argc, argv);
		require(argc >= 4, "usage: probe image.cpr out_prefix frames [--b20 | --vram | --overlap] [--gx4000] [--rgb-lines=N] [--contend] [--records=N] [tap_frame | --tap=FRAME:HEX]...");
		const unsigned frames = std::stoul(argv[3]);
		const bool overlap = argc > 4 && std::string(argv[4]) == "--overlap";
		const bool b20 = argc > 4 && std::string(argv[4]) == "--b20";
		const bool vram = argc > 4 && std::string(argv[4]) == "--vram";
		bool contend = false, gx4000 = false;
		unsigned records = 20, rgb_lines = 0;
		struct Tap { unsigned frame, scan; };
		std::vector<Tap> taps;
		auto number = [](const std::string &text, int base) {
			unsigned value = 0;
			const auto end = text.data() + text.size();
			const auto parsed = std::from_chars(text.data(), end, value, base);
			require(parsed.ec == std::errc{} && parsed.ptr == end, "invalid tap frame or scan code");
			return value;
		};
		for (int i = overlap || b20 || vram ? 5 : 4; i < argc; ++i) {
			const std::string arg(argv[i]);
			if (arg == "--gx4000") gx4000 = true;
			else if (arg == "--contend") contend = true;
			else if (arg.rfind("--rgb-lines=", 0) == 0) {
				rgb_lines = number(arg.substr(12), 10);
				require(rgb_lines >= 1 && rgb_lines <= 400, "RGB line count outside 1..400");
			} else if (arg.rfind("--records=", 0) == 0) {
				records = std::stoul(arg.substr(10));
				require(overlap && records >= 1 && records <= 64, "--records requires --overlap and a count in 1..64");
			} else if (arg.rfind("--tap=", 0) == 0) {
				const auto colon = arg.find(':');
				require(colon != std::string::npos, "expected --tap=FRAME:HEX");
				const unsigned at = number(arg.substr(6, colon - 6), 10);
				const unsigned scan = number(arg.substr(colon + 1), 16);
				require(at && at <= frames && scan && scan <= 255, "tap outside run or invalid scan code");
				taps.push_back({at, scan});
			} else taps.push_back({number(arg, 10), 0x29}); // bare frame means Space
		}
		// Once DCSR changes in a DMA fetch slot, contend with tape reads
		// until that slot closes. Include later slots opened by a lower
		// channel, even when no higher channel was initially enabled.
		unsigned fetch_ena = 0, old_fetch_slot = 0;
		Harness h;
		h.dut.d5_key = 0;
		h.dut.production_clocking = 1;
		h.dut.plus_model_i = gx4000 ? 1 : 2;
		h.initialize();
		h.download(read_cpr_file(argv[1]));
		wait_for_cpr_apply(h);
		std::vector<uint16_t> cur(1024 * 400), last(1024 * 400);
#ifdef PLUS_HW_PRESENT
		// Presented frame (production presentation delay and colour
		// converter, Full profile): one text line per raw HSYNC period,
		// three hex digits (4-bit R, G, B) per converter pixel enable.
		std::vector<std::string> present_cur, present_last;
		bool old_present_hs = false;
#endif
		std::ostringstream ev_cur, ev_last, acquisition, navigation;
		// Moving probes: first N scanlines of every complete CRTC-origin
		// frame, 1024 native uint16_t RGB444 samples per line.
		std::ofstream rgb;
		if (rgb_lines) rgb.open(std::string(argv[2]) + "-rgb.bin", std::ios::binary);
		std::ofstream overlap_events;
		if (overlap) overlap_events.open(std::string(argv[2]) + "-overlap-events.txt");
		unsigned done_frame = 0, old_state = 0xffff, old_vector = 255, old_dma_set = 0;
		unsigned old_dma_stop = 0;
		unsigned frame = 0, origin = 0, line = 0, last_origin = 0;
		bool old_vs = false, old_fire = false, old_ack = false, old_hs = false;
		bool old_wr = false, old_int = true, old_split = false, old_latch = false, old_io_wr = false;
		bool old_c52 = false, old_classicn = true, old_progn = true, old_intcycle = true, old_insn = false;
		unsigned old_hcc = 0, old_test = 255, old_dmast = 0, old_dmaena = 0;
		bool key_down = false;
		unsigned key_frame = 0;
		auto where = [&](auto &d) {
			std::ostringstream s;
			s << "tick=" << h.cycles << " origin=" << origin << " line=" << line
			  << " c0=" << unsigned(d.g_hcc) << " dot=" << unsigned(d.dbg_video_pixcnt)
			  << " vc=" << unsigned(d.g_vc) << " rc=" << unsigned(d.g_rc)
			  << " adj=" << unsigned(d.g_adj) << " intcnt=" << unsigned(d.g_intcnt)
			  << " mc=" << unsigned(d.dbg_mcycle) << " ts=" << unsigned(d.dbg_tstate)
			  << " intcyc=" << unsigned(d.g_intcycle);
			if (overlap) {
				auto ram = [&](unsigned a) { auto it=h.memory.find(0x20000U+a); return it==h.memory.end()?255U:unsigned(it->second); };
				s << " case=" << ram(0xbf02) << " rep=" << ram(0xbf03) << " mark=" << ram(0xbf30);
			}
			return s.str();
		};
		auto byte = [&](unsigned a) {
			auto it = h.memory.find(0x20000U + a);
			return it == h.memory.end() ? 255U : unsigned(it->second);
		};
		// Bound absence of VSYNC as well as ordinary screen failures.
		const uint64_t deadline = h.cycles + uint64_t(frames + 10) * 2000000;
		while (frame < frames && h.cycles < deadline) {
			auto &d = h.dut;
			const unsigned hcc = d.g_hcc;
			const bool line_start = hcc == 0 && old_hcc != 0;
			if (line_start) {
				++line;
				if (d.g_vc == 0 && d.g_rc == 0 && !d.g_adj) {
					last.swap(cur);
					if (rgb_lines && origin)
						rgb.write(reinterpret_cast<const char *>(last.data()), rgb_lines * 1024 * sizeof(uint16_t));
					std::fill(cur.begin(), cur.end(), 0);
#ifdef PLUS_HW_PRESENT
					present_last.swap(present_cur);
					present_cur.clear();
#endif
					if (overlap) overlap_events << ev_cur.str();
					ev_last.str(ev_cur.str());
					ev_cur.str("");
					last_origin = origin++;
					line = 0;
				}
				ev_cur << "LINE " << where(d) << " ma=" << std::hex << d.dbg_video_ma
				       << " stored=" << d.g_store << " ssa=" << d.g_ssa << std::dec
				       << " splt=" << unsigned(d.g_splt) << '\n';
			}
			old_hcc = hcc;
			if (d.dbg_video_ce16) {
				const unsigned x = hcc * 16 + d.dbg_video_pixcnt;
				if (x < 1024 && line < 400) cur[line * 1024 + x] = d.dbg_video_rgb;
			}
#ifdef PLUS_HW_PRESENT
			if (d.dbg_raw_hsync && !old_present_hs) present_cur.emplace_back();
			old_present_hs = d.dbg_raw_hsync;
			if (d.g_present_ce && !present_cur.empty()) {
				static const char hex[] = "0123456789abcdef";
				const unsigned rgb = d.g_present_rgb;
				present_cur.back() += hex[rgb >> 20 & 15];
				present_cur.back() += hex[rgb >> 12 & 15];
				present_cur.back() += hex[rgb >> 4 & 15];
			}
#endif
			const bool wr = d.dbg_asic_wr;
			if (wr && !old_wr) {
				const unsigned a = 0x4000 | d.dbg_asic_addr;
				if ((a >= 0x6800 && a <= 0x6805) || (overlap && a >= 0x6c00 && a <= 0x6c0f) || a == 0x6400 || a == 0x6401 || a == 0x6421)
					ev_cur << "WR " << std::hex << a << '=' << unsigned(d.dbg_asic_val)
					       << std::dec << ' ' << where(d) << '\n';
			}
			// DCSR store and DMA line-state trace (PA8/PA9 write-phase offsets).
			if (overlap && !wr && old_wr) ev_cur << "WR_END " << where(d) << '\n';
			old_wr = wr;
			if (overlap && (unsigned(d.g_dmast) != old_dmast || unsigned(d.g_dmaena) != old_dmaena))
				ev_cur << "DMA state=" << unsigned(d.g_dmast) << " ena=" << unsigned(d.g_dmaena)
				       << " tape=" << unsigned(d.g_tape_rd) << ' ' << where(d) << '\n';
			old_dmast = d.g_dmast;
			old_dmaena = d.g_dmaena;
			const bool io_wr = !d.dbg_iorq_n && !d.dbg_wr_n;
			if (io_wr && !old_io_wr && (d.dbg_addr & 0xff00) == 0x7f00)
				ev_cur << "IO_WR " << std::hex << d.dbg_addr << '=' << unsigned(d.dbg_dout)
				       << std::dec << ' ' << where(d) << '\n';
			old_io_wr = io_wr;
			const bool hs = d.dbg_raw_hsync;
			if (hs != old_hs) ev_cur << (hs ? "HS_RISE " : "HS_FALL ") << where(d) << '\n';
			old_hs = hs;
			const bool fire = d.g_fire;
			if (fire && !old_fire) ev_cur << "FIRE " << where(d) << '\n';
			old_fire = fire;
			const bool irq = d.g_int_n;
			if (irq != old_int) ev_cur << (irq ? "INT_RELEASE " : "INT_ASSERT ") << where(d) << '\n';
			old_int = irq;
			if (overlap) {
				unsigned state = d.g_ack | (d.g_clear << 1) | (d.g_delivery << 2) | (d.g_dcsr << 3);
				if (state != old_state) ev_cur << "STATE " << where(d)
					<< " ack=" << unsigned(d.g_ack) << " clear=" << unsigned(d.g_clear)
					<< " m1n=" << unsigned(d.g_m1n) << " waitn=" << unsigned(d.dbg_cpu_waitn) << " delivery=" << unsigned(d.g_delivery)
					<< " dcsr=" << std::hex << unsigned(d.g_dcsr) << std::dec << '\n';
				old_state = state;
				if (d.g_ack && unsigned(d.g_vector) != old_vector)
					ev_cur << "VECTOR " << where(d) << " value=" << std::hex << unsigned(d.g_vector) << std::dec << '\n';
				old_vector = d.g_ack ? unsigned(d.g_vector) : 255;
				if (d.g_dma_set && !old_dma_set) ev_cur << "DMA_SET " << where(d) << " mask=" << unsigned(d.g_dma_set) << '\n';
				old_dma_set = d.g_dma_set;
				if (d.g_dma_stop && !old_dma_stop) ev_cur << "DMA_STOP " << where(d) << " mask=" << unsigned(d.g_dma_stop) << '\n';
				old_dma_stop = d.g_dma_stop;
			}
			const bool ack = d.dbg_int_ack;
			if (ack && !old_ack) ev_cur << "ACK " << where(d) << " pc=" << std::hex << d.dbg_pc << " addr=" << d.dbg_addr << std::dec << '\n';
			old_ack = ack;
			// PA7 cause chain, all passive edge taps: 52-counter event (C52),
			// latch attribution (CLASSIC/PROG), CPU sampling (INTSAMPLE =
			// intcycle_n fall) versus bus acknowledge (ACK above).
			const bool c52 = d.g_c52;
			if (c52 && !old_c52) ev_cur << "C52 " << where(d) << '\n';
			old_c52 = c52;
			const bool classicn = d.g_classicn;
			if (classicn != old_classicn)
				ev_cur << (classicn ? "CLASSIC_RELEASE " : "CLASSIC_ASSERT ") << where(d) << '\n';
			old_classicn = classicn;
			const bool progn = d.g_progn;
			if (progn != old_progn) ev_cur << (progn ? "PROG_RELEASE " : "PROG_ASSERT ") << where(d) << '\n';
			old_progn = progn;
			const bool intcycle = d.g_intcycle;
			if (intcycle != old_intcycle)
				ev_cur << (intcycle ? "INTSAMPLE_END " : "INTSAMPLE ") << where(d)
				       << " pc=" << std::hex << d.dbg_pc << " addr=" << d.dbg_addr << std::dec << '\n';
			old_intcycle = intcycle;
			// Bounded fetch trace: instruction starts only inside the PA7
			// reference/compatible windows in both follow-up passes, with
			// PC and master tick. Never a per-master-cycle log.
			const bool insn = d.g_insn;
			if (!overlap && old_test >= 30 && old_test <= 35 && insn && !old_insn &&
			    ((line >= 6 && line <= 10) || (line >= 66 && line <= 72) ||
			     (line >= 84 && line <= 88) || (line >= 144 && line <= 150)))
				ev_cur << "FETCH " << where(d) << " pc=" << std::hex << d.dbg_pc << " addr=" << d.dbg_addr << std::dec << '\n';
			if (overlap && insn && !old_insn && d.dbg_pc >= 0x2c00 && d.dbg_pc < 0x2e00)
				ev_cur << "FETCH " << where(d) << " pc=" << std::hex << d.dbg_pc << " addr=" << d.dbg_addr << std::dec << '\n';
			old_insn = insn;
			const bool split = d.g_split;
			if (split && !old_split) ev_cur << "SPLIT " << where(d) << " ssa=" << std::hex << d.g_ssa << std::dec << '\n';
			old_split = split;
			const bool latch = d.dbg_cpu_di_latch;
			if (latch && !old_latch && !d.dbg_rd_n) {
				const unsigned a = d.dbg_cpu_di_addr;
				if ((d.dbg_cpu_di_io_rd && (a & 0xff00) == 0x7f00) ||
				    (a == 0x5000 || a == 0x6800 || a == 0x6420 || a == 0x6421 || a == 0x4000 || a == 0x6404))
					acquisition << "CPU_SAMPLE addr=" << std::hex << a
					            << " data=" << unsigned(d.dbg_cpu_di_mb_bus)
					            << " cpu_di=" << unsigned(d.dbg_cpu_di_reg) << std::dec
					            << " io=" << unsigned(d.dbg_cpu_di_io_rd)
					            << " mapped=" << unsigned(d.dbg_asic_page_on) << ' ' << where(d) << '\n';
			}
			old_latch = latch;
			if (contend) {
				const unsigned slot = d.g_dmast == 2 ? 8 : d.g_fetch_open;
				if (slot != old_fetch_slot) fetch_ena = d.g_dmaena;
				old_fetch_slot = slot;
				d.g_tape_rd = slot && d.g_dmaena != fetch_ena;
			}
			h.tick();
			h.bank0_writes.clear();
			const unsigned test = byte(0xbf00);
			if (test != old_test) {
				navigation << "TEST " << test << ' ' << where(d) << '\n';
				old_test = test;
			}
			const bool vs = d.dbg_raw_vsync;
			if (vs && !old_vs) {
				++frame;
				if (b20 && byte(0x8030) == 0xa5) {
					if (!done_frame) done_frame = frame;
					if (frame >= done_frame + 2) break;
				} else if ((overlap || vram) && byte(0xbf01) == 0x80) {
					if (!done_frame) done_frame = frame;
					bool pending_key = key_down;
					for (const auto &tap : taps) pending_key |= tap.frame >= frame;
					if (frame >= done_frame + 2 && !pending_key) break;
				} else if (overlap || vram) {
					done_frame = 0;
				}
				// PS/2 event toggle, pressed flag, and unextended Set 2 code.
				for (const auto &tap : taps) {
					if (tap.frame != frame) continue;
					require(!key_down, "key taps must be at least four frames apart");
					d.d5_key = 0x600 | tap.scan;
					key_down = true;
					key_frame = frame;
				}
				if (key_down && frame >= key_frame + 3) {
					d.d5_key &= 0xff;
					key_down = false;
				}
			}
			old_vs = vs;
		}
		std::ofstream img(std::string(argv[2]) + ".ppm", std::ios::binary);
		img << "P6\n1024 400\n255\n";
		for (auto v : last) {
			const char c[3] = {char((v >> 8 & 15) * 17), char((v >> 4 & 15) * 17), char((v & 15) * 17)};
			img.write(c, 3);
		}
#ifdef PLUS_HW_PRESENT
		{
			std::ofstream present(std::string(argv[2]) + "-present.txt");
			for (const auto &l : present_last) present << l << '\n';
		}
#endif
		std::ofstream(std::string(argv[2]) + "-events.txt") << "Complete CRTC origin " << last_origin << '\n' << ev_last.str();
		std::ofstream(std::string(argv[2]) + "-acquisition.txt") << acquisition.str();
		std::ofstream(std::string(argv[2]) + "-navigation.txt") << navigation.str();
		std::ofstream results(std::string(argv[2]) + "-results.txt");
		results << "test=" << byte(0xbf00) << " origin=" << last_origin << " saved BF20-BF3F:" << std::hex;
		for (unsigned a = 0xbf20; a < 0xbf40; ++a) results << ' ' << std::setw(2) << std::setfill('0') << byte(a);
		results << '\n';
		if (overlap) {
			overlap_events << ev_cur.str();
			std::ofstream table(std::string(argv[2]) + "-overlap-results.json");
			table << "{\"page\":" << byte(0xbf00) << ",\"status\":" << byte(0xbf01) << ",\"records\":[";
			// B000 onward: PA7/PA8/PA9 use 20 rows or fewer, PA10 up to 64.
			for (unsigned row=0; row<records; ++row) {
				if (row) table << ',';
				table << '[';
				for (unsigned col=0; col<16; ++col) { if (col) table << ','; table << byte(0xb000+row*16+col); }
				table << ']';
			}
			table << "]}\n";
		}
		if (b20) {
			// Guest-rendered B20 results and completion byte, in the same
			// layout as CPC RAM &8000–&81FF.
			std::ofstream table(std::string(argv[2]) + "-b20-results.bin", std::ios::binary);
			for (unsigned a = 0x8000; a < 0x8200; ++a) table.put(char(byte(a)));
		}
		if (vram) {
			// Guest Mode 2 VRAM &C000–&FFFF in CPU RAM bank 0.
			std::ofstream scr(std::string(argv[2]) + "-vram.bin", std::ios::binary);
			for (unsigned a = 0xc000; a < 0x10000; ++a) scr.put(char(byte(a)));
		}
		const bool completed = b20 || overlap || vram ? done_frame && frame >= done_frame + 2 : frame == frames;
		require(origin >= 2 && completed, "missing settled frame/VSYNC or completed probe page");
		std::cout << "DONE frames=" << frame << " origin=" << last_origin << " test=" << byte(0xbf00)
		          << " pc=" << std::hex << unsigned(h.dut.dbg_pc) << std::endl;
	} catch (const std::exception &e) {
		std::cerr << e.what() << std::endl;
		return 1;
	}
}
