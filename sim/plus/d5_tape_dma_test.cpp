// A 464 Plus in Fast mode can resume accelerated T80 cycles during the
// player's 50 ms motor coast. A metadata read followed by the next CPU
// fetch can then occupy both slots available for a late SAR redirect.
#define main p10_unused_main
#include "p10_boot_test.cpp"
#undef main

int main(int argc, char **argv) {
    try {
        Verilated::commandArgs(argc, argv);
        require(argc == 2, "expected d5_tape_dma.bin");
        std::ifstream file(argv[1], std::ios::binary);
        std::vector<uint8_t> code(std::istreambuf_iterator<char>(file), {});
        require(!code.empty() && code.size() <= 512, "invalid cartridge program");
        code.resize(16384);
        Harness h;
        auto &d = h.dut;
        d.d5_key = 0;
        d.production_clocking = 1;
        d.plus_model_i = 3;
        h.initialize();
        h.download(build_cpr_image({{"cb00", code}}));
        wait_for_cpr_apply(h);

        // CDT header, then a custom information block with a 16-byte ID
        // and a 0x50000-byte payload. It spans the whole motor coast.
        std::vector<uint8_t> cdt{'Z','X','T','a','p','e','!',0x1a,1,20,0x35};
        cdt.resize(27, 'X');
        cdt.insert(cdt.end(), {0, 0, 5, 0});
        cdt.resize(cdt.size() + 0x50000);
        for (unsigned i = 0; i < cdt.size(); ++i) h.preload(3, 0x100000 + i, cdt[i]);

        unsigned first_byte = 0, redirects = 0, errors = 0;
        bool check = false, expect_int = false;
        for (unsigned t = 0; t < 8600000; ++t) {
            if (d.playing && !d.d5_tape_motor) {
                if (!first_byte) first_byte = d.tape_bytes;
                if (d.redirect) {
                    // The cartridge alternates 1000 (NOP) and 1020 (INT).
                    require(d.sar_low == 0 || d.sar_low == 0x20, "unexpected SAR write");
                    expect_int = d.sar_low == 0x20;
                    check = true;
                }
            }
            bool compare = check && d.execute;
            h.tick();
            if (compare) {
                if (d.dma_int != expect_int) ++errors;
                ++redirects;
                check = false;
            }
            if (first_byte && !d.playing && d.fast) break;
        }
        require(first_byte && d.tape_bytes > first_byte + 100000 && redirects > 100,
                "insufficient concurrent tape reads and DMA redirects");
        require(!d.playing && d.fast, "Fast did not resume after tape stopped");
        std::cout << errors << " incorrect interrupt results in " << redirects
                  << " SAR redirects during tape coast\n";
        require(!errors, "DMA executed a stale word during tape coast");
        return 0;
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
