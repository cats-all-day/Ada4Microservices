#include "ada4m_tls.h"

#include <limits.h>
#include <pthread.h>
#include <s2n.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>

struct ada4m_tls_conn {
    struct s2n_config *config;
    struct s2n_connection *s2n;
    int handshake_done;
};

static pthread_once_t g_init_once = PTHREAD_ONCE_INIT;
static int g_init_status = ADA4M_TLS_ERR_INIT;

static void do_s2n_init(void) {
    (void)signal(SIGPIPE, SIG_IGN);
    if (s2n_init() == S2N_SUCCESS) {
        g_init_status = ADA4M_TLS_OK;
    } else {
        g_init_status = ADA4M_TLS_ERR_INIT;
    }
}

static int map_s2n_error(s2n_blocked_status blocked) {
    int err = s2n_errno;
    int err_type = s2n_error_get_type(err);
    s2n_errno = S2N_ERR_T_OK;

    switch (err_type) {
    case S2N_ERR_T_BLOCKED:
        if (blocked == S2N_BLOCKED_ON_WRITE) {
            return ADA4M_TLS_WANT_WRITE;
        }
        return ADA4M_TLS_WANT_READ;
    case S2N_ERR_T_CLOSED:
        return ADA4M_TLS_EOF;
    case S2N_ERR_T_IO:
        return ADA4M_TLS_ERR_IO;
    case S2N_ERR_T_ALERT:
        return ADA4M_TLS_ERR_ALERT;
    case S2N_ERR_T_PROTO:
        return ADA4M_TLS_ERR_PROTO;
    case S2N_ERR_T_USAGE:
        return ADA4M_TLS_ERR_INVALID;
    case S2N_ERR_T_INTERNAL:
    default:
        return ADA4M_TLS_ERR_INTERNAL;
    }
}

int ada4m_tls_init(void) {
    if (pthread_once(&g_init_once, do_s2n_init) != 0) {
        return ADA4M_TLS_ERR_INIT;
    }
    return g_init_status;
}

int ada4m_tls_client_open(int fd,
                          const char *server_name,
                          const char *ca_file,
                          ada4m_tls_conn **out_conn) {
    return ada4m_tls_client_open_alpn(
        fd, server_name, ca_file, ADA4M_TLS_ALPN_NONE, out_conn);
}

int ada4m_tls_client_open_alpn(int fd,
                               const char *server_name,
                               const char *ca_file,
                               int alpn_mode,
                               ada4m_tls_conn **out_conn) {
    struct ada4m_tls_conn *wrapper = NULL;
    struct s2n_config *cfg = NULL;
    struct s2n_connection *conn = NULL;
    static const char *const k_alpn_http1[] = { "http/1.1" };
    static const char *const k_alpn_h2_http1[] = { "h2", "http/1.1" };
    static const char *const k_alpn_h2[] = { "h2" };

    if (out_conn == NULL) {
        return ADA4M_TLS_ERR_INVALID;
    }
    *out_conn = NULL;

    if (fd < 0 || server_name == NULL || server_name[0] == '\0') {
        return ADA4M_TLS_ERR_INVALID;
    }

    if (alpn_mode < ADA4M_TLS_ALPN_NONE || alpn_mode > ADA4M_TLS_ALPN_H2) {
        return ADA4M_TLS_ERR_INVALID;
    }

    if (ada4m_tls_init() != ADA4M_TLS_OK) {
        return ADA4M_TLS_ERR_INIT;
    }

    wrapper = (struct ada4m_tls_conn *)calloc(1, sizeof(*wrapper));
    if (wrapper == NULL) {
        return ADA4M_TLS_ERR_INTERNAL;
    }

    if (ca_file != NULL && ca_file[0] != '\0') {
        cfg = s2n_config_new_minimal();
        if (cfg == NULL) {
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
        if (s2n_config_set_verification_ca_location(cfg, ca_file, NULL) != S2N_SUCCESS) {
            s2n_config_free(cfg);
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
    } else {
        cfg = s2n_config_new();
        if (cfg == NULL) {
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
    }

    if (s2n_config_set_cipher_preferences(cfg, "default_tls13") != S2N_SUCCESS) {
        s2n_config_free(cfg);
        free(wrapper);
        return ADA4M_TLS_ERR_CONFIG;
    }

    if (alpn_mode == ADA4M_TLS_ALPN_HTTP1_1) {
        if (s2n_config_set_protocol_preferences(cfg, k_alpn_http1, 1) != S2N_SUCCESS) {
            s2n_config_free(cfg);
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
    } else if (alpn_mode == ADA4M_TLS_ALPN_H2_HTTP1_1) {
        if (s2n_config_set_protocol_preferences(cfg, k_alpn_h2_http1, 2) != S2N_SUCCESS) {
            s2n_config_free(cfg);
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
    } else if (alpn_mode == ADA4M_TLS_ALPN_H2) {
        if (s2n_config_set_protocol_preferences(cfg, k_alpn_h2, 1) != S2N_SUCCESS) {
            s2n_config_free(cfg);
            free(wrapper);
            return ADA4M_TLS_ERR_CONFIG;
        }
    }

    conn = s2n_connection_new(S2N_CLIENT);
    if (conn == NULL) {
        s2n_config_free(cfg);
        free(wrapper);
        return ADA4M_TLS_ERR_INTERNAL;
    }

    if (s2n_connection_set_config(conn, cfg) != S2N_SUCCESS ||
        s2n_connection_set_blinding(conn, S2N_SELF_SERVICE_BLINDING) != S2N_SUCCESS ||
        s2n_set_server_name(conn, server_name) != S2N_SUCCESS ||
        s2n_connection_set_fd(conn, fd) != S2N_SUCCESS) {
        s2n_connection_free(conn);
        s2n_config_free(cfg);
        free(wrapper);
        return ADA4M_TLS_ERR_CONFIG;
    }

    wrapper->config = cfg;
    wrapper->s2n = conn;
    wrapper->handshake_done = 0;
    *out_conn = wrapper;
    return ADA4M_TLS_OK;
}

int ada4m_tls_get_alpn(ada4m_tls_conn *conn, int *out_alpn) {
    const char *proto = NULL;

    if (out_alpn != NULL) {
        *out_alpn = ADA4M_TLS_ALPN_NEG_NONE;
    }
    if (conn == NULL || conn->s2n == NULL || out_alpn == NULL ||
        !conn->handshake_done) {
        return ADA4M_TLS_ERR_INVALID;
    }

    proto = s2n_get_application_protocol(conn->s2n);
    if (proto == NULL || proto[0] == '\0') {
        *out_alpn = ADA4M_TLS_ALPN_NEG_NONE;
    } else if (strcmp(proto, "h2") == 0) {
        *out_alpn = ADA4M_TLS_ALPN_NEG_H2;
    } else if (strcmp(proto, "http/1.1") == 0) {
        *out_alpn = ADA4M_TLS_ALPN_NEG_HTTP1_1;
    } else {
        *out_alpn = ADA4M_TLS_ALPN_NEG_OTHER;
    }
    return ADA4M_TLS_OK;
}

int ada4m_tls_handshake(ada4m_tls_conn *conn) {
    s2n_blocked_status blocked = S2N_NOT_BLOCKED;

    if (conn == NULL || conn->s2n == NULL) {
        return ADA4M_TLS_ERR_INVALID;
    }
    if (conn->handshake_done) {
        return ADA4M_TLS_OK;
    }

    if (s2n_negotiate(conn->s2n, &blocked) == S2N_SUCCESS) {
        conn->handshake_done = 1;
        return ADA4M_TLS_OK;
    }

    return map_s2n_error(blocked);
}

int ada4m_tls_read(ada4m_tls_conn *conn,
                   uint8_t *buf,
                   size_t buf_len,
                   size_t *out_read) {
    s2n_blocked_status blocked = S2N_NOT_BLOCKED;
    ssize_t clamped = 0;
    ssize_t n = 0;

    if (out_read != NULL) {
        *out_read = 0;
    }
    if (conn == NULL || conn->s2n == NULL || buf == NULL ||
        out_read == NULL || buf_len == 0 || !conn->handshake_done) {
        return ADA4M_TLS_ERR_INVALID;
    }

    clamped = (buf_len > (size_t)INT_MAX) ? (ssize_t)INT_MAX : (ssize_t)buf_len;
    n = s2n_recv(conn->s2n, buf, clamped, &blocked);
    if (n > 0) {
        *out_read = (size_t)n;
        return ADA4M_TLS_OK;
    }
    if (n == 0) {
        *out_read = 0;
        return ADA4M_TLS_EOF;
    }

    return map_s2n_error(blocked);
}

int ada4m_tls_write(ada4m_tls_conn *conn,
                    const uint8_t *buf,
                    size_t buf_len,
                    size_t *out_written) {
    s2n_blocked_status blocked = S2N_NOT_BLOCKED;
    ssize_t clamped = 0;
    ssize_t n = 0;

    if (out_written != NULL) {
        *out_written = 0;
    }
    if (conn == NULL || conn->s2n == NULL || buf == NULL ||
        out_written == NULL || buf_len == 0 || !conn->handshake_done) {
        return ADA4M_TLS_ERR_INVALID;
    }

    clamped = (buf_len > (size_t)INT_MAX) ? (ssize_t)INT_MAX : (ssize_t)buf_len;
    n = s2n_send(conn->s2n, buf, clamped, &blocked);
    if (n > 0) {
        *out_written = (size_t)n;
        return ADA4M_TLS_OK;
    }

    return map_s2n_error(blocked);
}

int ada4m_tls_close(ada4m_tls_conn *conn) {
    s2n_blocked_status blocked = S2N_NOT_BLOCKED;

    if (conn == NULL) {
        return ADA4M_TLS_OK;
    }

    if (conn->s2n != NULL) {
        if (conn->handshake_done) {
            (void)s2n_shutdown_send(conn->s2n, &blocked);
        }
        (void)s2n_connection_free(conn->s2n);
        conn->s2n = NULL;
    }

    if (conn->config != NULL) {
        (void)s2n_config_free(conn->config);
        conn->config = NULL;
    }

    free(conn);
    return ADA4M_TLS_OK;
}
