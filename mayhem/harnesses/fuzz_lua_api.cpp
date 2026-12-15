// fuzz_lua_api — DFHack's Lua API argument decoding (library/LuaApi.cpp, library/LuaTools.cpp).
//
// The state is the one DFHack builds for every script: DFHack::Lua::Open() (luaL_newstate,
// luaL_openlibs, LuaWrapper::AttachDFGlobals, OpenDFHackApi, dfhack.lua). No game is attached, so
// df::global pointers are null; the functions called here are the ones that decode their Lua
// arguments before (or without) touching the game:
//   dfhack.pen.parse / dfhack.pen.make, and a pen's __index / __newindex / __pairs  -> decode_pen,
//       Lua::CheckPen (upstream fix 7bdbe3290e normalizes out-of-range pen colors here)
//   dfhack.penarray.new / clear / get_dims / get_tile / set_tile
//   dfhack.textures.createTile / createTileset / deleteHandle -> Lua::GetVector on the first
//       argument (upstream fix 64df6c62ff); Textures:: returns early without a game (enabler null).
//       The input picks whether that first argument (`pixels`) is a table or any other value.
// The fuzz input is decoded into Lua VALUES (nil, booleans, integers, floats, strings, nested
// tables, pens, penarrays) and a sequence of calls to the functions above. It is never run as Lua
// source: scripts are trusted code in DFHack (dfhack.internal pokes raw memory by design).
//
// Core: Lua::Open asks Lua::IsCoreContext, which calls Core::getInstance(). harness_core.h
// installs a default-constructed Core (no InitMainThread: no game, no console, no Lua state of its
// own), so the Lua state built here is a plain, non-core-context one.
//
// State: the lua_State is created once (loading dfhack.lua per input would dominate the run). Each
// input only calls the C functions above under lua_pcall; none writes a global. The stack is reset
// and a full GC runs after every input, so the objects an input creates are gone before the next.
#include <fuzzer/FuzzedDataProvider.h>

#include <climits>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <string>
#include <vector>

#include <libgen.h>
#include <limits.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <filesystem>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <thread>
#include <unordered_map>
#include <unordered_set>

#include "harness_core.h"  // first: it opens up Core.h's private members for its own include
#include "ColorText.h"
#include "LuaTools.h"

extern "C" {
#include "lua.h"
#include "lauxlib.h"
}

static lua_State *L = nullptr;
static DFHack::color_ostream_wrapper *out = nullptr;

// Registry refs to the API tables (dfhack.pen, dfhack.penarray, dfhack.textures).
static int ref_pen = LUA_NOREF, ref_penarray = LUA_NOREF, ref_textures = LUA_NOREF;

static int get_api_table(const char *name) {
    lua_getglobal(L, "dfhack");
    lua_getfield(L, -1, name);
    if (!lua_istable(L, -1)) {
        std::cerr << "fuzz_lua_api: dfhack." << name << " missing\n";
        abort();
    }
    int ref = luaL_ref(L, LUA_REGISTRYINDEX);
    lua_pop(L, 1);
    return ref;
}

extern "C" int LLVMFuzzerInitialize(int *argc, char ***argv) {
    // dfhack.lua and the modules it requires live in library/lua of the source tree; the binary is
    // <tree>/mayhem/out/<name>. DFHACK_LUA_PATH is the bundled Lua's LUA_PATH (depends/lua luaconf.h).
    if (!getenv("DFHACK_LUA_PATH")) {
        char buf[PATH_MAX];
        if (realpath((*argv)[0], buf)) {
            std::string dir = dirname(buf);
            std::string path = dir + "/../../library/lua/?.lua";
            setenv("DFHACK_LUA_PATH", path.c_str(), 1);
        }
    }
    harness_core_install();
    out = new DFHack::color_ostream_wrapper(std::cerr);
    L = DFHack::Lua::Open(*out, nullptr);
    if (!L) {
        std::cerr << "fuzz_lua_api: Lua::Open failed: " << "\n";
        abort();
    }
    ref_pen = get_api_table("pen");
    ref_penarray = get_api_table("penarray");
    ref_textures = get_api_table("textures");
    lua_settop(L, 0);
    return 0;
}

namespace {

struct Ctx {
    FuzzedDataProvider &fdp;
    int pens = 0;      // stack slots [pen_base, pen_base+pens) hold pens made so far
    int arrays = 0;    // and penarrays
    std::vector<int> pen_slots, array_slots;
};

lua_Integer gen_int(FuzzedDataProvider &fdp) {
    switch (fdp.ConsumeIntegralInRange<int>(0, 3)) {
    case 0: return fdp.ConsumeIntegralInRange<lua_Integer>(-16, 300);
    case 1: return fdp.ConsumeIntegralInRange<lua_Integer>(-2, 20);
    case 2: return fdp.ConsumeIntegral<int32_t>();
    default: return fdp.ConsumeIntegral<int64_t>();
    }
}

void push_value(Ctx &c, int depth);

void push_table_n(Ctx &c, int depth, int n);

void push_table(Ctx &c, int depth) {
    push_table_n(c, depth, c.fdp.ConsumeIntegralInRange<int>(0, 8));
}

void push_table_n(Ctx &c, int depth, int n) {
    lua_newtable(L);
    for (int i = 0; i < n && c.fdp.remaining_bytes(); i++) {
        if (c.fdp.ConsumeBool()) {
            // array part (1-based, possibly sparse)
            lua_Integer k = c.fdp.ConsumeIntegralInRange<lua_Integer>(-1, 10);
            push_value(c, depth - 1);
            lua_rawseti(L, -2, k);
        } else {
            // named field: the keys decode_pen and friends look for, or a fuzzed string
            static const char *const keys[] = {"ch", "fg", "bg", "bold", "tile", "tile_color",
                                               "tile_fg", "tile_bg", "keep_lower", "write_to_lower",
                                               "top_of_text", "bottom_of_text"};
            if (c.fdp.ConsumeBool())
                lua_pushstring(L, keys[c.fdp.ConsumeIntegralInRange<size_t>(0, 11)]);
            else {
                std::string s = c.fdp.ConsumeRandomLengthString(16);
                lua_pushlstring(L, s.data(), s.size());
            }
            push_value(c, depth - 1);
            lua_rawset(L, -3);
        }
    }
}

void push_value(Ctx &c, int depth) {
    int kind = c.fdp.ConsumeIntegralInRange<int>(0, depth > 0 ? 8 : 6);
    switch (kind) {
    case 0: lua_pushnil(L); break;
    case 1: lua_pushboolean(L, c.fdp.ConsumeBool()); break;
    case 2: case 3: lua_pushinteger(L, gen_int(c.fdp)); break;
    case 4: lua_pushnumber(L, c.fdp.ConsumeFloatingPoint<double>()); break;
    case 5: {
        std::string s = c.fdp.ConsumeRandomLengthString(32);
        lua_pushlstring(L, s.data(), s.size());
        break;
    }
    case 6:
        if (!c.pen_slots.empty())
            lua_pushvalue(L, c.pen_slots[c.fdp.ConsumeIntegralInRange<size_t>(0, c.pen_slots.size() - 1)]);
        else if (!c.array_slots.empty())
            lua_pushvalue(L, c.array_slots[c.fdp.ConsumeIntegralInRange<size_t>(0, c.array_slots.size() - 1)]);
        else
            lua_pushinteger(L, gen_int(c.fdp));
        break;
    default: push_table(c, depth); break;
    }
}

// Calls api[name](args...) under lua_pcall; nresults results are left on the stack (nil if the
// call raised a Lua error, which is the API's normal answer to a bad argument).
void call(Ctx &c, int ref, const char *name, int nargs_fixed, int nresults) {
    int top = lua_gettop(L);
    lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
    lua_getfield(L, -1, name);
    lua_remove(L, -2);
    int nargs = nargs_fixed >= 0 ? nargs_fixed : c.fdp.ConsumeIntegralInRange<int>(0, 6);
    for (int i = 0; i < nargs; i++)
        push_value(c, 3);
    if (lua_pcall(L, nargs, nresults, 0) != LUA_OK) {
        lua_pop(L, 1);
        for (int i = 0; i < nresults; i++)
            lua_pushnil(L);
    }
    (void)top;
}

// textures.createTile / createTileset: `pixels` first, then fuzzed arguments. One byte picks the
// first argument: below 0x80 it is a table of (byte % 9) entries, otherwise any fuzzed value.
void call_pixels(Ctx &c, const char *name) {
    lua_rawgeti(L, LUA_REGISTRYINDEX, ref_textures);
    lua_getfield(L, -1, name);
    lua_remove(L, -2);
    uint8_t pick = c.fdp.ConsumeIntegral<uint8_t>();
    if (pick < 0x80)
        push_table_n(c, 2, pick % 9);
    else
        push_value(c, 2);
    int nargs = c.fdp.ConsumeIntegralInRange<int>(0, 5);
    for (int i = 0; i < nargs; i++)
        push_value(c, 2);
    if (lua_pcall(L, nargs + 1, 0, 0) != LUA_OK)
        lua_pop(L, 1);
}

// Calls a method on an existing object: api[name](obj, args...).
void call_on(Ctx &c, int ref, const char *name, int obj_slot, int nargs, int nresults) {
    lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
    lua_getfield(L, -1, name);
    lua_remove(L, -2);
    lua_pushvalue(L, obj_slot);
    for (int i = 0; i < nargs; i++)
        push_value(c, 3);
    if (lua_pcall(L, nargs + 1, nresults, 0) != LUA_OK) {
        lua_pop(L, 1);
        for (int i = 0; i < nresults; i++)
            lua_pushnil(L);
    }
}

void keep_if(Ctx &c, std::vector<int> &slots, int type) {
    if (lua_type(L, -1) == type)
        slots.push_back(lua_gettop(L));
    else
        lua_pop(L, 1);
}

} // namespace

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    FuzzedDataProvider fdp(data, size);
    Ctx c{fdp};
    lua_settop(L, 0);
    for (int step = 0; step < 32 && fdp.remaining_bytes() && lua_checkstack(L, 64); step++) {
        switch (fdp.ConsumeIntegralInRange<int>(0, 12)) {
        case 0: call(c, ref_pen, "parse", -1, 1); keep_if(c, c.pen_slots, LUA_TUSERDATA); break;
        case 1: call(c, ref_pen, "make", -1, 1); keep_if(c, c.pen_slots, LUA_TUSERDATA); break;
        case 2:
            if (!c.pen_slots.empty()) {
                int p = c.pen_slots[fdp.ConsumeIntegralInRange<size_t>(0, c.pen_slots.size() - 1)];
                call_on(c, ref_pen, "__index", p, 1, 1);
                lua_pop(L, 1);
            }
            break;
        case 3:
            if (!c.pen_slots.empty()) {
                int p = c.pen_slots[fdp.ConsumeIntegralInRange<size_t>(0, c.pen_slots.size() - 1)];
                call_on(c, ref_pen, "__newindex", p, 2, 0);
            }
            break;
        case 4:
            if (!c.pen_slots.empty()) {
                // __pairs returns (next, pen, nil); walk it like a for-in loop would
                int p = c.pen_slots[fdp.ConsumeIntegralInRange<size_t>(0, c.pen_slots.size() - 1)];
                call_on(c, ref_pen, "__pairs", p, 0, 3);
                int base = lua_gettop(L) - 2;
                for (int i = 0; i < 16 && lua_isfunction(L, base); i++) {
                    lua_pushvalue(L, base);
                    lua_pushvalue(L, base + 1);
                    lua_pushvalue(L, base + 2);
                    if (lua_pcall(L, 2, 2, 0) != LUA_OK) { lua_pop(L, 1); break; }
                    if (lua_isnil(L, -2)) { lua_pop(L, 2); break; }
                    lua_pop(L, 1);
                    lua_replace(L, base + 2);
                }
                lua_settop(L, base - 1);
            }
            break;
        case 5: call(c, ref_penarray, "new", 2, 1); keep_if(c, c.array_slots, LUA_TUSERDATA); break;
        case 6: case 7: case 8:
            if (!c.array_slots.empty()) {
                int a = c.array_slots[fdp.ConsumeIntegralInRange<size_t>(0, c.array_slots.size() - 1)];
                static const char *const m[] = {"clear", "get_dims", "get_tile", "set_tile"};
                static const int nargs[] = {0, 0, 2, 3};
                int which = fdp.ConsumeIntegralInRange<int>(0, 3);
                call_on(c, ref_penarray, m[which], a, nargs[which], 1);
                lua_pop(L, 1);
            }
            break;
        case 9: call_pixels(c, "createTile"); break;
        case 10: call_pixels(c, "createTileset"); break;
        case 11: call(c, ref_textures, "deleteHandle", -1, 0); break;
        default: {
            // a value passed straight to whichever decoder the next byte names
            static const char *const pf[] = {"parse", "make"};
            call(c, ref_pen, pf[fdp.ConsumeIntegralInRange<int>(0, 1)], 1, 1);
            lua_pop(L, 1);
            break;
        }
        }
    }
    lua_settop(L, 0);
    lua_gc(L, LUA_GCCOLLECT, 0);
    return 0;
}
