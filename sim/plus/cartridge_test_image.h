#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace cartridge_test {

struct Chunk {
    std::string id;
    std::vector<uint8_t> data;
};

inline std::vector<uint8_t> pack_chunks(const std::vector<Chunk> &chunks) {
    std::vector<uint8_t> bytes;
    for (const auto &chunk : chunks) {
        for (size_t i = 0; i < 4; ++i)
            bytes.push_back(i < chunk.id.size() ? static_cast<uint8_t>(chunk.id[i]) : 0x20);
        const uint32_t len = static_cast<uint32_t>(chunk.data.size());
        for (int i = 0; i < 4; ++i)
            bytes.push_back(static_cast<uint8_t>((len >> (8 * i)) & 0xff));
        bytes.insert(bytes.end(), chunk.data.begin(), chunk.data.end());
        if (len & 1) bytes.push_back(0);
    }
    return bytes;
}

inline std::vector<uint8_t> build_riff_image(const std::vector<Chunk> &chunks, const std::string &form_type = "AMS!") {
    std::vector<uint8_t> form(form_type.begin(), form_type.end());
    auto body = pack_chunks(chunks);
    form.insert(form.end(), body.begin(), body.end());
    return pack_chunks({{"RIFF", form}});
}

inline Chunk number(const std::string &id, uint32_t value) {
    return {id, {static_cast<uint8_t>(value), static_cast<uint8_t>(value >> 8),
                 static_cast<uint8_t>(value >> 16), static_cast<uint8_t>(value >> 24)}};
}

inline Chunk cro_group(const std::vector<Chunk> &roms) {
    return {"GRRO", pack_chunks(roms)};
}

inline Chunk cro_rom(uint32_t type, uint32_t page, const std::vector<uint8_t> &data) {
    return {"ROM ", pack_chunks({number("RTYP", type), number("RPHY", page), {"RDT ", data}})};
}

} // namespace cartridge_test
