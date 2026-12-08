# Appendix C: Settings

[Contents](README.md)

Every connection setting, by its name in `Options`, a URI's query and a
service file; the environment's variable that gives it, if one does;
what it says; and its default. Then the settings of a pool.

| Setting | Variable | What it says | Default |
|---|---|---|---|
| `host` | TURBOREL_HOST | The servers, comma-separated; each may carry its port as `name:port`, an IPv6 address as `[address]:port`; a path names a Unix socket, on Windows a named pipe | `localhost` |
| `port` | TURBOREL_PORT | The port of each host that carries none: one for all, or one each, comma-separated | 7422 |
| `user` | TURBOREL_USER | The user to connect as | none: it must be given |
| `password` | TURBOREL_PASSWORD | The user's password | the password file's |
| `tls_mode` | TURBOREL_TLS_MODE | `disable`, `prefer`, `require`, `verify-ca` or `verify-full`; a Unix socket or named pipe uses no TLS | `verify-full` |
| `channel_binding` | | `disable`, `prefer` or `require` | `require` for SCRAM over TLS that `verify-ca` or `verify-full` verifies, else `prefer` |
| `application_name` | TURBOREL_APPLICATION_NAME | The program's name, sent as the connection attribute `application` | none |
| `connect_timeout` | TURBOREL_CONNECT_TIMEOUT | Whole seconds each step of connecting waits; 0 for no limit | 30 |
| `service` | TURBOREL_SERVICE | The section of the service file to read | none |
| `service_file` | TURBOREL_SERVICE_FILE | The service file | `~/.turborel_service.conf` |
| `passfile` | TURBOREL_PASSFILE | The password file | `~/.turborel_pass` |
| `target` | | `any`, `read-write` or `read-only` | `any` |
| `load_balance` | | `disable`, the hosts tried in order, or `random` | `disable` |
| `tls_roots` | TURBOREL_TLS_ROOTS | A PEM file of the certificate authorities trusted | none |
| `tls_system_roots` | | `true` to trust the platform's authorities too | `false` |
| `tls_certificate`, `tls_key` | | PEM files of the client's certificate chain and key, to present | none |
| `server_name` | | The name the server's certificate is checked against | the host's |
| `tls_least_version` | | `1.2` or `1.3`, the least version of TLS taken | `1.3` |
| `tls_key_exchange` | | The key exchange groups offered, by commas, in order, in any case; those OpenSSL lacks left out | `X25519MLKEM768,X25519,SECP256R1,SECP384R1` |
| `database` | TURBOREL_DATABASE | The database, of those the server serves, an identifier; a URI's path names it too; on a node of a cluster a range's, `RANGE_n` (Turborel's RULES.md D3619) | none, the server's default, or a node's default range |
| `role` | TURBOREL_ROLE | The role the session sets as it signs in, as SET ROLE of it would | none, the user's default role |
| `range` | TURBOREL_RANGE | The range of a cluster the connection is for, a whole number from 1, sent as Hello's attribute `range`; a server that is no node of a cluster refuses it, 08004 (Turborel's RULES.md D3610); with no range nor database, a node's default range (D3619) | none |

A variable set but empty gives nothing. A service's section cannot set
`service` or `service_file`.

## A pool's settings

A `PoolConfig`'s fields, `PoolConfig.default` giving each its default.

| Field | What it says | Default |
|---|---|---|
| `max` | The most connections made at once, handed out and idle | 10 |
| `max_idle` | The most kept idle | 10 |
| `idle_timeout` | Seconds one may stay idle; `nil` for as long as it lives | 600, ten minutes |
| `max_lifetime` | Seconds one lives from when it was made; `nil` for no limit | 3600, an hour |
| `wait` | Seconds `get` waits for one to come back | 30 |
| `check` | Whether an idle connection is checked to answer before it is handed out | `true` |
| `reset` | Statements run as each comes back, after the pool's own | none |
