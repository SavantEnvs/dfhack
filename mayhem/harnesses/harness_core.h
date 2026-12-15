// harness_core.h — a game-less DFHack::Core for harnesses that link libdfhack.
//
// Without Dwarf Fortress, dfhooks_init() never runs, so Core::active_instance stays null and
// Core::getInstance() asserts. Core's constructor and active_instance are private (only the dfhooks_*
// entry points are friends), so this header opens them up for this one include, then installs a
// default-constructed Core: every pointer it holds (plug_mgr, vinfo, p, the Lua state) is null and
// InitMainThread (which attaches to the game process) is never called. Harnesses must only reach
// code that copes with that, as the game-less code paths they fuzz do.
#pragma once
#define private public
#define protected public
#include "Core.h"
#undef private
#undef protected

// The calling thread is also recorded as the one holding the core suspended (ownerThread), which
// is how every Lua/RPC call runs in the game; Core's accessors assert it (Core::isSuspended).
static inline DFHack::Core &harness_core_install() {
    if (!DFHack::Core::active_instance)
        DFHack::Core::active_instance = new DFHack::Core();
    DFHack::Core::active_instance->ownerThread.store(std::this_thread::get_id());
    return *DFHack::Core::active_instance;
}
