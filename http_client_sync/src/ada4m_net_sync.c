#define _POSIX_C_SOURCE 200809L

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

int ada4m_sync_resolve(const char *host,
                       uint8_t *families,
                       uint8_t *addrs_16,
                       uint32_t *scopes,
                       int max_addrs,
                       int *out_count) {
    struct addrinfo hints;
    struct addrinfo *res = NULL;
    struct addrinfo *cur = NULL;
    int count = 0;

    if (out_count != NULL) {
        *out_count = 0;
    }
    if (host == NULL || host[0] == '\0' || families == NULL ||
        addrs_16 == NULL || scopes == NULL || out_count == NULL ||
        max_addrs <= 0) {
        return -1;
    }

    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    if (getaddrinfo(host, NULL, &hints, &res) != 0) {
        return -1;
    }

    for (cur = res; cur != NULL && count < max_addrs; cur = cur->ai_next) {
        uint8_t fam = 0;
        uint8_t raw[16];
        uint32_t scope = 0;
        int dup = 0;
        int i;

        memset(raw, 0, sizeof(raw));
        if (cur->ai_family == AF_INET &&
            cur->ai_addrlen >= (socklen_t)sizeof(struct sockaddr_in)) {
            const struct sockaddr_in *sa4 =
                (const struct sockaddr_in *)cur->ai_addr;
            fam = 4;
            memcpy(raw, &sa4->sin_addr, 4);
        } else if (cur->ai_family == AF_INET6 &&
                   cur->ai_addrlen >= (socklen_t)sizeof(struct sockaddr_in6)) {
            const struct sockaddr_in6 *sa6 =
                (const struct sockaddr_in6 *)cur->ai_addr;
            fam = 6;
            memcpy(raw, &sa6->sin6_addr, 16);
            scope = sa6->sin6_scope_id;
        } else {
            continue;
        }

        for (i = 0; i < count; i++) {
            if (families[i] == fam && scopes[i] == scope &&
                memcmp(&addrs_16[i * 16], raw, 16) == 0) {
                dup = 1;
                break;
            }
        }
        if (dup) {
            continue;
        }

        families[count] = fam;
        memcpy(&addrs_16[count * 16], raw, 16);
        scopes[count] = scope;
        count++;
    }

    freeaddrinfo(res);
    *out_count = count;
    return (count > 0) ? 0 : -1;
}

int ada4m_sync_connect_nb(uint8_t family,
                          const uint8_t *addr_16,
                          uint32_t scope_id,
                          uint16_t port,
                          int *out_fd,
                          int *out_in_progress) {
    int fd = -1;
    int flags = 0;
    int one = 1;
    int rc = -1;

    if (out_fd != NULL) {
        *out_fd = -1;
    }
    if (out_in_progress != NULL) {
        *out_in_progress = 0;
    }
    if (addr_16 == NULL || out_fd == NULL || out_in_progress == NULL) {
        return -1;
    }

    if (family == 4) {
        fd = socket(AF_INET, SOCK_STREAM, 0);
    } else if (family == 6) {
        fd = socket(AF_INET6, SOCK_STREAM, 0);
    } else {
        return -1;
    }
    if (fd < 0) {
        return -1;
    }

    flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        close(fd);
        return -1;
    }

    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, (socklen_t)sizeof(one));

    if (family == 4) {
        struct sockaddr_in sa4;
        memset(&sa4, 0, sizeof(sa4));
        sa4.sin_family = AF_INET;
        sa4.sin_port = htons(port);
        memcpy(&sa4.sin_addr, addr_16, 4);
        rc = connect(fd, (const struct sockaddr *)&sa4, (socklen_t)sizeof(sa4));
    } else {
        struct sockaddr_in6 sa6;
        memset(&sa6, 0, sizeof(sa6));
        sa6.sin6_family = AF_INET6;
        sa6.sin6_port = htons(port);
        memcpy(&sa6.sin6_addr, addr_16, 16);
        sa6.sin6_scope_id = scope_id;
        rc = connect(fd, (const struct sockaddr *)&sa6, (socklen_t)sizeof(sa6));
    }

    if (rc == 0) {
        *out_fd = fd;
        *out_in_progress = 0;
        return 0;
    }
    if (errno == EINPROGRESS) {
        *out_fd = fd;
        *out_in_progress = 1;
        return 0;
    }

    close(fd);
    return -1;
}

int64_t ada4m_sync_monotonic_sec(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || ts.tv_sec < 0) {
        return 0;
    }
    return (int64_t)ts.tv_sec;
}

uint64_t ada4m_sync_monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || ts.tv_sec < 0 ||
        ts.tv_nsec < 0) {
        return 0;
    }
    return ((uint64_t)ts.tv_sec * 1000ULL) +
           ((uint64_t)ts.tv_nsec / 1000000ULL);
}
