// Fuzzes DFHack's string utilities (library/MiscUtils.cpp): the cp437 <-> UTF-8 converters
// that every console/RPC string goes through, splitting/joining, word wrapping, case folding
// and search normalization. The first byte picks parameters; the rest is the string.
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "MiscUtils.h"

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (size < 2)
        return -1;
    const uint8_t sel = data[0];
    const uint8_t par = data[1];
    std::string s(reinterpret_cast<const char *>(data + 2), size - 2);

    // Encoding round trips.
    std::string utf = DF2UTF(s);
    std::string df = UTF2DF(s);
    std::string back = UTF2DF(utf);
    (void)df;
    (void)back;
    (void)DF2CONSOLE(s);

    // Case folding / normalization.
    (void)toUpper_cp437(s);
    (void)toLower_cp437(s);
    (void)to_search_normalized(s);
    (void)capitalize_string_words(s);

    // Tokenizing: separator taken from the input, as for command-line and config parsing.
    std::string sep(1, static_cast<char>(par));
    if (sel & 1)
        sep += static_cast<char>(sel);
    std::vector<std::string> parts;
    split_string(&parts, s, sep, (sel & 2) != 0);
    std::string joined = join_strings(sep, parts);
    (void)joined;

    // Word wrapping with an input-chosen line length and mode.
    std::vector<std::string> lines;
    word_wrap(&lines, s, static_cast<size_t>(par), static_cast<word_wrap_whitespace_mode>(sel % 3));

    // Prefix matching and token extraction at an input-chosen position.
    std::string tail;
    if (!parts.empty())
        prefix_matches(parts[0], s, &tail);
    // Contract: pos is an index into source (the caller starts just after a '[').
    size_t pos = par <= s.size() ? par : s.size();
    (void)grab_token_string_pos(s, static_cast<int32_t>(pos), static_cast<char>(sel));
    return 0;
}
