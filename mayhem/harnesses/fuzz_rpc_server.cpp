// fuzz_rpc_server — DFHack's RPC server (library/RemoteServer.cpp ServerConnection::threadFn and the
// CoreService handlers in library/RemoteTools.cpp), fed one client byte stream per input.
//
// In the game, ServerMain accepts a TCP connection and runs ServerConnection(socket).threadFn() on it.
// Here the accepted socket is one end of an AF_UNIX socketpair (dup2'd onto the clsocket
// CActiveSocket's descriptor), so no port, loopback interface or DNS is involved. The fuzzer thread
// writes the fuzz bytes (handshake, then RPCMessageHeader frames with protobuf request bodies) into
// the other end and drains the server's replies until the server closes the connection. Nothing outlives the input: the ServerConnection, its
// CoreService and both socket ends are created and destroyed per input.
//
// Game-less Core: harness_core.h installs a default-constructed Core with no plugin manager, so a
// BindMethod request naming a plugin (findFunction -> Core::plug_mgr) is rejected like the methods
// below. ServerConnection and ServerMain are not exported from libdfhack.so, so this target links
// libdfhack's object files directly.
//
// Allow-listed methods. CoreService is a command interpreter: the call a frame makes is chosen by
// the frame's id. Only the methods that answer from the request and DFHack's static data are
// allowed; an input whose frames name any other method id is rejected (-1) before the server sees it:
//   allowed:   BindMethod, GetVersion, ListEnums, ListJobSkills
//   rejected:  RunCommand, RunLua (run console commands / Lua scripts — trusted code by design),
//              CoreSuspend, CoreResume (park the game's main thread), GetDFVersion (reads Core::vinfo,
//              the loaded game's symbol table), GetWorldInfo, ListMaterials,
//              ListUnits, ListSquads, SetUnitLabors (read the loaded world through df::global, null
//              without a game)
// Frame ids are what threadFn indexes its function table with (vector_get(functions, header.id)),
// so the scan below reads the stream exactly the way threadFn does. Ids outside the table (which
// threadFn answers with "invalid id") are kept.
#include <fuzzer/FuzzedDataProvider.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <iostream>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include <fcntl.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "harness_core.h"  // first: it opens up Core.h's private members for its own include
#include "RemoteServer.h"
#include "ActiveSocket.h"
#include "CoreProtocol.pb.h"

using namespace DFHack;

// CoreService registers its methods in this order (RemoteTools.cpp, CoreService::CoreService) and
// ServerConnection numbers them from 0 (RPCService::finalize): 0 BindMethod, 1 RunCommand,
// 2 CoreSuspend, 3 CoreResume, 4 RunLua, 5 GetVersion, 6 GetDFVersion, 7 GetWorldInfo, 8 ListEnums,
// 9 ListJobSkills, 10 ListMaterials, 11 ListUnits, 12 ListSquads, 13 SetUnitLabors.
static const std::set<int> allowed_ids = {0, 5, 8, 9};
static const int table_size = 14;

extern "C" int LLVMFuzzerInitialize(int *, char ***) {
    harness_core_install();
    return 0;
}

// Same framing as ServerConnection::threadFn: RPCHandshakeHeader, then RPCMessageHeader + body.
static bool frames_allowed(const uint8_t *data, size_t size) {
    size_t pos = sizeof(RPCHandshakeHeader);
    while (pos + sizeof(RPCMessageHeader) <= size) {
        RPCMessageHeader h;
        memcpy(&h, data + pos, sizeof(h));
        pos += sizeof(h);
        if (h.id == RPC_REQUEST_QUIT || h.size < 0 || h.size > RPCMessageHeader::MAX_MESSAGE_SIZE)
            return true;  // threadFn stops reading here
        if (h.id >= 0 && h.id < table_size && !allowed_ids.count(h.id))
            return false;
        if (h.id == 0 && pos + (size_t)h.size <= size) {
            // BindMethod on a plugin goes to Core's plugin manager; there is none without a game.
            dfproto::CoreBindRequest req;
            if (req.ParseFromArray(data + pos, h.size) && req.has_plugin() && !req.plugin().empty())
                return false;
        }
        pos += (size_t)h.size;
    }
    return true;
}

static void client(int fd, const uint8_t *data, size_t size) {
    size_t off = 0;
    bool wr_open = true;
    char buf[65536];
    for (;;) {
        struct pollfd p = {fd, (short)(POLLIN | (wr_open ? POLLOUT : 0)), 0};
        if (poll(&p, 1, -1) < 0)
            break;
        if (p.revents & POLLIN) {
            ssize_t n = read(fd, buf, sizeof(buf));
            if (n <= 0)
                break;  // server closed its end
        }
        if (wr_open && (p.revents & (POLLOUT | POLLERR | POLLHUP))) {
            ssize_t n = off < size ? send(fd, data + off, size - off, MSG_NOSIGNAL | MSG_DONTWAIT) : 0;
            if (n > 0)
                off += (size_t)n;
            if (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
                wr_open = false;
            } else if (off >= size) {
                // end of the client's stream; a raw syscall, since libdfhack defines its own
                // global shutdown() (linked statically here, it would shadow libc's)
                syscall(SYS_shutdown, fd, SHUT_WR);
                wr_open = false;
            }
        } else if (!wr_open && (p.revents & (POLLHUP | POLLERR)) && !(p.revents & POLLIN)) {
            break;
        }
    }
    close(fd);
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    if (!frames_allowed(data, size))
        return -1;
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
        abort();
    CActiveSocket *s = new CActiveSocket();
    s->Initialize();
    dup2(sv[0], s->GetSocketDescriptor());
    close(sv[0]);
    // Accepted() runs ServerConnection(s).threadFn() on its own thread, as ServerMain does for each
    // accepted client; the connection closes s when it ends, which ends client().
    ServerConnection::Accepted(s);
    client(sv[1], data, size);
    return 0;
}
