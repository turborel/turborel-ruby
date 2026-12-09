# Connections

[Contents](README.md)

## NAME

`Turborel::Client`: connections to a server, the low-level client's.

## SYNOPSIS

```ruby
Turborel::Client.connect_to(target, user:, mechanism:, timeouts: DEFAULT_TIMEOUTS, offer: Offers.default)
Turborel::Client.connect(host, port = 7422, user:, mechanism:)
Turborel::Client.connect_local(path, user:, mechanism:)
Turborel::Client::Connection.open(io, user:, mechanism:, offer: Offers.default)
Turborel::Client::Connection.open_within(io, user:, mechanism:, timeouts: DEFAULT_TIMEOUTS, offer: Offers.default)

Turborel::Client::Targets.tcp(host, port = 7422)
Turborel::Client::Targets.local(path)
Turborel::Client::Targets.tls(host, port, server_name:, context:)
Turborel::Client::TLS.context(roots: nil, platform: false, certificate: nil, key: nil,
                              least: :tls13, groups: TLS::GROUPS, identity: nil)
Turborel::Client::Identity.from_pem(chain, key) | .from_der(chain, key)
Turborel::Client::Timeouts.new(connect:, read:)
Turborel::Client::Offers.default | .none | .compressed(offer) | .attribute(offer, name, value)
offer.with(database: nil, role: nil)
connection.change_user(user, mechanism, role: nil)

Turborel::Client::Trust.new
Turborel::Client::Password.new(password)
Turborel::Client::Certificate.new
Turborel::Client::Scram.new(password, clear: false, binding: :prefer, cache: nil)
Turborel::Client::KeyCache.new

connection.authorization   connection.server     connection.granted
connection.granted?(name)  connection.setting(name)  connection.settings
connection.read_timeout    connection.read_timeout = seconds
connection.max_body        connection.max_body = bytes
connection.target          connection.canceller  connection.lost?
connection.disconnect   connection.terminate
canceller.cancel(within = 10)
```

## DESCRIPTION

`connect_to` connects to the server a `Target` names, as `user`, proved
by `mechanism`, waiting as `timeouts` say and asking for what `offer`
asks; over TLS the mechanism is bound to the connection first.
`Connection.open` logs in over any stream the program opened, which then
answers for its own privacy and waits, `terminate`'s too;
`Connection.open_within` logs in over one that bounds itself, a socket
or TLS over one, and bounds it as `timeouts` say. `disconnect` rolls back a
transaction open, and a copy under way, then ends the session as
`terminate` does, whatever SESSION.COMMIT_AT_END says; a rollback that
loses the connection is passed over, the connection closed. `terminate`
ends the session with no rollback, its transaction as
SESSION.COMMIT_AT_END says, ON by default, so committed, and reads past
a Notice or a Status to the Error a failing commit sends. An Error the
server sends before it reads Hello is given though Hello could not be
written. The server closes every connection after its last reply, so
the driver reads that reply, an Error that fails the connection among
them, then the end of the stream, at most a second and 64 KiB, before it
closes; the server's Error is given as it sent it, though requests were
pipelined behind it, and each request after fails by it. [Connecting](../user/02-connecting.md) tells the mechanisms,
TLS and its versions, groups and identities held in memory, the
database and role a connection names, the refusals, timeouts and what a
connection is told.

`canceller` is bound to the request the connection runs as it is made,
or else the next it sends, and `cancel` sends a Cancel only while that
request is the last sent and has not ended, giving `true`; otherwise it
sends nothing and gives `false`. Until the server has closed the
Cancel's connection, having applied it, the connection sends no request,
so a late Cancel never reaches another statement, and the connection is
kept and reused after a cancel, its cancelled statement failing TB920
alone. A `Canceller.new(target, key)` made apart from a connection is
bound to nothing and sends at once (RULES.md D18).

The SCRAM key cache keeps the keys a password derived after a login, so
a later login meeting the same salt and iterations skips their slow
derivation. A `Scram` given `cache:` uses it. An entry is found by the
salt, the iterations and a tag of the password under a random secret of
the cache's own, so the cache holds neither the password nor anything it
could be guessed from; it holds at most 64 entries, the oldest dropped
first, and drops an entry when a login that used it fails. `lookups`
gives its hits and misses. A cache may be shared by threads.

## ERRORS

| SQLSTATE | SQLCODE | When |
|---|---|---|
| 28000 | -919 | A password or SCRAM over plain TCP, before anything is sent; credentials the server refuses; a user dropped while signed in, the connection lost, as the server ends it (Turborel's RULES.md D3720); a SCRAM server whose final signature is wrong, or an exchange that `binding: :require` cannot bind |
| 08004 | -919 | The server refuses the connection, as one past its SERVER.MAX_CONNECTIONS, before or after Hello, one in the clear where it takes TCP over TLS alone, or one naming a database it does not serve |
| 08007 | -922 | A commit in doubt: its outcome unknown, given whole, never sent again nor its transaction replayed, the connection lost |
| 08T03 | -919 | A node of a cluster that does not write the range the settings name, its detail the address of the one that does, which connecting by settings follows (Turborel's RULES.md D3610) |
| 08T05 | -919 | A node of a cluster serving several ranges and no default range, CLUSTER.DEFAULT_RANGE, refusing a connection that names no range and no database; its message names the ranges it serves, and a connection names a range or its database, `RANGE_n`, to be served there (Turborel's RULES.md D3619) |
| 53100 | -917 | A login refused while the database waits for room under its STORAGE.MAX_BYTES; connecting by settings passes it for the next host, making no round again for it |
| 28T02 | -104 | A statement on a cluster node whose certificate binds it to other ranges, given whole, the connection kept and nothing sent again: a statement's class 28 has another SQLCODE than -919 and leaves the connection (Turborel's RULES.md D3720) |
| 08T02 | -919 | The server refuses a login while its database is opened again in place, as a replica's node starts, is deposed or takes over, or while a replica's database made anew, or whose log was lost, awaits its group's state; it passes once the database is open or the state is installed |
| 08T01 | -919 | The server refuses the connection not to be retried, as while its database is held, at login or in reply to the next request |
| 0P000 | -104 | A role named at login, ChangeUser or Reset that is none or not granted, the connection closed |
| 08006 | -919 | A server that cannot be reached, a failed TLS handshake, a wait past its timeout, a reply too long or malformed, a closed connection |
| TB910 | -910 | A channel binding not among `:prefer`, `:disable` and `:require` |

## EXAMPLES

```ruby
cache = Turborel::Client::KeyCache.new
2.times do
  conn = Turborel::Client.connect_local("/run/turborel/socket", user: "ann",
                                      mechanism: Turborel::Client::Scram.new("ann's password", cache:))
  conn.terminate
end
p cache.lookups
```

```text
[1, 1]
```

## STANDARD

[PROTOCOL Opening a connection], [PROTOCOL Mechanisms], [PROTOCOL
Capabilities], [PROTOCOL Cancel 'Z'] and [PROTOCOL Terminate 'X'] of
[The Native Protocol](https://github.com/turborel/turborel/blob/main/doc/client/05-protocol.md);
[CLIENT Connecting], [CLIENT Timeouts], [CLIENT What a connection asks
for], [CLIENT What the server tells] and [CLIENT The SCRAM key cache] of
[The Client Library](https://github.com/turborel/turborel/blob/main/doc/client/03-library.md)
and
[Connection Settings, Pipelines and Pools](https://github.com/turborel/turborel/blob/main/doc/client/04-library-connections.md).

## SEE ALSO

[Connecting](../user/02-connecting.md), [Errors](30-errors.md),
[Values](23-values.md)
