# ARSH — a remote shell of our own

**The name is provisional.** ARSH follows ARX (our container) and ArFS (our
filesystem); `net/arsh.kr` is the only place it is spelled.

## The decision behind it

Our own protocol, and our own clients — not SSH on the wire. KernRift emits
`elfexe`, `macho`, `pe` and `android` from one source, so a client that runs
everywhere costs one build rather than four ports. That is what makes owning the
protocol cheaper here than it would be anywhere else.

**Interoperating with OpenSSH is an explicit maybe for later**, which is why
every primitive is one SSH also uses:

| ARSH uses | SSH's name for it |
|---|---|
| X25519 exchange | `curve25519-sha256` |
| Ed25519 host key | `ssh-ed25519` |
| ChaCha20-Poly1305 records | `chacha20-poly1305@openssh.com` |
| HKDF-SHA256 schedule | SSH derives keys from the exchange hash similarly |

Adding SSH's framing over these later is work. Replacing the cryptography would
not have been.

## What exists now

The **transport**, bound to three places:

| | file | role |
|---|---|---|
| the protocol | `net/arsh.kr` | handshake and records. No I/O, no imports, no error codes |
| ApexRift | `net/arsh_tcp.kr` + the `arsh` command | client over `net/tcp.kr`, on both architectures |
| ApexRift | `net/arsh_srv.kr` + `arsh-srv` on begonia | **server**: the built-in dispatcher, behind a pinned host key and an allow-list |
| Linux | `tools/arshcli.kr` | client **and** server — echo, shell, pty, three deliberately hostile servers (`hostile-truncate`, `hostile-exec`, `hostile-sig`) and a hostile client (`attack`) |

The Linux endpoint is the same source compiled with `--emit=elfexe`, not a
second implementation. That is what makes the protocol checkable at all: a
handshake that only ever talks to itself agrees with its own mistakes, and a
field written in the wrong byte order and read back in the wrong byte order
looks perfect from the inside.

Not here, deliberately: channels, multiplexing and port forwarding.

**Client authentication and a server both arrived later** — see *The inbound
server* below. The deferral that stood here said a server "waits on process
isolation", which was correct about running **arbitrary programs** and too broad
as written: a server that feeds only the built-in dispatcher exposes the surface
the USB cable already offers, unauthenticated, to anyone who plugs in. What
genuinely changes is reach, and that is what the authentication answers.
Arbitrary programs still wait on isolation
(see [ISOLATION.md](ISOLATION.md)). `arshcli` serves a real `/bin/sh` because a
*Linux* process is already isolated by Linux; `net/arsh_srv.kr` serves the
dispatcher and nothing else.

## The channel layer

A record's plaintext carries a one-byte opcode, then its payload.

| | opcode | direction | meaning |
|---|---|---|---|
| `DATA`   | 1 | both | the stream. From the client it **is** stdin; from the server it **is** stdout |
| `CLOSE`  | 2 | both | no more data from this side |
| `STDERR` | 3 | server → client | the program's diagnostics, kept separate |
| `EXIT`   | 4 | server → client | one byte, the shell's own convention (signal *N* is 128+*N*) |
| `EXEC`   | 5 | client → server | the command, on three pipes. Empty means `sh` reading its script from stdin |
| `EXEC_PTY` | 6 | client → server | the same, on a **terminal**. Empty means an interactive `sh -i` |
| `WINCH`  | 7 | client → server | four bytes, big-endian: rows then columns |
| `AUTH`   | 8 | client → server | 96 bytes: the client's public key and a signature, first, before anything else is honoured (see *Client authentication* below) |
| `PUT`    | 9 | client → server | a file push: a 16-byte header `[u64 len][u64 fnv]`, little-endian, then raw bytes until `len` have arrived. No filename — the server decides where they land (begonia: the upload buffer), and it never runs them |

**CLOSE exists for two reasons a length field cannot cover.** `arsh_open`
returns the plaintext length **or 0**, so a legal zero-length record and a
refused one are indistinguishable — anything wanting to say "no more data"
inside the encrypted stream had nowhere to put it. And a bare TCP FIN cannot say
whether a session *finished* or was *cut*: a receiver that reads EOF as a clean
finish accepts a truncated session as a complete one. A CLOSE record is
authenticated like every other record, so a peer that sees EOF without one knows
it was cut. That is the hole TLS closes with `close_notify`.

**Flat, not nested.** An earlier draft framed the shell channel *inside* a DATA
payload, so the transport kept two opcodes and the application had its own. That
was rejected on writing it: a second one-byte tag inside the first buys nothing
while there is one application, and puts every payload two bytes deep. SSH does
not nest either — `CHANNEL_DATA` and `CHANNEL_EXTENDED_DATA` are peers.

**Direction is the encoding, not a convention.** DATA needs no stdin/stdout tag
because the record already says which way it went, which is why only stderr
needs an opcode of its own. The one-way opcodes (all but DATA and CLOSE) are **refused** in the
wrong direction rather than ignored, by both clients independently: a client
that honoured EXEC would run whatever a server asked it to.

**EXEC and EXEC_PTY are two opcodes, not a flag** — the distinction
`ssh host cmd` and `ssh host` make, for the same reasons. On a pty there is
**one** stream, not three: the line discipline merges the program's stderr into
the terminal exactly as it does at a real console, and echoes what is typed. So
STDERR records never appear in a pty session, and the client must not echo
locally. Off a pty the three streams stay separate and nothing echoes. A caller
has to know which it asked for, so it is in the request rather than inferred.

**A pty with no size is a broken terminal, not a minimal one.** The kernel
defaults a fresh one to 0×0, at which `ls` refuses to columnate and anything
full-screen draws off the edge. WINCH arrives *before* the request so the size
is applied at creation, and may be resent at any time.

**EXIT is one byte, not a `wait4` status word.** A status word is a Linux
encoding with no business on the wire of a protocol two kernels speak, and
reading the wrong half of it turns "killed by SIGKILL" into "exited 0" — a
program that was shot, reported as success.

## The shell, today

`tools/arshcli.kr shell` runs one on Linux, where the process isolation a shell
server needs is already the operating system's problem. It spawns `/bin/sh`
through `clone(SIGCHLD)` with three pipes and shuttles them against the wire
with `ppoll`. ApexRift is the **client**, and `arsh` has two modes for the same reason `ssh`
does. **With a command** it runs and sends no input at all — the channel's write
half closes the moment the request is out, which the far end turns into EOF on
the program's stdin, so `arsh … cat` finishes rather than hangs:

```
apex > arsh 10.0.2.100 9000 c18db5f2…b673 uname -sm
arsh: connecting to 10.0.2.100:9000
arsh: session ab6d52d497db32155f325eb5c95c4cfe2d961678a035c323749a2b0626509d53
Linux x86_64
arsh: exit 0
```

That is not a limitation, it is what a scripted invocation needs — and it is
load-bearing for the gate, which drives this shell down a serial line. A command
mode that also read the console would swallow the *next* line of the script as
the remote program's input.

**Without one** it asks for a terminal and you type into it:

```
apex > arsh 10.0.2.100 9000 c18db5f2…b673
arsh: session 5edbada1a73fb366b45f6073332e6ebedef07cfc3ad8b4dae8c84e05b5c6e87b
arsh: interactive -- Ctrl-D ends the shell, Ctrl-] gives up on the peer
arsh$ tty
/dev/pts/10
arsh$ stty size
32 88
arsh$ exit
arsh: exit 0
```

`32 88` is ApexRift's own console, sent as a WINCH before the request. Input is
**character at a time and nothing is echoed locally**: the far end is a
terminal, its line discipline echoes what arrives and its shell does the line
editing, so a local echo would double every keystroke and a local line buffer
would hide the prompt until Enter. Ctrl-D needs no special case — it is a byte,
and the line discipline turns it into end-of-input exactly as at a real console.
Ctrl-] is the one key **not** forwarded, because an escape has to exist: a peer
that stops answering without closing would otherwise hold the shell for as long
as it liked.

Deliberately not here yet, or not possible yet:

* **A full ANSI terminal emulator.** `core/ansi.kr` now RECOGNISES escape
  sequences and swallows them whole, so a colour change or a prompt redraw no
  longer arrives as a line of full stops — but it is a recogniser, not an
  emulator. It acts on the two operations a console with no addressable cursor
  can honour honestly (erase-display, erase-line) and drops the rest. Dropping
  beats guessing: a cursor movement applied to a console that only scrolls one
  way would put text in the wrong place, which is worse than not moving it.
* **The serial operator's real window size.** `TROWS × TCOLS` is the panel's
  geometry and the truthful answer for it. A serial terminal's size is not
  carried by the serial protocol and the ANSI cursor-report trick is a
  sub-protocol of its own.
* **An interactive session on begonia.** Structural rather than missing work:
  the x86_64 shell **polls** its console, so one loop can watch the keyboard and
  the socket. begonia's shell is **pushed** — `beg_sh_feed` is called from the
  main event loop one character at a time, and a command handler that loops has
  already left the place where keys arrive. `net arsh` there refuses an empty
  command by name rather than hanging.
* ~~**An ApexRift server.**~~ Done for the built-in dispatcher (`net/arsh_srv.kr`,
  b193847 — *The inbound server* below). Running arbitrary programs still waits
  on [ISOLATION.md](ISOLATION.md).

**Every wire read has a deadline**, default 30 seconds, `--idle=<secs>` to
change it. `ppoll` says the socket is readable and the four-byte header says how
much more is coming — a peer that sent the header and then nothing used to block
the reader for as long as it cared to hold the connection, one idle peer to one
server process, forever. The same shape applied at handshake time, where a peer
that connected and said nothing occupied a slot indefinitely.

The bound is on **idleness, not on the transfer**: it restarts whenever bytes
arrive, so a large record trickling in over a slow link is not cut off by a
deadline set before its size was known — the distinction `net/tcp.kr`'s
`tcp_wait` draws, for the same reason. Thirty seconds is not a latency budget,
it is the line between "slow" and "gone", and every legitimate peer beats it by
four orders of magnitude.

## What the two-endpoint tests prove

`tools/arsh-loopback.sh` (in the gate) runs two Linux processes over a real
socket. The gate then runs ApexRift itself as the client against one of them,
through QEMU's `guestfwd`, so the guest's own TCP stack, X25519, Ed25519 and
ChaCha20-Poly1305 face a peer that shares nothing but the protocol source.

**The witness in both is the session id** — the exchange hash, which binds the
version string, both ephemerals, the host key and the shared secret. Two
programs that print the same 32 bytes derived the same transcript. If either had
hashed a field differently, or read one off the wire in the wrong order, the
ids would differ while everything downstream still "worked": decryption would
simply fail, three layers from the cause.

**A pty echoes its input, so every keystroke a test sends comes back in its own
capture.** A row grepping for a string its command contained is matching its own
typing, and one here did: it passed with the controlling terminal deliberately
removed. Both remaining pty rows now use markers the command cannot contain —
`HAVE""CTTY`, which echoes as written and prints as one word, and `echo $((6*7))`
for `42`.

**Two peers exist only to reach checks no correct peer can.** `hostile-exec`
handshakes honestly and then sends EXEC as the server, which is the only way to
reach the direction rule. `hostile-truncate` answers a request with four length
bytes and then holds the connection, which is the only way to reach the read
deadline — and `--idle=2` is what makes that row cost two seconds instead of
thirty.

Mutation-verified on both sides, twenty-five breakages killed by name. On the Linux
pair: a wire ephemeral different from the hashed one, an echo without its prefix,
a client that never sends CLOSE, an `arsh_client_finish` that stops checking the
pin, a constant `rng_bytes`, a `stdio` server whose diagnostics leak onto the
wire, stderr sent as DATA, a server that omits EXIT, a client that ignores the
exit byte, a CLOSE that does not end the child's stdin, an echo server that
stops refusing EXEC, and a client that stops checking direction. On the guest:
the binding's own pin check deleted, the CLOSE record dropped, the swapped
ephemeral, the stderr marker dropped, the exit byte ignored, and the direction
check deleted.

**Four of those found bugs in the tests rather than in the code**, which is the
whole reason for running them:

* The swapped-ephemeral mutation was reported as `host-key-refused` when what
  actually failed was the *signature* — a diagnosis that sends you to the key
  store for a problem that is not there.
* A malformed key *argument* was reported as E319 "the host key is not the
  pinned one", which made the gate's row for a real pin mismatch satisfiable by
  a typo. A mutation deleting the pin check passed on the strength of it.
* The gate perturbed a pinned key with `sed 's/^0/1/; s/^[1-9a-f]/0/'`, under
  which a key beginning with `0` went `0 → 1 → 0` and came out **unchanged** —
  one run in sixteen where the pin row proved nothing. Found by a mutation aimed
  at something else entirely.
* Deleting the direction check changed no result, because no correct peer ever
  sends an opcode from the wrong side. `arshcli hostile-exec` exists solely to
  reach it: a server that handshakes honestly and then sends EXEC.

## Handshake

    client -> server    32  X25519 ephemeral public key
    server -> client   128  32 server ephemeral | 32 host public key | 64 signature

The **exchange hash** binds everything that matters:

    H = SHA256("ARSH-0" | client_epk | server_epk | host_pk | shared_secret)

The server signs `H` with its Ed25519 host key. Including the shared secret is
what makes the signature specific to this session rather than replayable across
sessions, and covering both ephemeral keys is what stops a man in the middle
substituting its own.

A zero shared secret is **refused** on both sides. X25519 against a small-order
point yields all zeroes, and a peer that sends one is either broken or forcing a
known key; RFC 7748 makes the check optional and this is not the place to take
the option.

## Keys

    PRK      = HKDF-Extract(salt = H, ikm = shared_secret)
    c2s_key  = HKDF-Expand(PRK, "arsh0 c2s", 32)
    s2c_key  = HKDF-Expand(PRK, "arsh0 s2c", 32)

**Two keys, one per direction, never one.** With a single key the two directions
share a nonce space, so client sequence 0 and server sequence 0 produce the same
nonce under the same key — which under ChaCha20-Poly1305 loses confidentiality
and forgeability together. The self-test asserts the keys differ *and* that a
record refuses to open in the wrong direction, because mutation testing showed
the suite passing without those rows.

## Records

    [u32 big-endian plaintext length][ciphertext][16-byte tag]

* The **length is the AAD**, so it is authenticated: a peer cannot be told to
  expect a different amount of data than was signed for. A declared length past
  the buffer is the classic way to turn a parser into a way to read memory.
* The **nonce is the sequence number** — 12 bytes, four zeros then the counter
  big-endian — and never repeats. `arsh_seal` refuses at `2^64-1` rather than
  wrapping quietly.
* A rejected record **does not advance the sequence**, so an attacker cannot
  desynchronise a connection merely by sending rubbish.
* `arsh_open` requires `reclen == ptlen + 20` exactly.

## Trust: pinning, and nothing cleverer

The client is given the host key it expects and refuses anything else. That is
SSH's `known_hosts`, and it needs no certificate authority, no chain walk and no
clock — stage 1 of the same staging [CRYPTO.md](CRYPTO.md) describes for TLS.

A caller with no pin must decide out of band whether to accept what it is shown.
`arsh_client_finish` will not decide for them: a "pin whatever arrives" default
is not pinning.

The host key is compared with a non-constant-time loop, on purpose — a host
*public* key is public. Nothing secret goes through it; the authenticator tag is
compared inside `aead_open`.

## What the self-test attacks

`arshtest`. Every primitive underneath is already gated against an outside
witness (RFC 7748, RFC 8032, RFC 8448, OpenSSL, python-cryptography) and none of
that is re-tested. What is new is the transcript, the schedule and the framing.

A handshake that succeeds proves almost nothing — two ends agree on a key
whether or not anyone else could have derived it. So the refusals are the test
and the successes are the control:

* a flipped ciphertext byte, a flipped length byte, a short record, a runt
* a replayed record, and a valid one still opening afterwards
* the wrong host key; a forged signature under the *right* host key; a
  substituted server ephemeral key
* the two directions holding different keys, and a record refusing to open in
  the wrong direction

**Mutation-verified, five separate breakages, each killed by name:** dropping
the pin check, dropping the signature check, dropping the length check, never
advancing the receive sequence, and sharing one key between directions. The last
of those *survived the first version of the suite*, which is why the two
direction rows exist.

## Error codes

**315–327**, in [ERRORS.md](ERRORS.md). All thirteen are raised by
`net/arsh_tcp.kr`, never by `net/arsh.kr`: the protocol returns 1 or 0 so the
same source compiles for a hosted target where this registry does not exist.

Two pairs are deliberately not one code each. **319** (the host key is not the
pinned one) and **320** (the handshake does not verify) separate "the peer is
not who it claims" — which a person has to decide about — from "the peer holds
the right key and is broken or hostile". **323** (cut) and **324** (refused)
separate a session that was interrupted from a record that failed
authentication.

Later pieces have their own codes, also in ERRORS.md: the inbound server
**367–370** (`net/arsh_srv.kr`), the client's config and key files **382**,
**385**, **395** (`tools/arshcfg.kr`), and the Windows build and discovery
**393**, **394**, **396** (`tools/arshcli.kr`).

## The collector, and one direction that does not need isolation

The server the list below defers is a server that **runs what it is told**, and
that is what isolation gates. A server that runs *nothing* does not:

| | mode | role |
|---|---|---|
| Linux | `arshcli collect <port> <sk> <file>` | accepts one session, writes the DATA it receives to a file, runs nothing |
| Linux | `arshcli send <ip> <port> <pk>` | stdin → DATA records → CLOSE, and waits to be told it landed |
| ApexRift | `report now`, and the automatic one after boot | the same client, sending the kernel's own diagnostics |

**Why this exists.** Every instrument on begonia answers by printing — `hlog`,
`jr`, `mtu3 d`, `rec tail`, `version` — and on 2026-09-25 the thing that broke
was the console. The kernel ran for an hour, fed its watchdog, and answered
ping, while every way of asking it what was wrong pointed down the dead wire.
`report` reads those instruments through a capture sink and sends the transcript
over the network instead.

**It is not a shell and cannot become one by accident.** The command list is
fixed in the kernel, in a fixed order, and nothing the far end sends is
interpreted at all: `collect` refuses `EXEC` and `EXEC_PTY` by name, the way the
echo server does, because a server that accepted a request to run something and
then did not run it would be indistinguishable from one that ran it silently.

**The destination is the server's, not the client's.** The handset could have
said `EXEC cat > /tmp/report.txt` to the existing shell server and needed no new
code here. That was rejected: it puts the path on *this* machine into the
*phone's* message, with a shell in the loop. `collect` takes the path as an
argument and the phone cannot name a file.

**A cut transfer never looks like a whole one.** Bytes land in `<file>.part`;
only a session that ends with a proper `CLOSE` gets the `fsync` and the rename.
That is the same argument `CLOSE` itself makes one layer up, applied to the
disk — a truncated diagnosis that looks complete is worse than none, which is
the failure the whole feature exists to avoid.

**`EXIT` is sent after the commit, so it means something.** It is the single
piece of evidence that the report is on the collector's disk under its final
name. The sender treats a session that ends without it as a failure
(**365**, `E_REPORT_NO_ACK`) rather than reporting a delivery it cannot vouch
for.

## The inbound server, and the authentication it needed first

`net/arsh_srv.kr` serves a shell **onto** the handset. It exists because every
instrument on that device answers by PRINTING — `hlog`, `jr`, `mtu3 d`,
`rec tail`, `version` — so all of them live behind one USB cable, and when the
cable is the thing in question there is no way to find out. A second way in is
how you tell a broken machine from a broken question.

### Client authentication (opcode 8, `AUTH`)

The transport proved the **server** to the client and not the other way: the
host key signs the exchange hash, so a client knows it reached the machine it
pinned. Nothing established who the client was, which was right while the only
server ran on Linux and was isolated by Linux.

One record, first, before anything else is honoured: **32 bytes of client public
key and a 64-byte signature**.

**What is signed is the session id**, and that choice is the whole security of
it. The session id *is* the exchange hash — it binds the protocol version, both
ephemeral public keys, the host key and the shared secret, and it differs for
every connection because the ephemerals do. So the signature cannot be replayed
into another session (there is no other session with this value) and cannot be
solicited by an impostor server, because an impostor cannot produce the host
signature the client checked before sending it.

**A domain string sits in front of it.** The host key already signs the same 32
bytes during the handshake; without a prefix the two signatures would be over
identical messages, and a client's auth could be replayed as a host-key
signature by anyone who saw it. Nine bytes, and the two become different
messages.

`arsh_auth_check` answers "the holder of this key signed this session" and
**does not** decide whether the key is allowed. That is a policy question with a
different answer on every machine, and one function answering both would invite
a caller to check one and believe it had checked the other.

### The allow-list, and which way it fails

One 64-hex public key per line; `#` comments and blanks are skipped so the file
can say whose key each one is — an allow-list nobody can read is one nobody
prunes. **A line is a key only if it is exactly 64 hex digits**; anything else
is skipped rather than guessed at.

**Empty means refuse everyone, not allow everyone.** The direction is the whole
safety of it: "the file was not there" is what a wrong path, an unmounted volume
or a skipped deployment step looks like, and it must never be the configuration
that lets anybody in. ARX signing takes the same position for the same reason.
On the handset it goes further and **refuses to start at all** — a server that
would refuse every caller is a service running for no reason, and an operator
who believes they have a shell and does not is worse off than one who was told.

### Why a server can exist now

The list above defers "the server" behind process isolation, and that is correct
**about what it was about**: running arbitrary programs in one flat address
space is not a boundary. This server runs none. It feeds the built-in command
dispatcher — the same surface the USB cable already offers, unauthenticated, to
anyone who plugs in. `arsh_srv_exec` is the only path from the wire to the
shell, and nothing there can load an image.

What genuinely changes is **reach**: a cable needs hands on the device and a
network does not. That is what the host key, the auth record and the allow-list
are for, and it is why they are not optional.

### It is a state machine, not a loop

begonia's shell is **pushed**: characters arrive one at a time from the main
event loop, and a handler that loops has already left the place where input
arrives. A server that blocked on `accept` would stop the watchdog being fed. So
every step is a poll that returns promptly, driven from the same place as
`fb_promote_poll` and `beg_netboot_poll`.

`tcp_accept` could not be used for this: it blocks, and on timeout it calls
`tcp_reset_cb()`. Polling it with a short timeout does not poll a listener — it
repeatedly builds and destroys one, and a peer arriving between two calls finds
nothing listening. `tcp_accept_poll` is the non-destructive form, with three
answers rather than two for the reason `arsh_tcp_try_recv` has three: "not yet"
and "it failed" are different, and a caller that cannot tell them apart either
gives up on a working listener or waits for ever on a dead one.

### One connection, and what that forces

`net/tcp.kr` has **one control block**. A listener is consumed by the first peer
that connects, and the handset is therefore **either listening or dialling out,
never both**. So the reporter runs first — once, a few seconds after the join —
and the server starts only when that has finished. Whichever gets there first
owns the socket, which is also the right order: the report is the thing that
gets out when nothing else does.

An unauthenticated peer is on a **deadline** (`ASRV_DEADLINE`, 10 s) for exactly
this reason. Connecting and saying nothing would otherwise hold the board's only
socket for the rest of the boot — the cheapest denial available here, and so the
one worth bounding. The deadline does not apply once a session has
authenticated: a client that proved who it is may sit idle as long as it likes.

### Output comes back through the capture sink

Every command on the board answers by calling `beg_sh_line`, which goes to a
console; a remote caller needs those bytes. `beg_cap_begin`/`beg_cap_end`
already exist for the diagnostic report, so the remote shell is the same
mechanism with a different destination rather than a second way for commands to
produce output. `beg_mute` is set for the duration — echoing a remote session
onto the local console would put one operator's typing in front of another's,
and on a boot where the console is what is being investigated it would fill the
very log being read.

**`EXIT 0` means the dispatcher ran it, not that it worked**, and that is stated
rather than implied. This shell's commands report their own failures in their
output; inventing a non-zero status from a guess at the text would be a worse
lie than a truthful 0 beside a transcript that says what happened.

**`EXEC_PTY` is refused by name.** There is no pty here and no line discipline
to make one from; answering it as an `EXEC` would give a client an interactive
session that does not echo and whose stderr is silently merged, which is worse
than being told no.

## `arsh` — the client somebody actually types

Everything above describes the protocol. This is the front end, installed by
`tools/arsh-install.sh` as `arsh` on the PATH. The working invocation before it
existed was

    arshcli --key=client.key exec 192.168.1.42 2222 <64 hex digits> 'ub'

which nobody types twice: they paste it from a note. **That is a security
problem and not only an ergonomic one.** Those 64 hex digits are the host key,
and they are the whole of the client's protection against something else
answering on that address — `arsh_tcp_connect` refuses before it sends a byte
if they do not match. An argument that tedious is one people find ways to stop
supplying. Saving it once, under a name, is the fix.

    arsh setup                    make this client's identity key
    arsh save phone 192.168.1.42 2222 <host key>
    arsh                          a session on the default machine
    arsh vproc opp                run that there and exit
    arsh -p qemu -- version       ask a different saved machine
    arsh list                     what is saved; `*` marks the default

### Bare `arsh` is a prompt, not a terminal, and the handset is why

`net/arsh_srv.kr` refuses `EXEC_PTY` by name: there is no pty on begonia and no
line discipline to build one from. This section's first version had bare `arsh`
ask for one anyway. Against the loopback server in the gate that worked, because
that server *has* a pty; against the handset it produced one line —

    this server has no pty -- send EXEC

— and an empty session. The gate was green the whole time.

So the prompt is the client's — but it runs over **one session**, which is the
part that took a server change. `arsh_srv_reply_done` used to answer every
command with `EXIT` and then `CLOSE`, and relisten; that made each command its
own TCP connection and its own handshake — X25519, two Ed25519 operations and a
round trip, at the 100–500 ms this handset sits at over WiFi. A prompt on top of
that is a sequence of one-shots wearing a prompt's clothes.

`ASRV_READY` already looped, so the fix was to stop closing: send the `EXIT` and
go back to `READY`. The client ends the session with a `CLOSE`, which `READY`
already handled, and a peer that vanishes without one lands in the proto-fault
path that already existed. Nothing new can hold the socket either — the deadline
deliberately exempts `READY`, because a peer that has proved who it is may
already sit idle as long as its operator likes.

**Measured on the handset**, three commands typed at one prompt:

    sessions authenticated 1
    commands run 3
    protocol faults 0

`arshcli pty ...` still asks for a real terminal for peers that have one. What
is still missing is echo and line editing on the remote side — this is a
line-at-a-time session, not a terminal, and the first item under **Next** is
what would change that.

**Then the prompt ate its own input.** `ac_exec` forwards the client's stdin to
the peer, which is right for `arsh some-command < file` and fatal in a loop: the
first command drained every remaining line and sent them to the handset as
input, so the second silently never ran. Three lines in, one answer out. The
forwarding is now off while the prompt is reading.

**And the client had to stop waiting for a `CLOSE`.** With the server holding
the session open, a read loop that ended only on `CLOSE` would sit until its
idle deadline. The pump now ends a command on its `EXIT` record and treats a
`CLOSE` as the peer ending the session — which also means both shapes still
work, so an older peer that sends `EXIT` then `CLOSE` is served correctly. The
board's own two arsh clients needed the same change, and a gate row counts them
so a third written to the old shape is a red row rather than a hang in the
field.

**The row that catches both counts prompts.** One is printed before each read,
so three piped lines must produce three prompts whatever the commands do — two
means stdin was swallowed, none means a pty was requested. It needs no second
server and has no race. Grepping for the server's "no pty" refusal instead would
have been the obvious check and is **vacuous against a server that has one**: it
stayed green through the exact mutation it was written to catch.

### Two files, and only one of them is a secret

Under `$XDG_CONFIG_HOME/arsh`, else `~/.config/arsh`:

| file | contents | mode |
|---|---|---|
| `id` | this client's Ed25519 signing key, 64 hex digits | **0600, enforced** |
| `config` | `profile <name> <ip> <port> <host-key>` lines, and a `default` | 0600 |

`config` holds no secrets at all — a host *public* key is public — but it is a
format a person can read and repair in an editor, which is worth more here than
anything compact.

**A key other accounts can read is refused, not repaired.** ssh does the same,
and the failure it prevents is a shared machine, a backup restored under a
default umask, or a dotfile copied into a repository. Silently `chmod`-ing it
would hide the fact that the key *has* been readable, possibly for months;
whether that warrants generating a new one is the operator's decision, and they
can only make it if they are told.

**No trust on first use.** ssh offers to remember whatever answers the first
time, trading a real guarantee for convenience on precisely the connection where
an impostor is cheapest. `arsh save` takes the host key as an argument because
the operator has it in front of them — `arsh-srv` prints it on the handset — and
there is no moment in this workflow where nobody knows it yet.

### `--`, and why every local mode name is a word you could otherwise never send

`arsh version` is the client's version. The handset has a `version` command too,
and one invocation cannot be both. `--` settles it: everything after it is the
remote command, whatever it is called. Without that escape every name added to
the front end would quietly take a word away from the handset's shell.

Anything that is *not* a known mode is a remote command, joined back together
with spaces, so `arsh vproc opp` needs no quoting. A typo therefore travels to
the handset and comes back as its own "unknown command" — which names the word
that was wrong, where a local usage screen would have hidden it.

`find` joined the local mode names with discovery: `arsh -- find …` sends the word to the handset.

### Two decisions that look small and are not

**The first profile saved becomes the default; a profile read back never does.**
`acfg_set` promotes the first entry, which is right when one is being *added*
and wrong when the file is being *parsed*. `arsh forget` deliberately leaves no
default when the default is the one removed, rather than promoting a neighbour —
but while parsing also promoted, that decision lasted exactly until the next
command. With two machines saved, forgetting the default silently pointed bare
`arsh` at the other one, immediately after printing that there was now no
default. A config with no `default` line has no default, and `arsh` says so
rather than guessing which machine you meant.

**The config is written through a rename.** A config written in place is, for
the length of one write, a file that parses as fewer machines than it should —
and if the process dies there, permanently so. `rename(2)` is atomic within a
filesystem, so a reader sees the old file or the new one and never half of
either. The renderer refuses to produce a truncated config for the same reason:
a config cut short is not a smaller config, it is a different set of machines,
quite possibly with the default naming one that is no longer in it.

### `arsh version`

The client carries the same `ARSTAMP:` placeholder the kernel does, patched
after compilation by `tools/stamp-image.py`. `tools/arsh-install.sh` does the
three steps together — compile, stamp, install — because skipping the middle one
leaves `arsh version` reporting `unstamped`, which is worse than no version at
all when the whole point of asking is to find out which build is talking to the
handset.

The version is semver, from the newest `vMAJOR.MINOR.PATCH` tag behind the build
(`tools/arsh-version.sh`, also what a Windows `arsh.exe` is stamped with): `0.1.0`
on the tag, `0.1.0+3.g8715c18` three commits after it, `.dirty` appended to the
build metadata for uncommitted work, and `0.0.0+g<hash>` when no `v*` tag exists.
Other tags — `rust-final`, which marks the last commit that still had Rust in it —
are never used for a version.

### On Windows: the same source, a native `arsh.exe`

`tools/arshcli.kr`'s client core goes through KernRift's portable
`std/sys.kr` (sockets, readiness, entropy, stdio, exit) and `std/args.kr`
(argv), so

    krc --arch=x86_64 --target=windows --emit=pe tools/arshcli.kr -o arsh.exe

builds a native Windows client — Winsock, `BCryptGenRandom`, argv parsed from
`GetCommandLineA` with the C runtime's rules. No WSL, no second implementation.
What it runs: `exec`, `pty` (one command on a remote terminal), `send`,
`connect`, `keygen`, `version`, `help`, `find` (discovery), the profile
commands (`setup`, `save`, `list`, `default`, `forget`) and `-p <name>`, with
`--key=<file>` and `--idle=`:

    arsh.exe --key=client.key exec <phone-ip> 2222 <host-key-hex> "ub"

**Saved profiles work on Windows too.** The store lives in
`%USERPROFILE%\.arsh\` (`config`, `id`) and nowhere else: `XDG_CONFIG_HOME` is
**ignored on Windows**, because MSYS2, Git-Bash and scoop export it and
honouring it would skip a key that is already in `%USERPROFILE%\.arsh\id`.
`setup`, `save`, `list`, `default`, `forget`, `-p <name> <command>`,
`-- <command>` and `<command>` on the default profile all run. Windows has no
file mode to set or check: the key relies on the profile directory's default
ACL, and **E382 is Linux only**. A `config` another program holds open is a
refusal (E385), never a fresh install — the store tells "missing" from "held"
by `GetLastError()` — and a save whose rename is blocked leaves the old config
intact and `config.new` behind.

What still answers **E393** and exits 13: an interactive session (bare `arsh`,
`-p <name>` or `--` with no command — Stage 2), `put`/`putto`, the servers,
`--auth=`, and the `attack`, `hostile-*` and `disc-respond` harnesses (`disc-dests`, which sends nothing, runs). Each is dispatched from a
literal `if get_target_os() != 2` arm the compiler drops from a Windows build;
a raw syscall left reachable there is a compile error naming its line. If
Winsock itself will not start the client says so as **E394** (exit 14),
distinct from a connection that failed — it asks KernRift's `sys_net_init()`
before the first socket, because `sys_socket` would report both failures as
one errno. **Exit 2** also ends a discovery that found nothing (E396): "could not reach it" either way.

Two differences from the Linux client. **The command's stdin is at end-of-input
from the start**: Windows has no single call that waits on a console and a
socket together, so the Windows pump reads the wire only (an interactive Windows
shell is Stage 2) — and since nothing will ever be forwarded, the client sends
CLOSE right after the request, the way `kernel.kr`'s own non-interactive client
does — sealed behind it and sent in the SAME write, so the two share a TCP
segment whatever the socket's Nagle setting (the handset does not service TCP
while a command runs, so a CLOSE arriving in a later segment would go
unacknowledged until it finished). The server closes the command's stdin on it, so `cat`, `read` or a shell
with no script sees EOF and ends, exactly as under the Linux client with
`</dev/null`, instead of waiting for input that never comes. And the wait for
the NEXT record has no deadline on either OS — `--idle` applies only inside a
record — so a command that is quiet for a minute is not reported as cut.
`tools/arsh-windows.sh` (a `test.sh` section) runs the Windows build under Wine
against the Linux server and checks all of this.

## Discovery: finding the phone by its host key

The phone's DHCP address moves (.13 → .12 → .8 in one week); its host key does
not. A client that holds the pinned key asks the LAN for it with a 48-byte UDP
probe to port 2222 — `"ARSHDISC"`, version 1, type 1, a nonce, the key — and the
phone answers, unicast from 2222, with the same nonce and the key. The client
takes the reply's **source** address; the reply carries none.

**The phone answers only a probe that names its key, and only while its arsh
server is up.** `beg_asrv_poll` syncs the responder from the server's real
state on every main-loop pass (`arsh-srv stop` therefore silences it too). The
reply never leaves from inside the receive path: `udp_service_rx` copies the
probe into a one-slot mailbox and returns, and `disc_service_poll` sends from
the main loop — at most one reply per 100 ms, the same 48 bytes in as out, and
5 s of silence after a send that failed (an ARP resolve for a spoofed on-link
source costs one 3 s stall per 8 s at worst; the wait sits inside the loop-rate
bracket). A probe from a source that is not a unicast host — 0.0.0.0, any x.y.z.255 address
(the stack's /24 is hard-wired, so every such source counts as a broadcast),
multicast, port 0 — is never answered: the reply is unicast to the probe's
source, and answering a broadcast source would broadcast it.

**Who answers on the handset is the server loop, not the prompt**: on a
WiFi-only boot the prompt's poll is USB-gated, so `beg_asrv_poll` (listening,
or inside a session) is the poller. A phone busy in a long command polls
nothing and answers nothing; the client's window is short by design and the
user simply retries. `arsh-srv` reports the counters.

`arsh-srv stop` takes the server down for the rest of the boot, and discovery
with it. The stop is **deferred**: the command only raises a flag, and
`beg_asrv_poll` acts on it first thing on its next pass. That matters when it is
typed over an arsh session — on a WiFi-only boot the only console there is.
Stopped inside the command, the session's own reply would write the server's
state back to READY and it would come back on a closed socket; deferred, the
reply arrives and the session ends on the next pass. Typed before the server
has ever started (during the join, before link-up), the flag keeps it from
starting at all — `arsh allow` and `arsh-keygen` re-arm the start, and cannot
undo a stop either. A socket an outbound command borrowed is not given back.
After a stop, `arsh-srv` prints `stopped until reboot 1` beside `listening 0`,
so a stopped server is not mistaken for one that never started.

**The client:** `arsh find <host-key>` prints the phone's address (exit 0) or
**E396** (exit 2 — the code a connect failure uses, since both mean "could not
reach it"; E396 on the line tells them apart). `arsh -p <name> find` uses that
profile's key. Discovery probes 255.255.255.255, then, with a saved profile, the
directed broadcast of its saved /24 (second, so the cap can never drop it),
then the directed broadcast of every up, broadcast-capable, non-loopback
interface the host has (up to 8 destinations in all, no repeats; a /31 or /32
has none). A directed broadcast leaves on the interface that owns the subnet,
where the limited one leaves only on the default route (a docked Ethernet port,
a VPN or a Hyper-V adapter can beat WiFi) -- so a bare `arsh find <key>` finds
the phone on a multi-homed host when the phone's network is a /24. The phone
accepts only its own /24's directed broadcast, so on a /23 or /16 LAN only the
limited broadcast works, and it leaves on the default route alone. Each destination gets the probe three times, 300 ms apart, and the
client listens for 1.5 s — Windows Defender Firewall admits a unicast reply to a
broadcast only within ~3 s, so the wait must stay short. A discovered address
is a **hint**: trust still comes from the handshake against the pinned key.

**Day-one traps.** (1) Two cases a bare `arsh find <key>` cannot reach: a phone
on a subnet the host has no address in (routed), and a phone on a /23 or /16
network that is not the default route. For the first, use a saved profile (its
/24 hint is sent) or name the network yourself, `arsh find <key> --to
<a.b.c.255>:2222`; for the second, make that network the default route or use
`--to`. (2) On Linux, a
stateful default-deny firewall (ufw with a DROP policy, say) discards the
phone's reply: it is a unicast datagram from port 2222 to a broadcast probe, so
conntrack cannot relate it to anything. Allow inbound UDP from source port 2222
on the LAN (e.g. `ufw allow in proto udp from 192.168.1.0/24 port 2222`);
until then `find` ends in E396 though the phone answered.

`find` accepts exactly three shapes — `arsh find`, `arsh find <host-key>` and
`arsh find <host-key> --to <ip>:<port>` (the last is a test knob; `--to` may
also lead, before `find`); `-p <name>` goes with the first only, and
`arsh -p <name> find <host-key>` is a usage error (exit 1) rather than a key
that silently outranks the profile. Anything else is a usage error **before a
socket exists**, so a typo never broadcasts. `--to 0.0.0.0:…` and port 0 are
refused the same way. A discovery that could not even start is not "nobody
answered": a failed socket, bind or entropy draw says so and exits 2 **without**
E396, a socket that cannot broadcast (when no `--to` is given) likewise, and a
Winsock that will not start exits 14 with E394, as for any connection.

**On a saved profile** (`-p <name> <cmd>`, `<cmd>` on the default, `put` on
Linux) the saved address is tried with a 2 s deadline. A connect failure of
any kind — refused and timed out may be one outcome on Windows, so the message
never claims which — or a host-key mismatch (exit 4: the old address now
belongs to another listener) starts discovery, with the profile's /24 as a
hint. A broken signature (exit 9) or an auth failure **never** does: those mean
the right key's holder is misbehaving, and re-pointing the profile would hide
it. Found at the same address: the original failure stands. Found elsewhere: a
new socket, a new timed connect and a full handshake, and only when that is
verified does `arsh: <name> moved to <ip>, profile updated` appear and the
profile change (or `…; profile NOT updated (E<code>)` if the save failed). The
command then runs and its own status is the process's. Nothing found: the
original failure line, then E396, exit 2; a discovery that could not start
exits as `find` does above. `exec <ip> …` never discovers.
`arshcli hostile-sig <port> <host-sk>` (Linux-only, E393 on Windows) is the
test peer for exit 9: it holds the right key, handshakes honestly and flips one
bit of its signature.

## Next

1. **An interactive session on begonia**, which means hoisting a command into
   its event loop.
2. **Cursor addressing in the console**, which is what would let the recogniser
   act on the sequences it currently drops.
3. **What `net/tcp.kr` still lacks** — a TIME_WAIT that dwells (the state is
   entered, the block released at once). Reassembly (b6d9b4d) and slow start /
   congestion avoidance (d646e08) have landed. A client tolerates the gap; a
   server feels it immediately.
4. ~~**The server**, after isolation~~ — **done for the built-in dispatcher**
   (above). What remains deferred is *running arbitrary programs*, which is what
   isolation was ever about. The reasoning was narrower than "a server waits on
   isolation" made it sound, and the collector above is
   the proof: what isolation gates is running arbitrary programs in one flat
   address space, not accepting a connection. An inbound server that serves only
   the built-in command dispatcher exposes the same surface the USB cable
   already gives, unauthenticated, to anyone who plugs in. What genuinely
   changes is *reach* — a cable is physical and WiFi is not — which argues for a
   pinned host key and a required client key, not for waiting.
5. Interoperating with OpenSSH, if it is ever worth the protocol's simplicity.

Not yet proven on the handset: `net arsh` compiles into the begonia image and
nothing has run it over the radio, because the transport landed while the phone
was unbootable. The transport itself has since run there — the inbound server
above is measured on the handset — but the outbound `net arsh` client has not.
