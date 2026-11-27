/* Minimal ADB-over-TCP client so the TV can control its Fire TV Stick.
 *
 *   mb120_adb KEYFILE HOST[:PORT] TIMEOUT_S shell COMMAND
 *   mb120_adb --find-dial UUID LOCAL_IPV4     (SSDP/DIAL discovery, prints IP)
 *   mb120_adb --sign KEYFILE HEX20            (selftest helper)
 *
 * Implements only what is needed: CNXN, RSA AUTH (signature, then public key
 * for first-time approval on the Fire TV screen), one shell stream.
 * Exit codes: 0 ok, 2 usage, 3 connect failed, 4 auth/approval failed,
 * 5 protocol error/timeout.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define A_CNXN 0x4e584e43u
#define A_AUTH 0x48545541u
#define A_OPEN 0x4e45504fu
#define A_OKAY 0x59414b4fu
#define A_CLSE 0x45534c43u
#define A_WRTE 0x45545257u
#define NL 64 /* 2048-bit RSA as 32-bit limbs */

static int sock = -1;

/* ---------- RSA private operation (Montgomery, 32-bit limbs) ---------- */
typedef uint32_t bn_t[NL];
static int bn_ge(const uint32_t *a, const uint32_t *b) {
    for (int i = NL - 1; i >= 0; i--) if (a[i] != b[i]) return a[i] > b[i];
    return 1;
}
static void bn_sub(uint32_t *a, const uint32_t *b) {
    uint64_t borrow = 0;
    for (int i = 0; i < NL; i++) {
        uint64_t d = (uint64_t)a[i] - b[i] - borrow;
        a[i] = (uint32_t)d; borrow = (d >> 63) & 1;
    }
}
static void montmul(uint32_t *r, const uint32_t *a, const uint32_t *b, const uint32_t *n, uint32_t n0inv) {
    uint32_t t[NL + 2];
    memset(t, 0, sizeof(t));
    for (int i = 0; i < NL; i++) {
        uint64_t c = 0;
        for (int j = 0; j < NL; j++) { c = (uint64_t)t[j] + (uint64_t)a[j] * b[i] + c; t[j] = (uint32_t)c; c >>= 32; }
        c += t[NL]; t[NL] = (uint32_t)c; t[NL + 1] = (uint32_t)(c >> 32);
        uint32_t m = t[0] * n0inv;
        c = ((uint64_t)t[0] + (uint64_t)m * n[0]) >> 32;
        for (int j = 1; j < NL; j++) { c = (uint64_t)t[j] + (uint64_t)m * n[j] + c; t[j - 1] = (uint32_t)c; c >>= 32; }
        c += t[NL]; t[NL - 1] = (uint32_t)c;
        t[NL] = t[NL + 1] + (uint32_t)(c >> 32); t[NL + 1] = 0;
    }
    if (t[NL] || bn_ge(t, n)) bn_sub(t, n);
    memcpy(r, t, NL * sizeof(uint32_t));
}
static int parse_hex_bn(const char *hex, uint32_t *out) {
    size_t len = strlen(hex);
    while (len && (hex[len - 1] == '\n' || hex[len - 1] == '\r')) len--;
    if (len == 0 || len > NL * 8) return -1;
    memset(out, 0, NL * sizeof(uint32_t));
    for (size_t i = 0; i < len; i++) {
        char ch = hex[len - 1 - i]; int v;
        if (ch >= '0' && ch <= '9') v = ch - '0';
        else if (ch >= 'a' && ch <= 'f') v = ch - 'a' + 10;
        else if (ch >= 'A' && ch <= 'F') v = ch - 'A' + 10;
        else return -1;
        out[i / 8] |= (uint32_t)v << (4 * (i % 8));
    }
    return 0;
}
struct key { bn_t n, d; char pub[1024]; };
static int load_key(const char *path, struct key *k) {
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    static char line[2048];
    int ok = fgets(line, sizeof(line), f) && !parse_hex_bn(line, k->n) &&
             fgets(line, sizeof(line), f) && !parse_hex_bn(line, k->d) &&
             fgets(k->pub, sizeof(k->pub), f);
    fclose(f);
    if (!ok || !(k->n[0] & 1)) return -1;
    size_t l = strlen(k->pub);
    while (l && (k->pub[l - 1] == '\n' || k->pub[l - 1] == '\r')) k->pub[--l] = 0;
    return l ? 0 : -1;
}
/* PKCS#1 v1.5 signature over a 20-byte token with the SHA-1 DigestInfo prefix,
 * exactly as adbd verifies it (RSA_verify(NID_sha1, token, ...)). */
static void rsa_sign_token(const struct key *k, const uint8_t token[20], uint8_t sig[256]) {
    static const uint8_t prefix[15] = {0x30,0x21,0x30,0x09,0x06,0x05,0x2b,0x0e,0x03,0x02,0x1a,0x05,0x00,0x04,0x14};
    uint8_t em[256];
    em[0] = 0; em[1] = 1;
    memset(em + 2, 0xff, 256 - 3 - 15 - 20);
    em[256 - 36] = 0;
    memcpy(em + 256 - 35, prefix, 15);
    memcpy(em + 256 - 20, token, 20);
    bn_t m, r2, one, x, acc;
    for (int i = 0; i < NL; i++)
        m[i] = (uint32_t)em[255 - 4*i] | (uint32_t)em[254 - 4*i] << 8 | (uint32_t)em[253 - 4*i] << 16 | (uint32_t)em[252 - 4*i] << 24;
    uint32_t inv = 1;
    for (int i = 0; i < 5; i++) inv *= 2 - k->n[0] * inv;
    uint32_t n0inv = (uint32_t)0 - inv;
    /* R^2 mod n by 4096 modular doublings of 1. */
    memset(r2, 0, sizeof(r2)); r2[0] = 1;
    for (int i = 0; i < 2 * 32 * NL; i++) {
        uint32_t carry = 0;
        for (int j = 0; j < NL; j++) { uint32_t v = r2[j]; r2[j] = (v << 1) | carry; carry = v >> 31; }
        if (carry || bn_ge(r2, k->n)) bn_sub(r2, k->n);
    }
    memset(one, 0, sizeof(one)); one[0] = 1;
    montmul(x, m, r2, k->n, n0inv);
    montmul(acc, r2, one, k->n, n0inv);
    int top = NL * 32 - 1;
    while (top > 0 && !((k->d[top / 32] >> (top % 32)) & 1)) top--;
    for (int bit = top; bit >= 0; bit--) {
        montmul(acc, acc, acc, k->n, n0inv);
        if ((k->d[bit / 32] >> (bit % 32)) & 1) montmul(acc, acc, x, k->n, n0inv);
    }
    montmul(acc, acc, one, k->n, n0inv);
    for (int i = 0; i < NL; i++) {
        sig[255 - 4*i] = (uint8_t)acc[i]; sig[254 - 4*i] = (uint8_t)(acc[i] >> 8);
        sig[253 - 4*i] = (uint8_t)(acc[i] >> 16); sig[252 - 4*i] = (uint8_t)(acc[i] >> 24);
    }
}

/* ---------- ADB transport ---------- */
/* 64-bit: a 32-bit long (ARM) would overflow after ~25 days of uptime. */
static int64_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000; }
static int io_full(int writing, uint8_t *buf, size_t n, int64_t deadline) {
    while (n) {
        int64_t left = deadline - now_ms();
        if (left <= 0) return -1;
        if (left > 60000) left = 60000;
        struct pollfd p = { sock, (short)(writing ? POLLOUT : POLLIN), 0 };
        int r = poll(&p, 1, (int)left);
        if (r == 0) continue;
        if (r < 0 && errno == EINTR) continue;
        if (r <= 0) return -1;
        ssize_t k = writing ? send(sock, buf, n, MSG_NOSIGNAL) : recv(sock, buf, n, 0);
        if (k < 0 && (errno == EINTR || errno == EAGAIN)) continue;
        if (k <= 0) return -1;
        buf += k; n -= (size_t)k;
    }
    return 0;
}
static void put32(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24); }
static uint32_t get32(const uint8_t *p) { return p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static int send_msg(uint32_t cmd, uint32_t a0, uint32_t a1, const void *data, uint32_t len, int64_t deadline) {
    uint8_t h[24]; uint32_t sum = 0;
    for (uint32_t i = 0; i < len; i++) sum += ((const uint8_t *)data)[i];
    put32(h, cmd); put32(h + 4, a0); put32(h + 8, a1); put32(h + 12, len); put32(h + 16, sum); put32(h + 20, cmd ^ 0xffffffffu);
    if (io_full(1, h, 24, deadline)) return -1;
    return len ? io_full(1, (uint8_t *)data, len, deadline) : 0;
}
struct msg { uint32_t cmd, a0, a1, len; };
static uint8_t payload[1024 * 1024];
static int recv_msg(struct msg *m, int64_t deadline) {
    uint8_t h[24];
    if (io_full(0, h, 24, deadline)) return -1;
    m->cmd = get32(h); m->a0 = get32(h + 4); m->a1 = get32(h + 8); m->len = get32(h + 12);
    if ((m->cmd ^ 0xffffffffu) != get32(h + 20) || m->len > sizeof(payload)) return -2;
    return m->len ? io_full(0, payload, m->len, deadline) : 0;
}
static int tcp_connect(const char *host, int port, int ms) {
    struct sockaddr_in a = {0};
    a.sin_family = AF_INET; a.sin_port = htons((uint16_t)port);
    if (inet_pton(AF_INET, host, &a.sin_addr) != 1) return -1;
    int s = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (s < 0) return -1;
    fcntl(s, F_SETFL, O_NONBLOCK);
    if (connect(s, (struct sockaddr *)&a, sizeof(a)) < 0 && errno != EINPROGRESS) { close(s); return -1; }
    struct pollfd p = { s, POLLOUT, 0 };
    int err = 0; socklen_t el = sizeof(err);
    if (poll(&p, 1, ms) != 1 || getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &el) || err) { close(s); return -1; }
    return s;
}
static int adb_shell(const struct key *k, const char *host, int port, int timeout_s, const char *cmd) {
    /* timeout 0 streams until the stick closes the connection (watcher mode);
     * the handshake itself must still finish within 60 s. */
    int64_t deadline = now_ms() + (timeout_s ? timeout_s : 60) * 1000LL;
    sock = tcp_connect(host, port, 3000);
    if (sock < 0) { fprintf(stderr, "Cannot connect to %s:%d\n", host, port); return 3; }
    int on = 1;
    setsockopt(sock, SOL_SOCKET, SO_KEEPALIVE, &on, sizeof(on));
    static const char banner[] = "host::\0";
    if (send_msg(A_CNXN, 0x01000001u, 256 * 1024, banner, sizeof(banner) - 1, deadline)) return 5;
    int sent_sig = 0, sent_pub = 0;
    struct msg m;
    for (;;) {
        if (recv_msg(&m, deadline)) { fprintf(stderr, sent_pub ? "Not approved on the Fire TV in time\n" : "No ADB handshake\n"); return sent_pub ? 4 : 5; }
        if (m.cmd == A_CNXN) break;
        if (m.cmd != A_AUTH || m.a0 != 1 || m.len != 20) continue;
        if (!sent_sig) {
            uint8_t sig[256]; rsa_sign_token(k, payload, sig);
            if (send_msg(A_AUTH, 2, 0, sig, 256, deadline)) return 5;
            sent_sig = 1;
        } else if (!sent_pub) {
            fprintf(stderr, "Key not yet trusted: accept \"Allow USB debugging\" on the Fire TV screen\n");
            if (send_msg(A_AUTH, 3, 0, k->pub, (uint32_t)strlen(k->pub) + 1, deadline)) return 5;
            sent_pub = 1;
        } else { fprintf(stderr, "Fire TV rejected the key\n"); return 4; }
    }
    /* "--pty CMD": run CMD in an interactive (terminal) shell so programs such
     * as logcat line-buffer their output instead of holding events back. */
    int pty = !strncmp(cmd, "--pty ", 6);
    char open[4096];
    int n = pty ? snprintf(open, sizeof(open), "shell:") : snprintf(open, sizeof(open), "shell:%s", cmd);
    if (n <= 0 || (size_t)n >= sizeof(open)) return 2;
    if (send_msg(A_OPEN, 1, 0, open, (uint32_t)n + 1, deadline)) return 5;
    if (!timeout_s) deadline = INT64_MAX / 2;
    uint32_t remote = 0;
    for (;;) {
        if (recv_msg(&m, deadline)) { fprintf(stderr, "Shell stream timed out\n"); return 5; }
        if (m.cmd == A_OKAY) {
            if (pty && !remote) {
                char line[4096];
                int l = snprintf(line, sizeof(line), "exec %s\n", cmd + 6);
                if (l <= 0 || (size_t)l >= sizeof(line) || send_msg(A_WRTE, 1, m.a0, line, (uint32_t)l, deadline)) return 5;
            }
            remote = m.a0;
        }
        else if (m.cmd == A_WRTE) {
            fwrite(payload, 1, m.len, stdout);
            if (!timeout_s) fflush(stdout);
            remote = m.a0;
            if (send_msg(A_OKAY, 1, remote, NULL, 0, deadline)) return 5;
        } else if (m.cmd == A_CLSE) {
            send_msg(A_CLSE, 1, m.a0, NULL, 0, deadline);
            break;
        }
    }
    fflush(stdout);
    close(sock);
    return 0;
}

/* ---------- DIAL/SSDP discovery (finds the stick after a DHCP change) ---------- */
static int find_dial(const char *uuid, const char *local_ip) {
    int s = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    struct in_addr ifa;
    if (s < 0 || inet_pton(AF_INET, local_ip, &ifa) != 1) return 2;
    setsockopt(s, IPPROTO_IP, IP_MULTICAST_IF, &ifa, sizeof(ifa));
    struct sockaddr_in local = {0}; local.sin_family = AF_INET; local.sin_addr = ifa;
    if (bind(s, (struct sockaddr *)&local, sizeof(local)) < 0) return 3;
    static const char q[] = "M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: \"ssdp:discover\"\r\n"
                            "MX: 2\r\nST: urn:dial-multiscreen-org:service:dial:1\r\n\r\n";
    struct sockaddr_in g = {0}; g.sin_family = AF_INET; g.sin_port = htons(1900);
    inet_pton(AF_INET, "239.255.255.250", &g.sin_addr);
    for (int i = 0; i < 2; i++) sendto(s, q, sizeof(q) - 1, 0, (struct sockaddr *)&g, sizeof(g));
    int64_t deadline = now_ms() + 3500;
    char seen[16][64]; int nseen = 0;
    while (now_ms() < deadline) {
        struct pollfd p = { s, POLLIN, 0 };
        if (poll(&p, 1, (int)(deadline - now_ms())) <= 0) break;
        char buf[1500]; struct sockaddr_in from; socklen_t fl = sizeof(from);
        ssize_t r = recvfrom(s, buf, sizeof(buf) - 1, 0, (struct sockaddr *)&from, &fl);
        if (r <= 0) continue;
        buf[r] = 0;
        char *loc = strcasestr(buf, "\nlocation:");
        if (!loc) continue;
        loc += 10; while (*loc == ' ') loc++;
        char host[64]; int port = 80; char path[256] = "/";
        if (sscanf(loc, "http://%63[^:/\r\n]:%d%255[^\r\n]", host, &port, path) < 2) continue;
        int dup = 0;
        for (int i = 0; i < nseen; i++) if (!strcmp(seen[i], loc)) dup = 1;
        if (dup || nseen >= 16) continue;
        snprintf(seen[nseen++], 64, "%.63s", loc);
        sock = tcp_connect(host, port, 1500);
        if (sock < 0) continue;
        char req[400]; int n = snprintf(req, sizeof(req), "GET %s HTTP/1.0\r\nHost: %s:%d\r\n\r\n", path, host, port);
        int64_t d2 = now_ms() + 2000;
        if (n > 0 && !io_full(1, (uint8_t *)req, (size_t)n, d2)) {
            static char body[16384]; size_t got = 0;
            for (;;) {
                struct pollfd pp = { sock, POLLIN, 0 };
                if (poll(&pp, 1, (int)(d2 - now_ms() > 0 ? d2 - now_ms() : 0)) <= 0) break;
                ssize_t k = recv(sock, body + got, sizeof(body) - 1 - got, 0);
                if (k <= 0) break;
                got += (size_t)k; if (got >= sizeof(body) - 1) break;
            }
            body[got] = 0;
            if (strstr(body, uuid)) { printf("%s\n", host); close(sock); return 0; }
        }
        close(sock);
    }
    return 1;
}

int main(int argc, char **argv) {
    if (argc == 4 && !strcmp(argv[1], "--find-dial")) return find_dial(argv[2], argv[3]);
    if (argc == 4 && !strcmp(argv[1], "--sign")) {
        struct key k; uint8_t tok[20], sig[256];
        if (load_key(argv[2], &k) || strlen(argv[3]) != 40) return 2;
        for (int i = 0; i < 20; i++) { unsigned v; sscanf(argv[3] + 2*i, "%2x", &v); tok[i] = (uint8_t)v; }
        rsa_sign_token(&k, tok, sig);
        for (int i = 0; i < 256; i++) printf("%02x", sig[i]);
        printf("\n");
        return 0;
    }
    if (argc != 6 || strcmp(argv[4], "shell")) {
        fprintf(stderr, "Usage: %s KEYFILE HOST[:PORT] TIMEOUT_S shell COMMAND | --find-dial UUID LOCAL_IP\n", argv[0]);
        return 2;
    }
    struct key k;
    if (load_key(argv[1], &k)) { fprintf(stderr, "Cannot read ADB key\n"); return 2; }
    char host[64]; int port = 5555;
    if (sscanf(argv[2], "%63[^:]:%d", host, &port) < 1) return 2;
    int t = atoi(argv[3]);
    if (t < 0 || t > 300) return 2; /* 0 = stream until the stick closes it */
    return adb_shell(&k, host, port, t, argv[5]);
}
