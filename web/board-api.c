#define _GNU_SOURCE
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <ctype.h>
#include <errno.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/utsname.h>
#include <unistd.h>

#define REQUEST_MAX 4096
#define JSON_MAX 8192
static const char *sysroot;
static volatile sig_atomic_t stopping;
static int listen_fd = -1;

static void stop_server(int sig) { (void)sig; stopping = 1; if (listen_fd >= 0) close(listen_fd); }

static int read_text(const char *relative, char *out, size_t cap) {
    char path[512];
    int n = snprintf(path, sizeof path, "%s/%s", sysroot, relative);
    if (n < 0 || (size_t)n >= sizeof path) return 0;
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    if (!fgets(out, (int)cap, f)) out[0] = '\0';
    fclose(f);
    out[strcspn(out, "\r\n")] = '\0';
    return out[0] != '\0';
}

static long long number(const char *relative, long long fallback) {
    char text[128], *end;
    if (!read_text(relative, text, sizeof text)) return fallback;
    errno = 0;
    long long value = strtoll(text, &end, 10);
    return errno || end == text ? fallback : value;
}

static void json_string(char *dst, size_t cap, const char *src) {
    size_t used = 0;
    if (!cap) return;
    for (; *src && used + 2 < cap; src++) {
        unsigned char c = (unsigned char)*src;
        if (c == '"' || c == '\\') { dst[used++] = '\\'; dst[used++] = (char)c; }
        else if (c >= 0x20) dst[used++] = (char)c;
    }
    dst[used] = '\0';
}

static int led_allowed(const char *name) {
    return !strcmp(name, "s9:red:status") || !strcmp(name, "s9:green:status") ||
           !strcmp(name, "s9:green:d2");
}

static int write_led(const char *name, int state) {
    char path[512];
    if (!led_allowed(name) || (state != 0 && state != 1)) return 0;
    int n = snprintf(path, sizeof path, "%s/sys/class/leds/%s/brightness", sysroot, name);
    if (n < 0 || (size_t)n >= sizeof path) return 0;
    FILE *f = fopen(path, "w");
    if (!f) return 0;
    int ok = fprintf(f, "%d\n", state) > 0 && fclose(f) == 0;
    return ok;
}

static int led_value(const char *name) {
    char path[512], text[32];
    int n = snprintf(path, sizeof path, "sys/class/leds/%s/brightness", name);
    if (n < 0 || (size_t)n >= sizeof path || !read_text(path, text, sizeof text)) return -1;
    return atoi(text) ? 1 : 0;
}

static size_t status_json(char *out, size_t cap) {
    char text[256], kernel[128] = "unknown", esc[512];
    struct utsname uts;
    if (uname(&uts) == 0) snprintf(kernel, sizeof kernel, "%s", uts.release);
    char debian[64] = "unknown", state[32] = "unknown", speed[32] = "unknown", mac[64] = "unknown";
    read_text("etc/debian_version", debian, sizeof debian);
    read_text("sys/class/net/end0/operstate", state, sizeof state);
    read_text("sys/class/net/end0/speed", speed, sizeof speed);
    read_text("sys/class/net/end0/address", mac, sizeof mac);
    json_string(esc, sizeof esc, kernel);
    unsigned long long uptime = 0;
    if (read_text("proc/uptime", text, sizeof text)) uptime = (unsigned long long)atof(text);
    long long total = 0, avail = 0;
    char path[512], line[256];
    snprintf(path, sizeof path, "%s/proc/meminfo", sysroot);
    FILE *mem = fopen(path, "r");
    if (mem) {
        while (fgets(line, sizeof line, mem)) {
            if (sscanf(line, "MemTotal: %lld kB", &total) == 1) continue;
            if (sscanf(line, "MemAvailable: %lld kB", &avail) == 1) continue;
        }
        fclose(mem);
    }
    char load[128] = "unknown";
    read_text("proc/loadavg", load, sizeof load);
    char ipv4[INET_ADDRSTRLEN] = "";
    struct ifaddrs *ifas = NULL;
    if (getifaddrs(&ifas) == 0) {
        for (struct ifaddrs *ifa = ifas; ifa; ifa = ifa->ifa_next) {
            if (ifa->ifa_addr && !strcmp(ifa->ifa_name, "end0") && ifa->ifa_addr->sa_family == AF_INET) {
                inet_ntop(AF_INET, &((struct sockaddr_in *)ifa->ifa_addr)->sin_addr, ipv4, sizeof ipv4);
                break;
            }
        }
        freeifaddrs(ifas);
    }
    int n = snprintf(out, cap,
        "{\"board\":\"Antminer S9 / Zynq-7010\",\"kernel\":\"%s\",\"debian\":\"%s\","
        "\"uptime_seconds\":%llu,\"load\":\"%s\",\"memory\":{\"total_kb\":%lld,\"available_kb\":%lld},"
        "\"network\":{\"interface\":\"end0\",\"ipv4\":\"%s\",\"state\":\"%s\",\"speed_mbps\":%s,\"mac\":\"%s\"},"
        "\"nand\":{\"mtd\":%lld,\"root\":\"ubi0:rootfs\",\"filesystem\":\"ubifs\"},"
        "\"services\":{\"web\":\"online\"},\"leds\":{"
        "\"s9:red:status\":%d,\"s9:green:status\":%d,\"s9:green:d2\":%d}}",
        esc, debian, uptime, load, total, avail, ipv4, state,
        strspn(speed, "0123456789") == strlen(speed) ? speed : "null", mac,
        number("sys/class/ubi/ubi0/mtd_num", -1), led_value("s9:red:status"),
        led_value("s9:green:status"), led_value("s9:green:d2"));
    return n < 0 || (size_t)n >= cap ? 0 : (size_t)n;
}

static void respond(int fd, int code, const char *reason, const char *body) {
    char header[512];
    int len = snprintf(header, sizeof header,
        "HTTP/1.1 %d %s\r\nContent-Type: application/json; charset=utf-8\r\n"
        "Cache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n"
        "Content-Length: %zu\r\nConnection: close\r\n\r\n",
        code, reason, strlen(body));
    if (len > 0) {
        (void)send(fd, header, (size_t)len, MSG_NOSIGNAL);
        (void)send(fd, body, strlen(body), MSG_NOSIGNAL);
    }
}

static int same_origin(const char *req) {
    const char *origin = strcasestr(req, "\r\nOrigin:");
    const char *host = strcasestr(req, "\r\nHost:");
    if (!origin || !host) return 0;
    origin += 9; host += 7;
    while (*origin == ' ' || *origin == '\t') origin++;
    while (*host == ' ' || *host == '\t') host++;
    const char *authority = strstr(origin, "://");
    if (!authority) return 0;
    authority += 3;
    const char *origin_end = strpbrk(authority, "/\r\n");
    const char *host_end = strpbrk(host, "\r\n");
    if (!origin_end || !host_end) return 0;
    size_t olen = (size_t)(origin_end - authority), hlen = (size_t)(host_end - host);
    return olen == hlen && !strncasecmp(authority, host, olen);
}

static void handle(int fd) {
    char req[REQUEST_MAX + 1];
    size_t used = 0;
    while (used < REQUEST_MAX) {
        ssize_t n = recv(fd, req + used, REQUEST_MAX - used, 0);
        if (n <= 0) return;
        used += (size_t)n;
        req[used] = '\0';
        char *end = strstr(req, "\r\n\r\n");
        if (end) {
            size_t head = (size_t)(end + 4 - req), body_len = 0;
            char *cl = strcasestr(req, "\r\nContent-Length:");
            if (cl) body_len = (size_t)strtoul(cl + 17, NULL, 10);
            if (body_len > REQUEST_MAX - head) { respond(fd, 413, "Payload Too Large", "{\"error\":\"request too large\"}"); return; }
            while (used - head < body_len && used < REQUEST_MAX) {
                n = recv(fd, req + used, REQUEST_MAX - used, 0);
                if (n <= 0) return;
                used += (size_t)n;
                req[used] = '\0';
            }
            char method[8] = {0}, path[128] = {0};
            if (sscanf(req, "%7s %127s", method, path) != 2) break;
            if (!strcmp(method, "GET") && !strcmp(path, "/api/status")) {
                char json[JSON_MAX];
                if (!status_json(json, sizeof json)) respond(fd, 500, "Internal Server Error", "{\"error\":\"status unavailable\"}");
                else respond(fd, 200, "OK", json);
                return;
            }
            if (!strcmp(method, "POST") && !same_origin(req)) { respond(fd, 403, "Forbidden", "{\"error\":\"same-origin request required\"}"); return; }
            if (!strcmp(method, "POST") && !strcmp(path, "/api/led")) {
                char name[64] = {0}; int state = -1, consumed = 0;
                const char *body = end + 4;
                if (sscanf(body, "{\"led\":\"%63[^\"]\",\"state\":%d}%n", name, &state, &consumed) != 2 ||
                    (size_t)consumed != body_len || !led_allowed(name) || (state != 0 && state != 1)) {
                    respond(fd, 400, "Bad Request", "{\"error\":\"invalid LED request\"}"); return;
                }
                if (!write_led(name, state)) { respond(fd, 404, "Not Found", "{\"error\":\"LED unavailable\"}"); return; }
                respond(fd, 200, "OK", "{\"ok\":true}"); return;
            }
            if (strcmp(method, "GET") && strcmp(method, "POST")) respond(fd, 405, "Method Not Allowed", "{\"error\":\"method not allowed\"}");
            else respond(fd, 404, "Not Found", "{\"error\":\"not found\"}");
            return;
        }
    }
    respond(fd, 400, "Bad Request", "{\"error\":\"bad request\"}");
}

int main(void) {
    sysroot = getenv("S9_SYSROOT");
    if (!sysroot) sysroot = "";
    const char *endpoint = getenv("S9_LISTEN");
    if (!endpoint) endpoint = "127.0.0.1:8090";
    char host[128]; int port = 8090;
    if (sscanf(endpoint, "%127[^:]:%d", host, &port) != 2 || port < 1 || port > 65535) return 2;
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM; hints.ai_flags = AI_PASSIVE;
    if (getaddrinfo(host, NULL, &hints, &res)) return 2;
    int server = socket(AF_INET, SOCK_STREAM, 0);
    if (server < 0) { freeaddrinfo(res); return 2; }
    int one = 1; setsockopt(server, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in addr = *(struct sockaddr_in *)res->ai_addr;
    addr.sin_port = htons((unsigned short)port);
    freeaddrinfo(res);
    if (bind(server, (struct sockaddr *)&addr, sizeof addr) || listen(server, 8)) { close(server); return 2; }
    listen_fd = server;
    signal(SIGTERM, stop_server); signal(SIGINT, stop_server); signal(SIGPIPE, SIG_IGN);
    while (!stopping) {
        int client = accept(server, NULL, NULL);
        if (client < 0) { if (errno == EINTR) continue; break; }
        handle(client); close(client);
    }
    if (!stopping) close(server);
    listen_fd = -1;
    return 0;
}
