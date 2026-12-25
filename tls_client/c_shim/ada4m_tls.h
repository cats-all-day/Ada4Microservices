#ifndef ADA4M_TLS_H
#define ADA4M_TLS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Minimal flat client-only TLS C shim over s2n-tls + AWS-LC.
 *
 * Intentionally excludes server-side TLS, certificate-chain management,
 * hot-reloading, and SNI multi-cert selection.
 */

typedef enum {
    ADA4M_TLS_OK           = 0,
    ADA4M_TLS_WANT_READ    = 1,
    ADA4M_TLS_WANT_WRITE   = 2,
    ADA4M_TLS_EOF          = 3,
    ADA4M_TLS_ERR_INVALID  = -1,
    ADA4M_TLS_ERR_INIT     = -2,
    ADA4M_TLS_ERR_CONFIG   = -3,
    ADA4M_TLS_ERR_IO       = -4,
    ADA4M_TLS_ERR_ALERT    = -5,
    ADA4M_TLS_ERR_PROTO    = -6,
    ADA4M_TLS_ERR_INTERNAL = -7
} ada4m_tls_status;

typedef enum {
    ADA4M_TLS_ALPN_NONE       = 0,
    ADA4M_TLS_ALPN_HTTP1_1    = 1,
    ADA4M_TLS_ALPN_H2_HTTP1_1 = 2,
    ADA4M_TLS_ALPN_H2         = 3
} ada4m_tls_alpn_mode;

typedef enum {
    ADA4M_TLS_ALPN_NEG_NONE    = 0,
    ADA4M_TLS_ALPN_NEG_HTTP1_1 = 1,
    ADA4M_TLS_ALPN_NEG_H2      = 2,
    ADA4M_TLS_ALPN_NEG_OTHER   = 3
} ada4m_tls_negotiated_alpn;

typedef struct ada4m_tls_conn ada4m_tls_conn;

/*
 * Initialize the s2n-tls / AWS-LC runtime.
 * Thread-safe and idempotent: subsequent calls return ADA4M_TLS_OK.
 */
int ada4m_tls_init(void);

/*
 * Open a client-only TLS connection bound to an already-connected socket fd.
 *
 * - fd:          non-negative connected socket descriptor (caller retains
 *                ownership; ada4m_tls_close() does not close fd).
 * - server_name: non-empty NUL-terminated hostname for SNI and X.509 host
 *                verification.
 * - ca_file:     optional NUL-terminated path to a PEM CA file; pass NULL or
 *                "" to use the default system trust store.
 * - out_conn:    receives the allocated connection handle on ADA4M_TLS_OK.
 */
int ada4m_tls_client_open(int fd,
                          const char *server_name,
                          const char *ca_file,
                          ada4m_tls_conn **out_conn);

/*
 * Open a client-only TLS connection with an explicit ALPN preference mode.
 */
int ada4m_tls_client_open_alpn(int fd,
                               const char *server_name,
                               const char *ca_file,
                               int alpn_mode,
                               ada4m_tls_conn **out_conn);

/*
 * Query the negotiated ALPN protocol after a completed handshake.
 * Writes one of ada4m_tls_negotiated_alpn into *out_alpn on ADA4M_TLS_OK.
 */
int ada4m_tls_get_alpn(ada4m_tls_conn *conn, int *out_alpn);

/*
 * Perform or resume the client TLS handshake.
 */
int ada4m_tls_handshake(ada4m_tls_conn *conn);

/*
 * Read up to buf_len decrypted application bytes into buf.
 * On ADA4M_TLS_OK, *out_read is > 0 and <= buf_len.
 * On ADA4M_TLS_EOF, ADA4M_TLS_WANT_READ, or ADA4M_TLS_WANT_WRITE,
 * *out_read is 0.
 */
int ada4m_tls_read(ada4m_tls_conn *conn,
                   uint8_t *buf,
                   size_t buf_len,
                   size_t *out_read);

/*
 * Write up to buf_len plaintext application bytes from buf.
 * On ADA4M_TLS_OK, *out_written is > 0 and <= buf_len.
 * On ADA4M_TLS_WANT_READ or ADA4M_TLS_WANT_WRITE, *out_written is 0.
 */
int ada4m_tls_write(ada4m_tls_conn *conn,
                    const uint8_t *buf,
                    size_t buf_len,
                    size_t *out_written);

/*
 * Send a best-effort TLS close_notify (if handshake completed) and release
 * all s2n-tls connection and config resources. Safe to call with NULL.
 * Does not close the underlying OS socket fd.
 */
int ada4m_tls_close(ada4m_tls_conn *conn);

#ifdef __cplusplus
}
#endif

#endif /* ADA4M_TLS_H */
