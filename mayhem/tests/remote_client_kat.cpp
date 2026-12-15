// Known-answer test for DFHack's RPC client (library/RemoteClient.cpp): a scripted loopback server
// answers the handshake, a RunCommand call (with a text notification) and a GetVersion bind+call,
// and the client must decode each reply. Prints one "PASS:"/"FAIL:" line per check.
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "RemoteClient.h"

using namespace DFHack;

static std::string header(int16_t id, int32_t size) {
    char buf[8] = {0};
    memcpy(buf, &id, 2);
    memcpy(buf + 4, &size, 4);
    return std::string(buf, 8);
}
static std::string msg(int16_t id, const std::string &body) { return header(id, (int32_t)body.size()) + body; }

static int failures = 0;
static void check(bool ok, const char *name) {
    printf("%s: %s\n", ok ? "PASS" : "FAIL", name);
    if (!ok)
        failures++;
}

int main() {
    int lfd = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in addr = {};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (lfd < 0 || bind(lfd, (sockaddr *)&addr, sizeof(addr)) != 0 || listen(lfd, 1) != 0) {
        printf("FAIL: loopback listen\n");
        return 1;
    }
    socklen_t len = sizeof(addr);
    getsockname(lfd, (sockaddr *)&addr, &len);

    std::string frag = std::string("\x0a\x05hello\x10\x02", 9);   // CoreTextFragment{text, color=2}
    std::string text = std::string("\x0a", 1) + char(frag.size()) + frag;
    std::string script = std::string("DFHack!\n\x01\x00\x00\x00", 12)
        + msg(-3, text) + msg(-1, "")                      // RunCommand: text, then EmptyMessage
        + msg(-1, std::string("\x08\x07", 2))              // BindMethod: assigned_id = 7
        + msg(-1, std::string("\x0a\x04", 2) + "50.1");    // GetVersion: StringMessage "50.1"
    std::string received;
    std::thread server([&] {
        int c = accept(lfd, nullptr, nullptr);
        send(c, script.data(), script.size(), MSG_NOSIGNAL);
        shutdown(c, SHUT_WR);
        char buf[4096];
        ssize_t n;
        while ((n = recv(c, buf, sizeof(buf), 0)) > 0)
            received.append(buf, n);
        close(c);
    });

    std::ostringstream sink;
    {
        color_ostream_wrapper out(sink);
        RemoteClient client(&out);
        check(client.connect(ntohs(addr.sin_port)), "handshake accepted");
        std::vector<std::string> args = {"-a"};
        check(client.run_command(out, "ls", args) == CR_OK, "RunCommand returns CR_OK");
        out.flush();
        check(sink.str().find("hello") != std::string::npos, "text notification decoded");
        RemoteFunction<dfproto::EmptyMessage, dfproto::StringMessage> get_version;
        check(get_version.bind(out, &client, "GetVersion"), "BindMethod reply decoded");
        check(get_version(out) == CR_OK && get_version.out()->value() == "50.1", "GetVersion value decoded");
    }
    server.join();
    check(received.compare(0, 8, "DFHack?\n") == 0, "client sent request magic");
    check(received.find("GetVersion") != std::string::npos, "client sent bind request for GetVersion");
    return failures ? 1 : 0;
}
