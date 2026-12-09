# Connecting

[Contents](README.md)

A program connects by the plain API's `Turborel.connect`, by settings,
or through the low-level client, `Turborel::Client`, naming where the
server is and who it connects as. Each gives the same connection.

## By the plain API

`Turborel.connect(uri, **settings)` connects as a `turborel://` URI
says, its settings by name laid over the URI's, then over those of the
service file, the environment and the defaults, as
[Settings](09-settings.md) tells; or as a `Turborel::Client::Settings`
it is given. It gives a `Turborel::Connection`, whose `client` is the
low-level client's connection beneath it.

```ruby
conn = Turborel.connect("turborel://127.0.0.1:7422/?tls_mode=disable", user: "bob", application_name: "reports")
puts conn.client.authorization
conn.close
```

```text
BOB
```

The rest of this chapter tells the low-level client's way, which the
plain API's rests on.

## Where the server is

A `Target` says where the server is and how it is reached:

- `Targets.tcp(host, port)`, over TCP, port 7422 unless another is
  given;
- `Targets.local(path)`, over a Unix socket at `path`, or on Windows the
  named pipe of that name, as `\\.\pipe\turborel`;
- `Targets.tls(host, port, server_name:, context:)`, over TLS on the TCP
  port, the server's certificate checked against `server_name` and
  trusted as `context` says.

`Client.connect_to(target, user:, mechanism:)` connects to a target;
`Client.connect(host, port, user:, mechanism:)` and
`Client.connect_local(path, user:, mechanism:)` are its short forms.

```ruby
require "turborel"

conn = Turborel::Client.connect("127.0.0.1", 7422, user: "ann", mechanism: Turborel::Client::Trust.new)
puts "#{conn.server}, as #{conn.authorization}"
conn.terminate
```

```text
turborel 0.1.0, as ANN
```

The user is read as an identifier, so `ann` connects as ANN.

## Proving who connects

The mechanism proves the user:

| Mechanism | Proves the user by | Over |
|---|---|---|
| `Scram.new(password)` | SCRAM-SHA-256: the password never travels, and the server must prove it knows the user's verifier | TLS, a Unix socket or a named pipe |
| `Password.new(password)` | the password, sent whole | TLS, a Unix socket or a named pipe |
| `Certificate.new` | the certificate the TLS context presents, its common name the user's | TLS |
| `Trust.new` | nothing: the server trusts a client of its own machine, where its SERVER.TRUST_LOCAL is ON | anything |

A password, or SCRAM, is refused over plain TCP before anything is sent,
SQLSTATE 28000, as the server would refuse it. SCRAM goes over plain TCP
only where the program asks, `Scram.new(password, clear: true)`, for a
server whose SERVER.SCRAM_WITHOUT_TLS is ON.

Over TLS, SCRAM binds its exchange to the connection, so a server in the
middle cannot relay it: over TLS 1.3 by `tls-exporter`, over TLS 1.2 by
the hash of the certificate the server presented. `binding: :require`
refuses an exchange that cannot be bound; `binding: :disable` binds
nothing.

```ruby
context = Turborel::Client::TLS.context(roots: "/etc/turborel/ca.pem")
target = Turborel::Client::Targets.tls("db.example", 7422, server_name: "db.example", context:)
conn = Turborel::Client.connect_to(target, user: "ann", mechanism: Turborel::Client::Scram.new("ann's password"))
```

A wrong user or password is refused, SQLSTATE 28000:

```text
Turborel::Error: the user or the password is wrong
```

## TLS

`TLS.context` makes what a TLS connection trusts: the certificate
authorities of the PEM file `roots:`, the platform's if `platform: true`
(OpenSSL's: those of the files SSL_CERT_FILE and SSL_CERT_DIR name,
where either is set, else of its own default file and directory, where
one must be), or both; and, for the mechanism `certificate`, the
certificate chain of the PEM file `certificate:` and the private key of
the PEM file `key:`, both named, or an `Identity` held in memory,
`identity:`. It takes TLS 1.3 alone unless `least: :tls12`, and offers
the key exchange groups of `groups:`, in order, by default
`X25519MLKEM768,X25519,SECP256R1,SECP384R1`; a group the platform's
OpenSSL lacks is left out, so before OpenSSL 3.5, which has no ML-KEM,
the hybrid is not offered. A server whose certificate is not trusted, or not
of the name connected to, or that takes neither the version nor a group
offered, fails the handshake, SQLSTATE 08006.

`Identity.from_pem(chain, key)` and `Identity.from_der(chain, key)` hold
a client certificate chain, the client's own first, and its key in
memory, as from a keychain, presented with no file written. A chain of
no certificate, a key that cannot be read or is not the certificate's,
or a certificate expired is refused at once, SQLSTATE 08001. No setting
names one; `settings.identity =` gives one to the settings, for the
connections made after. Neither `inspect` nor a failure shows the key.

## Refusals

A server past its connections may refuse one before it reads Hello,
and the driver gives that Error, 08004, even where Hello could not be
written. SQLSTATE 08T02 refuses a login while the database is opened
again in place, as a replica's node starts, is deposed or takes over,
and while a replica's database made anew, or whose log was lost, awaits
its group's state:
connecting by settings makes its round of the hosts again after a wait,
each twice the one before, at least as long as the round took and at
least 1 ms, while
it ends within `connect_timeout`, and with `connect_timeout=0`, no
limit, makes none again. SQLSTATE 08T01 refuses a connection not to be retried, as
while its database is held: the driver gives it as the server told it,
never tries that server again on its own, and tries no next host; the
ActiveRecord adapter makes it `ConnectionRefused`, which it neither
reconnects nor retries.

## Timeouts

`Timeouts.new(connect:, read:)`, in seconds, says how long a connection
waits: `connect` to connect, to begin TLS and for each step of the
login, 30 seconds by default; `read` for each read and write after, no
limit by default, as a statement may run as long as it must. A
connection's `read_timeout=` changes it. A wait a signal interrupts goes
on with the time left of its limit, never the whole timeout again. A
wait that runs out loses the
connection, SQLSTATE 08006, saying the server did not answer in time. A
named pipe is bounded only as it is opened. A reply longer than the
connection's `max_body`, 16 MiB unless the program sets it, loses the
connection too.

## What is asked for, and told

A connection asks for every capability but compression unless its
`offer:` says otherwise: `Offers.none`, the protocol's first form;
`Offers.compressed(offer)`, compression too; `Offers.attribute(offer,
name, value)`, a connection attribute, the one named `application` the
program's name; `offer.with(database:, role:)`, the database of those
the server serves, the server's default if none, and the role the
session begins with, set as SET ROLE sets one, the user's default role
if none. A database the server does not serve is refused with 08004,
and a role not granted with 0P000. A default role granted no more is
passed over, told by a notice of 01T03. `granted` gives what the server granted. The server
tells the session's settings as it begins: `setting(name)` gives one as
the server last told it, with no round trip, and `settings` all of them,
AUTHORIZATION, SCHEMA, READ_ONLY, SERVER_VERSION, SERVER_READ_ONLY,
CATALOG and OWNER among them.

## Ending

`disconnect` rolls back a transaction open, and abandons a copy under
way, then ends the session: closing never commits, whatever
SESSION.COMMIT_AT_END says. A rollback that loses the connection is
passed over, the connection closed. The plain API's `close`, the
ActiveRecord adapter's disconnect and the SQL-agent's `terminate` close
so too, and a pool's discarded connection is dropped, which the server
rolls back. `terminate` ends the session with no rollback, its
transaction as SESSION.COMMIT_AT_END says, ON by default, so committed, and waits for the server to close, at most the read timeout, else
60 seconds, or over a stream given to `open` as its maker set it; a
commit that fails then raises its failure, a Notice or a Status before
it read past. `Connection.open_within` takes a stream of the program's
own that bounds itself, a socket or TLS over one, and bounds it as its
`Timeouts` say, `terminate` and `read_timeout=` as on a connection the
driver makes. `canceller`
gives what cancels the statement a connection runs, or else the next it
starts, from another thread, over a connection of its own, and no other
statement ([Errors](10-errors.md#cancelling)); its `cancel` gives up after
10 seconds, or a limit of the program's.
