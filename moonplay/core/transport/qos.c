#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
typedef void *socket_fd;
#else
#include <sys/socket.h>
#include <netinet/in.h>
typedef int socket_fd;
#endif
#include <moonbit.h>

#ifdef _WIN32
#include <stdio.h>
#include <string.h>

/* The bytes returned by AcceptEx are provider-specific. Query the connected
 * socket after async has installed SO_UPDATE_ACCEPT_CONTEXT. */
MOONBIT_FFI_EXPORT
moonbit_bytes_t moonplay_accepted_peer(socket_fd fd) {
    struct sockaddr_storage address = {0};
    int size = sizeof(address);
    char ip[INET6_ADDRSTRLEN], text[INET6_ADDRSTRLEN + 10];
    if (getpeername((SOCKET)fd, (struct sockaddr *)&address, &size) != 0)
        return moonbit_make_bytes(0, 0);
    int n;
    if (address.ss_family == AF_INET) {
        const struct sockaddr_in *a = (const struct sockaddr_in *)&address;
        if (!inet_ntop(AF_INET, &a->sin_addr, ip, sizeof(ip)))
            return moonbit_make_bytes(0, 0);
        n = snprintf(text, sizeof(text), "%s:%u", ip, (unsigned)ntohs(a->sin_port));
    } else if (address.ss_family == AF_INET6) {
        const struct sockaddr_in6 *a = (const struct sockaddr_in6 *)&address;
        if (!inet_ntop(AF_INET6, &a->sin6_addr, ip, sizeof(ip)))
            return moonbit_make_bytes(0, 0);
        n = snprintf(text, sizeof(text), "[%s]:%u", ip, (unsigned)ntohs(a->sin6_port));
    } else {
        return moonbit_make_bytes(0, 0);
    }
    if (n <= 0 || (size_t)n >= sizeof(text))
        return moonbit_make_bytes(0, 0);
    moonbit_bytes_t out = moonbit_make_bytes_raw(n);
    memcpy(out, text, (size_t)n);
    return out;
}
#endif

/* Marking is best effort. A platform may reject DSCP or rewrite it later.
 * Return only the result of the DSCP request, independently of SO_SNDBUF. */
MOONBIT_FFI_EXPORT
int32_t moonplay_mark_socket(socket_fd fd, int32_t ipv6, int32_t audio) {
#ifdef _WIN32
    const SOCKET s = (SOCKET)fd;
#else
    const int s = fd;
#endif
    const int tos = audio ? 0x88 : 0xb8;
    const int bytes = 16 * 1024;
    if (audio)
        (void)setsockopt(s, SOL_SOCKET, SO_SNDBUF, (const char *)&bytes, sizeof(bytes));
    if (ipv6) {
#ifdef IPV6_TCLASS
        return setsockopt(s, IPPROTO_IPV6, IPV6_TCLASS, (const char *)&tos, sizeof(tos)) == 0;
#else
        return 0;
#endif
    }
    return setsockopt(s, IPPROTO_IP, IP_TOS, (const char *)&tos, sizeof(tos)) == 0;
}
