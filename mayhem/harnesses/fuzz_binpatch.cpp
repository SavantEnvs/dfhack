// Fuzzes the binpatch CLI (library/binpatch.cpp) through its own main(): the fuzz input is the
// patch (.dif) file that `binpatch check <exe> <patch.dif>` reads, parsed by BinaryPatch::loadDIF
// and checked against a fixed 4 KiB "executable" by BinaryPatch::checkState.
// binpatch.cpp is compiled with -Dmain=dfhack_binpatch_main so its main() is callable here.
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <unistd.h>

int dfhack_binpatch_main(int argc, char *argv[]);

static std::string g_exe;   // written once in LLVMFuzzerInitialize, only read afterwards ("check")
static std::string g_dif;   // rewritten for every input

static std::string make_temp(const char *suffix) {
    const char *tmp = getenv("TMPDIR");
    std::string path = std::string(tmp && *tmp ? tmp : "/tmp") + "/binpatch-XXXXXX" + suffix;
    int fd = mkstemps(&path[0], (int)std::string(suffix).size());
    if (fd < 0)
        abort();
    close(fd);
    return path;
}

extern "C" int LLVMFuzzerInitialize(int *, char ***) {
    g_exe = make_temp(".exe");
    g_dif = make_temp(".dif");
    FILE *f = fopen(g_exe.c_str(), "wb");
    if (!f)
        abort();
    for (unsigned i = 0; i < 4096; i++)
        fputc((int)((i * 7u) & 0xff), f);
    fclose(f);
    return 0;
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    FILE *f = fopen(g_dif.c_str(), "wb");
    if (!f)
        abort();
    if (size)
        fwrite(data, 1, size, f);
    fclose(f);

    char arg0[] = "binpatch";
    char cmd[] = "check";
    char *argv[] = {arg0, cmd, &g_exe[0], &g_dif[0], nullptr};
    dfhack_binpatch_main(4, argv);
    return 0;
}
