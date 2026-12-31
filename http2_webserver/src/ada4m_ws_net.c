#define _POSIX_C_SOURCE 200809L

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

int ada4m_ws_connect_nb(uint8_t family,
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

int ada4m_ws_udp_open_nb_ep(uint8_t family,
                            const uint8_t *addr_16,
                            uint16_t port,
                            int *out_fd) {
    int fd = -1;
    int flags = 0;
    int rc = -1;

    if (out_fd != NULL) {
        *out_fd = -1;
    }
    if (addr_16 == NULL || out_fd == NULL || port == 0) {
        return -1;
    }

    if (family == 4) {
        fd = socket(AF_INET, SOCK_DGRAM, 0);
    } else if (family == 6) {
        fd = socket(AF_INET6, SOCK_DGRAM, 0);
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
        rc = connect(fd, (const struct sockaddr *)&sa6, (socklen_t)sizeof(sa6));
    }

    if (rc != 0) {
        close(fd);
        return -1;
    }

    *out_fd = fd;
    return 0;
}

int ada4m_ws_udp_open_nb(const uint8_t *ns_ipv4_4,
                         uint16_t port,
                         int *out_fd) {
    uint8_t addr_16[16];
    if (ns_ipv4_4 == NULL) {
        if (out_fd != NULL) {
            *out_fd = -1;
        }
        return -1;
    }
    memset(addr_16, 0, sizeof(addr_16));
    memcpy(addr_16, ns_ipv4_4, 4);
    return ada4m_ws_udp_open_nb_ep(4, addr_16, port, out_fd);
}

int ada4m_ws_udp_send_nb(int fd, const uint8_t *buf, int len, int *out_sent) {
    ssize_t n;

    if (out_sent != NULL) {
        *out_sent = 0;
    }
    if (fd < 0 || buf == NULL || len <= 0 || out_sent == NULL) {
        return -1;
    }

    n = send(fd, buf, (size_t)len, MSG_NOSIGNAL);
    if (n < 0) {
        return -1;
    }
    *out_sent = (int)n;
    return 0;
}

int ada4m_ws_udp_recv_nb(int fd,
                         uint8_t *buf,
                         int cap,
                         int *out_len,
                         int *out_would_block) {
    ssize_t n;

    if (out_len != NULL) {
        *out_len = 0;
    }
    if (out_would_block != NULL) {
        *out_would_block = 0;
    }
    if (fd < 0 || buf == NULL || cap <= 0 || out_len == NULL ||
        out_would_block == NULL) {
        return -1;
    }

    n = recv(fd, buf, (size_t)cap, 0);
    if (n < 0) {
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            *out_would_block = 1;
            return 0;
        }
        return -1;
    }
    *out_len = (int)n;
    return 0;
}

int64_t ada4m_ws_monotonic_sec(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || ts.tv_sec < 0) {
        return 0;
    }
    return (int64_t)ts.tv_sec;
}

uint64_t ada4m_ws_monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0 || ts.tv_sec < 0) {
        return 0;
    }
    return ((uint64_t)ts.tv_sec * 1000ULL) +
           ((uint64_t)ts.tv_nsec / 1000000ULL);
}
