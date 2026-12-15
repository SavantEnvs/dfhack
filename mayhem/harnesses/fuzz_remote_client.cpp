// Fuzzes DFHack's RPC client (library/RemoteClient.cpp, part of libdfhack-client and used by
// dfhack-run and third-party remote tools) against a hostile server. The fuzz input is the byte
// stream the "server" sends back: the handshake reply (RPCHandshakeHeader), then
// RPCMessageHeader {id, size} frames whose protobuf bodies are parsed as CoreBindReply /
// CoreTextNotification / CoreErrorNotification / reply messages.
// The client runs exactly what dfhack-run does: connect(), RunCommand, plus a bound GetVersion call.
//
// No network is used: the sandbox the fuzzer runs in may have no loopback interface and no
// /etc/hosts entry for "localhost" (RemoteClient::connect always dials "localhost"). This harness
// defines gethostbyname() and connect() (overriding libc's for this binary only), so clsocket's
// connect lands on one end of an AF_UNIX socketpair whose other end is served by a thread.
// Every input gets its own socketpair, server thread and RemoteClient; no state is kept.
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cerrno>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "RemoteClient.h"

using namespace DFHack;

// The client end of the current input's socketpair; consumed by the next connect().
static int g_client_end = -1;

extern "C" struct hostent *gethostbyname(const char *) {
    static in_addr_t loopback = htonl(INADDR_LOOPBACK);
    static char *addrs[] = {(char *)&loopback, nullptr};
    static char *aliases[] = {nullptr};
    static char name[] = "localhost";
    static struct hostent he = {name, aliases, AF_INET, sizeof(in_addr_t), addrs};
    return &he;
}

extern "C" int connect(int fd, const struct sockaddr *, socklen_t) {
    if (g_client_end < 0) {
        errno = ECONNREFUSED;
        return -1;
    }
    int r = dup2(g_client_end, fd);
    close(g_client_end);
    g_client_end = -1;
    return r < 0 ? -1 : 0;
}

// Replays the input as the server side of one connection, then drains what the client sends
// until it hangs up.
static void serve(int c, const uint8_t *data, size_t size) {
    size_t off = 0;
    while (off < size) {
        ssize_t n = send(c, data + off, size - off, MSG_NOSIGNAL);
        if (n <= 0)
            break;
        off += (size_t)n;
    }
    shutdown(c, SHUT_WR);
    char buf[4096];
    while (recv(c, buf, sizeof(buf), 0) > 0) {
    }
    close(c);
}

extern "C" int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
    int sv[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
        abort();
    g_client_end = sv[0];
    std::thread server(serve, sv[1], data, size);
    {
        std::ostringstream sink;
        color_ostream_wrapper out(sink);
        RemoteClient client(&out);
        if (client.connect(5000)) {
            std::vector<std::string> args = {"-a", "x"};
            client.run_command(out, "ls", args);
            RemoteFunction<dfproto::EmptyMessage, dfproto::StringMessage> get_version;
            if (get_version.bind(out, &client, "GetVersion"))
                get_version(out);
        }
        // ~RemoteClient sends RPC_REQUEST_QUIT and closes; the server thread then sees EOF.
    }
    if (g_client_end >= 0) { // connect() was never reached: hang up so the server sees EOF
        close(g_client_end);
        g_client_end = -1;
    }
    server.join();
    return 0;
}
