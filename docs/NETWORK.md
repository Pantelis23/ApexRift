# The network path

What exists: an Intel 8254x driver (`net/e1000.kr`) with both rings, a frame dispatcher
(`net/net.kr`), ARP with a cache and a responder (`net/arp.kr`), IPv4 (`net/ip.kr`), ICMP echo in
both directions (`net/icmp.kr`), UDP (`net/udp.kr`), a DNS client (`net/dns.kr`), a TCP client
(`net/tcp.kr`), an HTTP/1.1 GET (`net/http.kr`), and **TLS 1.3** (`crypto/tls_conn.kr`). `ping`
works, being pinged works, **`get <name>` fetches a web page by name**, and **`gets`
fetches one over TLS 1.3 from a server whose public key is pinned** — verified against
a real `openssl s_server`, byte-exact, through a network that fragments every record.

What does not exist: DHCP, IP fragmentation in either direction, a routing table beyond "on-link or via the gateway", IP options beyond skipping
them, and — for TLS — certificate *chains*: trust is a pinned SubjectPublicKeyInfo hash,
stage 1 of the staging in [CRYPTO.md](CRYPTO.md). Certificates are genuinely parsed
(`crypto/der.kr`) and **Ed25519 and RSA-2048/PSS signatures are both verified** — the RSA half
on this tree's own bignum (`crypto/bignum.kr`, `crypto/rsa.kr`), against a live `openssl s_server`.
ECDSA is read and identified but not verified, and refused with E226 rather than assumed. No
X.509 path validation, no date enforcement, and no revocation.

## It fetches a real web page

    apex:/$ get kernrift.org /
    resolving kernrift.org via 10.0.2.3
    GET http://kernrift.org/  [104.21.49.197]
      200 -- 662 bytes of headers, 54395 bytes of body (chunked)
      1050 ms, 0 retransmit(s), mss 1460
      fnv1a 0xdafed25fcba7cf65
      | <!DOCTYPE html>

`curl` on the host, over the same path, reports 54395 bytes and `dafed25fcba7cf65`.
**Byte-for-byte identical** — ApexRift's own TCP, its own header parser and its own
chunked decoder produced exactly the document curl did. A matching *length* would not
have shown that; a de-chunker that drops or duplicates one boundary byte produces a
body of the right size and the wrong content, which is why `get` prints a fingerprint
and `tools/fnv.py` computes the same fold on the host.

Worth stating because it was the earlier prediction and it held: **this needed neither
DNS nor TLS.** The address came from the host, and port 80 serves 200 directly.

The `link` command says exactly this in its last line, on purpose. A MAC address, a
link state and a frame count read as connectivity to anyone who does not already know
better.

## The shape of it

    net/e1000.kr    rings, DMA, the card
       |
    net/net.kr      one place that takes frames off the ring, and dispatches by ethertype
       |  \
    net/arp.kr  net/ip.kr
               |
            net/icmp.kr

**Exactly one thing calls `e1k_recv`.** With a single protocol a resolver could poll
the ring itself and discard whatever was not its answer; with several, the frames it
discards include ARP requests we are supposed to answer and echo replies another
caller is waiting for. A discarded frame is gone — the descriptor is already handed
back — so "not mine, therefore dropped" is a bug that surfaces only as some *other*
protocol mysteriously timing out. Callers wait on their own flag and turn the crank
with `net_poll`.

## Being reachable at all

A responder that only runs while we are waiting for something is not a responder.
Every poll loop here belongs to a caller waiting for its own answer, so until
`net_idle_poll` existed ApexRift answered ARP and ICMP only during the few
milliseconds it spent inside `arp` or `ping`, and was otherwise — from the link's
point of view — a machine that is not there. The shell's key-wait is the idle point,
so that is where the crank turns.

Its buffer is static, not allocated: it runs on every pass of the input loop, and an
alloc/dealloc pair there would churn the heap thousands of times a second for a buffer
that lives for one frame.

## The card

`8086:100e`, the 82540EM, because QEMU has one by default and because the legacy
descriptor format is small enough to hold in one's head. BAR0 is a memory-mapped
register block; an I/O-space BAR0 is refused rather than treated as an address.

`e1k_init` sets `PCI_COMMAND` MEMORY and MASTER. Measured under SeaBIOS, MEMORY is
already set and MASTER is not — so only half of that write is load-bearing here, and
the gate cannot prove the other half. That is recorded in the source rather than
mistaken for coverage.

A register block reading all-ones is a BAR nobody is decoding, and `e1k_init` refuses
on it. Without that check a card that is present and broken and a card whose BAR is
undecoded are the same observation.

## The two rings, and the one thing that is not symmetric

Both rings are legacy 16-byte descriptors: 8 transmit, 64 receive, one 2 KiB buffer
each, 128-byte aligned bases. The receive count is load-bearing: TCP advertises a
65535-byte window on the promise that all of it can land without loss, and 64
descriptors hold a full window (45 MSS frames) with 19 slots spare — the ring was
grown from 16 for exactly that reason (the solved cold-start defect below). DMA means the **card** dereferences those addresses, so
they are physical; ApexRift identity-maps the low 4 GiB, so virtual equals physical
today. That is the assumption that breaks first if paging ever stops being an identity
map, which is why it is written down.

**The tails mean opposite things.**

| | `TDT` (transmit) | `RDT` (receive) |
|---|---|---|
| meaning | the last descriptor the **driver handed the card** | the last descriptor the **driver gave back** |
| initial value | `0` | `count - 1` |
| moved | after filling a descriptor | after consuming one |

Initialising `RDT` to 0 the way `TDT` is initialised leaves the card exactly zero usable
descriptors. Initialising it to "the next one to be filled" leaves it one, and the ring
stalls after a single frame — which looks like a driver that works, because the first
frame arrives.

The gate covers this with a session of eighty resolutions across sixty-four
descriptors. A single exchange cannot distinguish a ring that recycles from a ring
that has sixty-three spares.

## The measurement that cost an afternoon

**QEMU refuses all inbound traffic for one second after the guest writes RCTL.**

`hw/net/e1000.c`, QEMU 8.2.2:

```c
static void set_rx_control(E1000State *s, int index, uint32_t val)
{
    s->mac_reg[RCTL] = val;
    ...
    timer_mod(s->flush_queue_timer,
              qemu_clock_get_ms(QEMU_CLOCK_VIRTUAL) + 1000);
}

static bool e1000_can_receive(NetClientState *nc)
{
    return e1000x_rx_ready(&s->parent_obj, s->mac_reg) &&
        e1000_has_rxbufs(s, 1) && !timer_pending(s->flush_queue_timer);
}
```

Enabling the receiver arms a one-second timer, and while it is pending the model
answers "cannot receive". The frame is **queued in the net layer, not dropped**, and
delivered when the timer fires.

Nothing inside the guest can see this. `RDH` stays 0, no status bit changes, no
interrupt arrives, `RCTL`/`RDT`/`RDBAL` all read back exactly as written, and the
device traces are silent — `e1000x_rx_can_recv_disabled` fires only for the
link/enable/bus-master cases, not for this one. A card that is being throttled and a
card that was never sent anything are indistinguishable from the driver's side.

This is the case that put "an alternative to QEMU" on the queue. The problem is not
that the model has a quirk — it is that the quirk is **invisible from inside the
machine under test**, and the only way to find it was to fetch QEMU's source and read
it. A test target ApexRift owns would be able to answer "what did you do with that
frame, and why", which is the one question that mattered here.

It matters because a **driven session is fast**. Piping a script into the serial port
runs the whole thing in about ten milliseconds of guest time — `uptime` after a full
scripted session reads `0.01 s`. Any spin-bounded wait expires inside QEMU's one-second
window and reports "no reply" while the reply is sitting in a queue.

So `arp_resolve` waits on the **PIT**, not on a spin count: three seconds of 100 Hz
ticks, retransmitting every half second, with a spin cap underneath purely as a
backstop against a dead clock. Three seconds is also just what ARP does on a real
network, so this is not a QEMU workaround wearing a disguise — but the reason the
number cannot be smaller is a QEMU fact, and the gate proves it: dropping the timeout
to 0.3 s fails the receive row.

## How receive is proved

Transmit is proved by a capture: `filter-dump` writes every frame crossing the netdev,
and the gate reads the pcap for source MAC, ethertype and payload. That is necessary
because "the card set DD" only means the descriptor was consumed — measured, changing
the ethertype leaves DD set and the shell still reports success while the wire carries
something else.

Receive cannot be proved that way, because everything the driver can report about
itself is something the driver wrote. So the proof is ARP: QEMU's user-mode stack
**answers**, and the answer contains `52:55:0a:00:02:02` — a hardware address slirp
generates, which appears nowhere in the ApexRift image. Printing it is evidence the
bytes came off the card.

The negative row carries the same weight. `10.0.2.99` is inside the slirp subnet and
nothing answers for it; an `arp` that reported success there would be reporting its own
request back to itself.

## It reaches the actual internet

Measured 2026-08-17, pinging Cloudflare (104.21.49.197, one of kernrift.org's
addresses) from the guest:

    3 sent, 3 received, 0% loss

Corroborated three ways rather than taken on the shell's word: every reply matches its
request on identifier, sequence and payload; inbound TTL is 255 against our outbound
64, so a real remote host answered; and the pcap's round trip of **16 ms** matches what
the HOST's own `ping` measured independently (15.2-16.0 ms) on the same path.

This needs `net.ipv4.ping_group_range` to include the invoking gid — QEMU's slirp
forwards echo requests through unprivileged ICMP sockets, and Ubuntu ships the range
EMPTY (`1 0`), so out of the box slirp answers pings to 10.0.2.2 itself and silently
drops everything aimed further out. Another thing invisible from inside the guest: the
stack correctly reported E192 (echo sent, no reply) rather than E191 (could not route),
which is exactly right and exactly unhelpful for finding a host sysctl.

**And it produced the cleanest evidence for the flush timer above.** On the first echo
of a session the pcap shows the wire round trip taking 16 ms — while the guest reported
1010 ms. The reply came back in sixteen milliseconds and ApexRift could not see it for
a second, because QEMU's receive gate was still shut.

## Two machines, and QEMU's stack is not one of them

Everything a slirp link can prove is that ApexRift can **ask**. The responder paths are
unreachable there, because nothing on that link ever asks us anything — and untested
responder code is worse than absent responder code.

So the gate runs a *second* ApexRift on a socket netdev and has the first one ping it:

    A  -netdev socket,connect=127.0.0.1:18099   10.0.2.60
    B  -netdev socket,listen=127.0.0.1:18099    10.0.2.50

Neither side is QEMU's protocol implementation; the only thing in the middle is a
socket carrying ethernet frames. B answers one ARP request and three echoes **from its
idle prompt**, having been asked to do nothing, and reports `answered: 1 arp, 3 echo`.
That row is the only proof in the tree that ApexRift is reachable rather than merely
capable of initiating.

It is also why `ipaddr` exists: two machines on one link cannot both be 10.0.2.15.

## Addresses are assumed, not configured

`10.0.2.15` and `10.0.2.2` are the defaults because that is what QEMU's user-mode
networking hands out, and there is no DHCP client. `ipaddr <ip> [gw]` overrides both at
runtime — which is configuration, but manual configuration, and it does not pretend to
be discovery.

Setting the address flushes the ARP cache. Entries learned under the old identity are
not wrong about the *peers*, but the "never learn from a sender claiming to be us" rule
was applied against the old address, so anything it suppressed was suppressed for the
wrong reason.

## The checksum, and the two ways to get it wrong

Both the IP header and the ICMP message carry an internet checksum (RFC 1071): the
one's complement of the one's complement sum of 16-bit big-endian words. There is one
implementation, `ip_checksum`, shared by both — two implementations of the same fold is
two chances to get the end-around carry wrong.

The two classic mistakes both produce a packet that looks perfectly fine locally:

1. **Dropping the end-around carry.** Overflow has to be folded back into the low 16
   bits.
2. **Summing a header whose checksum field is not zero.** The field is part of the data
   it protects.

Neither is visible from the sending side. The packet is simply dropped by whoever
receives it, silently, and looks exactly like a peer that never answered — which is why
the gate folds the sums itself out of the pcap rather than trusting that slirp replied.

### The one mutation nothing can kill

Replacing the fold's `while` with an `if` survives every test, and that is a fact about
arithmetic rather than a hole in the gate. For an *n*-word sum with each word at most
`0xFFFF`, `sum <= n * 65535`, so `hi = sum >> 16` is at most `n - 1`. One fold yields
`sum - hi * 65535`, and at the maximum (`sum = n * 65535`, `hi = n - 1`) that is exactly
`65535`. **A single fold can never produce a value needing a second**, for any
`n <= 65536` words — and an IP datagram caps at 32768. The loop and the `if` are
equivalent for every input that can reach them.

It stays a loop because the loop is what the algorithm *is*, and because a future
caller summing something larger than a datagram would need it. Recorded here so nobody
mistakes it for coverage, and so nobody "fixes" the gate to try to catch it.

Verification uses the same property in reverse: a *correct* header sums to zero
including its own checksum field, so `ip_handle` and `icmp_handle` check by folding the
whole thing and comparing to zero, without having to zero a field in a buffer they do
not own.

## The sender kept one segment in flight, and that hid three gaps

Until 2026-09-26 `tcp_send` emitted a segment and **blocked for its
acknowledgement** before emitting the next, so at most one MSS was ever
outstanding — one segment per round trip, whatever the link could carry.
`tcp_remember` held exactly one segment; there was no retransmit queue.

Nothing noticed, because nothing sends much: `http.kr` sends a request and
`arsh_tcp_send` sends keystrokes, both inside one segment. And the receive-side
throughput figures say nothing about it — **we are the receiver there**, and
congestion control is a sender-side algorithm.

Stop-and-wait was also *why* two other things could be missing:

- **The peer's advertised window was never read.** One MSS is inside any window
  a peer can legally advertise, so ignoring it was safe. A sender that keeps
  several segments outstanding must honour it or overrun the peer's buffer —
  which looks exactly like a lossy link.
- **The peer's window SCALE was parsed and thrown away.** The option walker set
  a flag meaning "this peer scales" and discarded the shift at `o + 2`. RFC 7323
  also says a SYN's window is never scaled and a shift above 14 must be clamped;
  both are now honoured and both have cases in `tcptest`.

A congestion window would have had nothing to bound: `cwnd` decides how much
*may* be outstanding, and the answer was structurally one.

### What replaced it

`tcp_send` now fills the window, bounded by the smaller of the peer's window and
`cwnd`, with slow start and congestion avoidance (RFC 5681) and a go-back-N
retransmission on timeout. **Slow start shipped in the same change on purpose**:
a sender that fills a 64 KiB window with no congestion control is *more*
aggressive than the 1460 bytes it replaced.

**A send of one segment behaves exactly as it did** — one emit, one wait —
because a window of at least one MSS makes the new loop degenerate to the old.
That is every send this tree currently makes.

### The measurement that changed the design

The first version copied into a 256 KiB ring buffer. Measured on 1 MiB:

| sender | through QEMU slirp |
|---|---|
| old stop-and-wait | 1.37 s |
| windowed, **copying** ring | **2.00 s — slower** |
| windowed, **borrowed** buffer | 1.38 s |

slirp has essentially no round-trip time, so a window has nothing to hide and
the copy was pure added work. `tcp_send` is synchronous, so the caller's buffer
is alive for the whole call and retransmission can read from it directly — no
ring, no compaction. **A zero-latency link cannot show what windowing buys**,
which is why `net txsend` exists on the handset: WiFi has real RTT, and
stop-and-wait's ceiling there is MSS/RTT.

### How it is proved

`tcptest` carries 189 synthesised cases (was 152), including the window
arithmetic, the send accounting after a duplicate acknowledgement, and the
congestion window's three regimes. Fourteen mutations of this code were run and
all fourteen were caught.

End to end, `txsend <ip> <port> <bytes>` and `net txsend` send a generated
pattern and print **what the peer says it received** — its own count and FNV-1a.
A sender that loses, duplicates or reorders its own data cannot produce a
matching answer by accident, and this end has no way to know what crossed the
wire except by being told.

On the handset `net txsend` must call `beg_net_claim()` first, like every other
outbound command. This board has **one TCP control block**, so the inbound
`arsh` listener occupies it and `tcp_connect` answers `E_TCP_BUSY` — which is
true and says nothing about the reason or the remedy. The first version of the
command omitted the claim and failed with exactly that, on a handset whose
network was working perfectly.

**The claim is not about the direction of the connection, and the gate row that
polices it used to think it was.** The row counted outbound *dials* only, so
`usbnet serve` — a `tcp_listen` with no claim in front of it — sat green while
being broken in exactly this way: with a shell configured, it failed
`E_TCP_BUSY` too. A listener occupies the single control block just as a dialler
does. The row now counts every socket-taking call in the board file,
`tcp_listen` included, and requires one claim each.

### What is still not measured

**The handset number is owed.** Everything above is proved by `tcptest`, by
mutation, and end to end through QEMU slirp — and slirp is precisely the link
that *cannot* show what windowing buys, because it has no round-trip time to
hide. `net txserve <port> <bytes>` exists for the real measurement (the phone
listens and the desktop dials, because a desktop firewall that drops inbound TCP
is a policy on someone else's machine and not this tree's to fix). It has not
been run: the handset needs a power-button press after a swap that hung past USB
enumeration, and nothing in this document should be read as a WiFi throughput
claim until it has.

## Known-unprovable, recorded rather than implied

Mutation testing found these survive the gate — 14 of 19 mutations are killed, and
these five are not. They are kept because they are correct on real silicon, not
because anything here demonstrates them:

- **`RCTL.BAM`** (accept broadcast). Every inbound frame in these tests is unicast to
  our MAC, so clearing BAM changes nothing. Proving it needs an inbound broadcast that
  slirp does not generate.
- **`TIPG`** (inter-packet gap). QEMU's model does not enforce a gap; zeroing the
  register changes nothing. Real silicon does enforce it.
- **The ARP opcode check.** Nothing on this wire sends us an ARP *request*, so treating
  one as a reply is undetectable here.
- **The target-address check** (`tpa` is us). No frame on this wire is a reply
  addressed to somebody else.
- **Clearing DD on a consumed descriptor.** QEMU's `e1000_receive_iov` rewrites the
  whole descriptor when it refills it — status cleared, then set — so the driver's own
  `store8(d + 12, 0)` is redundant *here*. It stays for hardware that does not.
- **`RDT` initialised to `count` rather than `count - 1`.** QEMU does not range-check
  the tail; real hardware treats a tail equal to the ring size as out of range.

The **retransmit** was on this list and came off it, which is worth recording because
the proof was accidental. The session-A frame count is exactly 2 — the first request is
answered, the 0.5 s retransmit is answered again, and both replies are flushed together
when QEMU's gate opens. Deleting the retransmit makes that count 1. The assertion was
added to *explain* QEMU's queueing and it proves the retransmit as a side effect.

### What the sweep says

28 mutations against IP, ICMP and the ARP cache; **27 killed**, the survivor being the
fold above. Getting there took three corrections worth naming, because each one is a
way a mutation harness lies:

- Two mutations were **arithmetic no-ops**: they set a checksum field to `0xFFFF`
  before summing, and `0xFFFF` is negative zero in one's complement, so the sum is
  unchanged. They looked like surviving mutations and were not mutations at all.
- Several `sed` patterns went **stale** when the error codes landed, matched nothing,
  and scored an unmutated build as a survivor. The harness now hashes the tree and
  reports `NO-OP` instead.
- The self-test **destroyed the state it ran in**: `arp_cache_valid` clears the valid
  byte as a side effect, so scanning the table under a zero lifetime swept every entry
  including the gateway. Every later assertion then failed — in the baseline and in all
  28 mutants alike — and the harness reported a perfect 28/28. That one is the
  dangerous direction: stale patterns produce false survivors and understate
  confidence, while a poisoned baseline produces false *kills* and overstates it. It
  was caught only because `M0 baseline (must survive)` is itself an assertion.

## DNS, where the refusals are a security boundary

Everywhere else in this stack a rejection protects correctness. Here it protects
against a forged answer: a DNS reply arrives over UDP from **whoever answers first**,
so every field is attacker-controlled to anyone who can guess a source port and a
transaction id. Both are more guessable than they should be, because there is still no
entropy source — recorded in `dns_resolve` beside the same admission in `tcp_isn`.

**The hard part is name compression, not the query.** A name may end in a two-byte
pointer to an earlier offset, and the target may end in another pointer. Two bytes buy
an attacker an infinite loop in an unbounded parser, so every walk is bounded and every
offset is checked against the message length before it is followed.

Three things the self-test constructs that no working resolver will ever send:

- **A pointer that points at itself**, and a two-step cycle. For these the gate
  *reaching its next line* is the assertion — a missing bound does not fail a check, it
  hangs the machine.
- **A four-byte A record whose data sits past the end of what was received.** Bounded,
  it is refused; unbounded, four bytes are read out of a network-filled buffer and
  returned as an address nobody sent.

### A cache, and upstreams to fail over to

From an older design note for a local DNS stub. Most of that design solves a Linux
problem this tree does not have — there is no libc resolver to point at `127.0.0.1` and
no `/etc/resolv.conf` to avoid depending on, because the kernel *is* the resolver. Three
parts survive the move, and they are in `net/dns_cache.kr` and `dns_resolve`:

**The cache is not only a speed feature.** Every lookup that leaves the machine is a
datagram answered by whoever replies first, so it is a chance to be lied to; fewer
queries is fewer chances. That only holds if it expires honestly, which is the whole
difficulty — a cache that keeps an answer past its TTL is not fast, it is wrong, and it
is wrong silently for as long as the machine is up.

Sixteen entries, expiry evaluated on read as in `arp.kr`, oldest-first eviction, and
four rules that a working resolver never exercises:

- **A zero TTL is not cached.** RFC 2181 §8: that is a server asking not to be, and it
  is how load balancing and failover are expressed. Caching it anyway pins a client to
  one endpoint for as long as the resolver feels like.
- **A TTL with the top bit set is treated as zero**, also RFC 2181 §8 — and it is where
  an unclamped seconds-to-ticks multiply overflows. Everything else is clamped to a day.
- **A name too long for the key is not cached, never truncated.** Truncating makes every
  name sharing a long prefix one entry, so a lookup for one host is answered with
  another host's address. A shorter cache is a cost; a colliding cache is a redirection.
- **Names are folded to lower case** (RFC 4343). Without it `Example.com` and
  `example.com` are two entries for one name — correct answers, twice the queries, and a
  hit rate that reads as a cache that does not work.

**NXDOMAIN is cached too**, for a fixed 30 seconds. It is an answer, and resolving a
name that does not exist otherwise costs a full timeout every single time — the slowest
thing a resolver can do, done for the failures. The lifetime is fixed rather than read
from the SOA MINIMUM because the authority section is not parsed, and guessing longer is
how a name that has just been created stays unreachable.

**The parser is deliberately not involved.** `dns_parse` stays side-effect free apart
from the last-answer fields; insertion happens in `dns_resolve` after the transaction id,
the question echo and the rcode have been checked. A cache filled from inside the parser
is filled from replies that have not finished being validated, which is how a cache turns
into the attack surface it exists to shrink.

**Up to four upstreams, tried in order**, so an upstream that stops answering costs one
timeout rather than every lookup from then on. Entry 0 *is* the primary rather than a
copy of it, a duplicate is refused (a list holding one address four times fails over to
itself), and each attempt gets **a fresh transaction id and source port** — reusing them
across upstreams would widen an off-path attacker's window from one timeout to all of
them, and it would be the retry, added for robustness, that widened it.

**Only a transport-shaped failure is retried.** A name error is an *answer*: asking a
second resolver until one likes the name is shopping for the reply you wanted, and it
turns one resolver's NXDOMAIN into a suggestion. A truncated answer is an answer too, and
the remedy is TCP, which does not exist here — no other upstream will send it smaller.

`dns` prints the table, the upstreams, which one answered last, and the counters:
hits, negative hits, misses, stored, expired, evicted, refused. **Expired and evicted are
separate numbers** because they say different things about the size of the table, and
**refused is not a failure** — honouring a zero TTL looks exactly like a broken cache
unless it is counted on its own.

Two things the gate found, both worth keeping:

- The predictability check reads a capture of two lookups and requires the transaction
  ids to differ. With a cache the second lookup never reached the wire, so the capture
  held one id and **a working cache read as a predictable generator**. The harness now
  flushes between them.
- The first version of the retry test asserted "with no link". It passed alone and failed
  in the gate, which runs `dnstest` **with** a netdev: a real resolver answered NXDOMAIN
  for the made-up name, so the row measured the host's DNS. And slirp forwards port 53 to
  the host whatever the destination, so even `192.0.2.1` — unroutable by definition —
  answers. Only an address slirp must ARP for and cannot find is actually dead.
- **A pointer above offset 255.** A compression pointer is fourteen bits — six in the
  low half of the first byte, eight in the second. Every other message in the suite is
  under 256 bytes, so the high six are always zero and a parser that drops them behaves
  identically. Measured: that mutation survived everything until a message long enough
  to need them was built.

Two more rules with no forgiving failure mode:

- **A type-A record is exactly four bytes.** Anything else is not an address, whatever
  the type field claims, and reading four bytes out of it anyway is how a parser
  invents one.
- **A UDP checksum that folds to zero must be transmitted as `0xFFFF`.** In IPv4 a zero
  in that field means "not computed", so the one datagram in 65536 whose sum comes out
  zero would travel unprotected. It never occurs in the gate's traffic, so the test
  *searches* for a payload that produces it — proving the case is reachable — and then
  pins the mapping.

## TCP, and the two things that must be exactly right

**The pseudo-header.** TCP's checksum covers twelve bytes that are never transmitted:
source address, destination address, a zero, the protocol number, the TCP length. Omit
them and the checksum is perfectly self-consistent and rejected by every peer on
earth — silently, presenting as a peer that ignores your SYN. It is built into the
twelve bytes immediately *before* the segment, which on receive is the tail of the IP
header we have finished reading, so the sum stays contiguous with no copy. (Nothing
may read the IP header after `tcp_handle` is called; `ip_handle` says so at the call
site.)

**Sequence numbers wrap at 2^32.** `a < b` is not the question — "is a before b" is,
and the two disagree exactly at the wrap. Comparison uses the signed 32-bit difference.
A plain unsigned compare works flawlessly for four gigabytes and then treats every new
sequence number as ancient history: the connection hangs once, after 4 GiB, on somebody
else's machine. `tcptest` reaches that case by fabricating a control block at
`0xFFFFFFF0` rather than by moving four gigabytes.

**SYN and FIN each occupy a sequence number** although neither carries data. Getting it
wrong makes every acknowledgement one short, and the peer retransmits until it gives up.

**The ISN is not random, and that is a weakness rather than a simplification.** RFC 6528
wants an initial sequence number an off-path attacker cannot guess, because guessing it
lets them inject data into someone else's connection. There is no entropy source in this
tree yet — see step 6 below — so it is the tick counter stirred, predictable to anyone
who can estimate our uptime. Written into `tcp_isn` as a weakness rather than hidden
behind a plausible-looking expression.

## Reassembly, and why a WiFi fetch ran at 190 KB/s

**A segment that starts past `rcv_nxt` is kept, not dropped.** This stack used to drop
it and wait for the peer to fill the gap. Measured on the handset over an Android
hotspot, 1 MiB per fetch, that made throughput bimodal. A fetch that lost nothing ran at
~480 KB/s. A fetch that hit anything ran at 87–205 KB/s: 61 segments thrown away for 17
holes, every one refilled by the server's retransmit timer, with its congestion window
collapsing each time.

The holes were not our receive ring overflowing. Its peak occupancy was one frame, and
every frame the radio delivered was parsed and handed up. Most were not even real
losses. With reassembly in, the same fetches show 0–4 segments past a hole each, every
one filled within two ticks, which is reordering. It cost a whole flight only because
the flight behind it was discarded.

The receive buffer is linear and cumulative, so a kept segment is written straight to
`tcp_rx_len + (seq - rcv_nxt)` and its range is remembered (`TCP_OOO_MAX` = 16, merged
on overlap). When the hole closes, `rcv_nxt` walks across every range it now reaches.
Nothing is copied twice, and `tcp_available()` still counts only the contiguous prefix.
Two bounds hold. Only bytes inside the advertised window are kept, since a sequence
number must not pick where a peer writes in a 2 MiB buffer. A segment that would need a
seventeenth range is dropped exactly as before. A FIN on a kept segment is honoured
when `rcv_nxt` reaches its sequence number, even if the window trimmed the bytes before
it.

```
                        before              after
fetches measured        8                   8
KB/s                    87 - 506            355 - 480
segments past a hole    0 - 127             0 - 4
holes refilled late     0 - 48              0
```

The ceiling after that was the window: 65535 bytes unscaled over a ~100 ms round trip
is about 650 KB/s, before slow start.

## Window scaling per carrier, and delayed acknowledgement

**The receive window is now the carrier's, not a constant.** `link_rx_window()` joined
the link contract. The e1000 answers 65535, for the ring-derived reason at
`TCP_WIN_CAP`. The handset's USB link also answers 65535, since nobody has measured it
past that. The radio answers 1 MiB, because its receive ring's peak occupancy was one
frame across every measured fetch. When the carrier's window exceeds the field, the SYN
offers the RFC 7323 shift that reaches it (5 for a megabyte). Scaling is in force only
if the SYN+ACK carries the option back, a listener answers it only when it was offered,
and a SYN's own window is never scaled. The option walker requires an option to end
inside the header. Two hostile SYNs in `tcptest` put a length and a value past it, over
payload bytes that would otherwise parse.

Scaling alone moved a 1 MiB fetch over the Vodafone router from ~533 KB/s to ~550. The
counters said why: 723 ACKs for 724 segments, and the radio's command ring backing up
under them at 731 us per frame sent. **One ACK per two full in-order segments** (RFC
5681 4.2), with the lone one flushed by `tcp_tick` on the next clock tick, took it to
624–812 KB/s across ten fetches. Anything the peer is waiting on is acknowledged at once:
out of order, behind or closing a hole, a duplicate, a segment the window cut, PSH, FIN.
Those drive fast retransmit and end transfers.

```
                        unscaled   scaled    scaled + delayed ACK
KB/s (Vodafone, 1 MiB)  533        550-556   624-812
ACKs per 724 segments   723        723       ~364
ms handing ACKs to chip -          533       42-342
```

One fetch in that run took 6.4 s: no hole, no retransmit, 196 ms of radio time. The
desktop, fetching the same file on the same WiFi in between, had a 2.7 s outlier of
its own against its usual 0.65 s. That is the path, not this host.

**The desktop's 0.65 s was the far server's limit, not a target.** Its own line
tests at 99.3 Mbit/s down (Ookla, same Vodafone line, 2026-09-14), so those fetches
measured the internet server. The fair measurement is a server on the LAN: the
desktop at 192.168.2.2 serving 1 MiB of random bytes with `python3 -m http.server`,
fetched over the radio.

```
net get 192.168.2.2 8099 /f1m.bin     (3 runs + 1, body FNV-1a equal to the file)
kilobytes per second      1024-1089   (8.2-8.7 Mbit/s)
tcp data segments         721, no hole, no reorder, no retransmit
radio ms receiving        187
radio ms sending          50-155
RX ring peak occupancy    3 of 7, never full
sends that found the TX ring full   210 of 406 frames sent
```

So the phone is the limit, and not by losing packets or falling behind on
receive: of about a second, the radio accounts for a quarter. More than half of
the ACKs found the command ring full and waited for a descriptor, which paces the
sender. Getting ACKs off the MCU command ring is the thing to look at.

`tcptest` covers each piece with a synthesised segment: bytes at the right offset,
merged ranges, disjoint holes closed in order, both window edges, the table bound, a
kept FIN, a window-cut FIN, and a re-armed connection carrying no stale ranges. Every
condition was mutated and every mutation turned the suite red, except two equivalents
that were resolved in the code instead: a redundant FIN guard was removed, and a window
guard got a row far enough past the edge for its absence to crash the case.

## SACK, as the receiver

Over the handset's radio, a megabyte window let the access point's queue
overflow. One to three segments were lost per fetch, and without SACK our
cumulative ACK told the server only where the first hole started. The receive
side of RFC 2018 needs nothing reassembly does not already know. The ranges in
`tcp_ooo_tab` become SACK blocks by offsetting them against `rcv_nxt`.

* **Our SYN offers SACK-permitted** (NOP NOP 4 2, after MSS and window scale).
  A SYN+ACK answers it only when the client offered it. SACK is in force only
  if both SYNs carried it, and a SACK-permitted option with any length but 2 is
  not permission.
* **Every segment after the handshake carries blocks while ranges are held.**
  Up to four fit (NOP NOP 5 len, 36 of the 40 option bytes). The block holding
  the most recently received segment goes first (RFC 2018 section 4), and the
  rest follow in table order without repeating it.
* **Blocks give way to data.** MSS counts data, not options (RFC 6691), so a
  data segment carries only as many blocks as fit in 1480 bytes of TCP, and a
  full-sized one carries none. SACK is advisory, so fewer blocks are correct.
* **Blocks the peer sends are ignored.** This end's retransmission is a single
  segment on a timer, and RFC 2018 lets a sender disregard SACK information.

`tcptest` reads the option bytes back from the emitted segment, not from the
composer's variables (`tcp_last_opt_byte`). It covers the offer, both answers,
a wrong length that ends inside the header, one block, two blocks newest-first,
a grown range moving to the front, an absorb that moves the newest range to the
table's first slot, holes filling until no option is sent, five ranges
reported as four blocks, and no option without agreement. Of 14 mutations, 10
turned the suite red on the first run. Two survivors named missing rows, the
wrong-length and absorb cases above, which now kill them. The other two were
dead code and were removed: a reset in `tcp_connect` (every path to
ESTABLISHED assigns the flag) and an RST exclusion guarding a segment this tree
never sends.

**Writing that rule exposed an IP bug.** `ip_send` refused datagrams over
1480 bytes, not over the 1500-byte MTU that E190's entry states, so a full-MSS
segment (20 + 1460) could never be sent. Nothing had sent one. The limit is now
1500, `nettest` sends a 1500-byte datagram and has a 1501-byte one refused, and
the gate finds the 1500 whole in the capture. `tcp_send` also caps its segments
at 1460 whatever MSS the peer advertises, since a jumbo-frame peer's 8960 does
not fit this link.

Measured against the desktop's Linux server (`SACK agreed with the peer 1`):
HT + reordering + SACK ran a 2 MiB fetch at 3.4-4.2 MB/s with a 64 K window,
and at 1.2-2.8 MB/s with the megabyte, where the cost is the command ring the
ACKs go through (RADIO.md, "From 1 MB/s to 4 MB/s on the LAN").

## HTTP, and two things that look optional

Both measured against kernrift.org:

- **`Host:` is mandatory.** The address is Cloudflare anycast serving an enormous number
  of sites; the same request without it returns **403**, not 200. A client that omits it
  works against a single-site server and fails against most of the web. The gate's own
  server now demands it, because a server that ignores it cannot catch a client that
  forgets it — measured, deleting the header passed every row.
- **`Transfer-Encoding: chunked` is the default**, not an exotic case. A client that
  reads until close and returns the raw stream produces a body with hexadecimal length
  prefixes spliced through it. Nothing errors; the output is quietly wrong.

## Testing what no peer will send

The gate is **hermetic**: QEMU's `guestfwd` runs a fixed responder per connection, so it
measures ApexRift rather than someone's uptime. Three servers — chunked with an odd final
chunk, Content-Length with a 404, and a two-digit status line — plus a port with nothing
on it.

But a live server only ever sends correct, in-order segments to the right port, so the
whole rejection half of `tcp_handle` is unreachable that way. Measured: **with the
inbound TCP checksum check deleted, the entire tcp+http section passes, and so does a
real fetch of kernrift.org.** `tcptest` synthesises 19 segments through the real
`net_dispatch -> ip_handle -> tcp_handle` path to cover it — corrupt checksums, wrong
ports, gaps, out-of-order FINs, a SYN+ACK acknowledging the wrong byte, and the wrap.

## Being connected to, on the handset

Everything above opens connections. This end can also accept them, and on
begonia's CDC-EEM link that is the direction that could actually be proved.

**The proof was blocked on someone else's machine.** The handset could open a
TCP connection outward, and the desktop it was tested against drops inbound TCP
by default — so the SYN never landed, and the finishing measurement for the USB
ethernet work sat behind a firewall rule this tree has no business changing.
Inverting the direction removes the dependency entirely: the desktop connects
out, which its own policy already permits, and nothing needs to be configured on
either side.

`tcp_listen` and `tcp_accept` add a passive open — `TCP_LISTEN` and
`TCP_SYN_RCVD`, the two states a client never enters. Measured on the handset,
with `nc` on the desktop:

```
ping 10.0.2.15          2 packets, 0% loss
client connected        peer mss 1460
banner bytes sent       31
bytes received          23
fnv1a of what arrived   996c556363a7a360
retransmits             0
tcp state after close   0
```

and independently on the desktop, over the same 23 bytes it sent:

```
len=23 fnv1a=996c556363a7a360
```

**Bytes in both directions, checked by a hash computed on two machines**, and a
clean four-way close with nothing retransmitted. A byte count alone would pass on
a connection that delivered the wrong bytes in the right quantity.

Two things in the passive open are easy to get wrong and are called out in the
source. The four-tuple demux **cannot** run in LISTEN — a listener has no peer,
and matching against an address of zero rejects every real client — so the
passive open is handled before it and on its own terms. And the ACK completing
the handshake **must not** return early: a client's first bytes commonly ride in
that same segment, and returning there would discard data the same segment
acknowledges.

## Error codes

184–188, documented in [ERRORS.md](ERRORS.md). 188 (`E_ARP_NO_REPLY`) is deliberately a
code for something that is **not a fault** — an unanswered address is an ordinary thing
to find on a network, and the row exists so the shell reports it in the same shape as
every other refusal.

## Next

The destination is a `curl` and an `ssh` that ApexRift owns end to end. The path there
is mostly not networking, and the honest order matters more than the enthusiasm.

**All eight steps are now done or deliberately superseded.** What is left on this page
is one item — **TCP congestion control** — and it is the only thing below not marked
through. The list is kept in full because the order it was built in, and the two
predictions that held, are worth more than a shorter page:

1. ~~**ARP cache, and answering requests addressed to us.**~~ **Done.** Eight entries,
   60-second expiry evaluated on read, oldest-first eviction.
2. ~~**IP + ICMP echo.**~~ **Done**, in both directions.
3. ~~**UDP + DNS.**~~ **Done**, and now cached. Compression pointers bounded against
   cycles, random transaction id and source port, a zero UDP checksum transmitted as
   0xFFFF because zero means "not computed", and a sixteen-entry cache with negative
   caching and four upstreams — *A cache, and upstreams to fail over to*, above.
   `tests/dnstest.kr` covers 81 synthetic cases, none of which needs a network.
4. ~~**TCP.**~~ **Done** as a client — handshake, sequence accounting, retransmission,
   orderly close — **and as a passive open**: `tcp_listen`/`tcp_accept`, documented
   under *A passive open* below. Reassembly landed with the WiFi work (*Reassembly,
   and why a WiFi fetch ran at 190 KB/s*, above), TIME_WAIT is a real state, and
   window scaling and SACK are both negotiated. **What is genuinely missing is
   congestion control** — `net/tcp.kr` still opens with "no congestion control
   beyond a fixed window", and that is the one remaining item on this line.
5. ~~**HTTP client.**~~ **Done.** The prediction held exactly: the first real 200 needed
   neither DNS nor TLS. Both of the details flagged as easy to miss turned out to be
   load-bearing, and both are now gated — see the HTTP section above.
6. **Entropy and crypto primitives.** Partly done. The RNG is real (RDRAND/RDSEED
   probed via CPUID, jitter mixed in always, source reported honestly), SHA-256
   exists in `std/sha256.kr`, the AEAD is ChaCha20-Poly1305 verified against both
   OpenSSL and python-cryptography, and **curve25519 is done**: `crypto/field25519.kr`
   plus `crypto/x25519.kr`, matching every RFC 7748 vector and OpenSSL.
   **Done.** SHA-512 (`crypto/sha512.kr`) and Ed25519 (`crypto/ed25519.kr`) both landed,
   in that order, because RFC 8032 is defined over SHA-512. Step 6 is complete:
   RNG, SHA-256, SHA-512, ChaCha20-Poly1305, X25519 and Ed25519, none borrowed.
7. **TLS 1.3.** Every piece except the socket. Verified, in the order it was built:
   the KEY SCHEDULE (`crypto/hkdf.kr`: HMAC-SHA256, HKDF, HKDF-Expand-Label,
   Derive-Secret) against RFC 8448; the RECORD LAYER (`crypto/tls_record.kr`)
   **cross-sealed** with python-cryptography rather than compared against it, because a
   wrong nonce or AAD yields a tag that will not verify rather than different bytes; the
   HELLO MESSAGES (`crypto/tls_handshake.kr`) with the parser judged by RFC 8448's published
   ServerHello and HelloRetryRequest and the encoder judged by `openssl s_server`, the
   only witness that can call our ClientHello valid TLS rather than merely consistent with
   our own model; and the HANDSHAKE itself (`crypto/tls_client.kr`) — transcript, all four
   traffic secrets, both Finished MACs — against **every intermediate RFC 8448 publishes**,
   which is what makes a self-consistent mistake impossible to hide. CertificateVerify is
   checked against a real python-cryptography Ed25519 signature over RFC 8446 §4.4.3's
   130-byte structure.

   **Certificate verification is staged** rather than chosen, and stage 1 is what the code
   above implements: a **pinned public key** plus an Ed25519 certificate, needing no chain
   walk, no ASN.1 parser and no new crypto. Stage 2 is ECDSA P-256 or RSA-2048 plus a
   minimal X.509/DER parser, to reach a public site; stage 3 is a CA bundle with real path
   validation. The clock that stages 2 and 3 need is already here (`core/cmos.kr`), and
   Roughtime is its upgrade rather than its alternative — see [CRYPTO.md](CRYPTO.md).
   Revocation (OCSP/CRL) is **out of scope and recorded as a gap**, not silently skipped.

   **Done, live, and all three stages shipped.** `crypto/tls_conn.kr` drives the flight
   over the existing TCP path and `gets` fetches an HTTPS document from `openssl
   s_server`, byte-exact by fingerprint, through a relay that fragments every record and
   with a certificate message larger than one. The pin store is a text file in ArFS.

   **Stage 2** (a DER/X.509 parser plus ECDSA and RSA) and **stage 3** (a curated root
   set with real path validation) both landed on 2026-09-25: `crypto/chain.kr`,
   `crypto/ca_roots.kr` and `crypto/p384.kr`. The roots are **compiled in** rather than
   read from disk, because a key on the filesystem is chosen by whoever can write the
   filesystem; an ArFS `ca` file is additive on top. P-384 and SHA-384 exist because
   `kernrift.org`'s own chain needs them — measured, not anticipated: that server serves
   that chain whatever the client offers. Expiry, host matching, EKU and
   `nameConstraints` are all enforced, and the gate carries 59 chain outcomes checked
   against a reference plus the refusals (E227, E229, E230) that prove the roots do not
   vouch for a stranger's CA.

   **Revocation (OCSP/CRL) remains out of scope by decision**, and is the only part of
   this step that is not built.
8. ~~**SSH.**~~ **Superseded, and built as something else.** The decision (2026-09-08)
   was to write **our own protocol** rather than implement SSH: our own client, from
   KernRift, keeping SSH-compatible primitives so interoperating later stays possible.
   That is **ARSH**, and the server runs on the handset today — see
   [ARSH.md](ARSH.md).

   **The isolation objection above was narrower than it read.** What isolation gates is
   running *arbitrary programs*; the inbound server serves only the built-in command
   dispatcher, which is the same surface the USB cable already offers to anyone who can
   plug in, unauthenticated. What genuinely changes is **reach** — a cable is physical
   and WiFi is not — and the answer to reach is a pinned host key and a required client
   key, both of which it has. Running arbitrary programs over it still waits on a
   process model.

Steps 6 and 7 were the bulk of the work behind both end goals, and the failure mode
there is the one this tree keeps running into: **a weak RNG breaks TLS and SSH with no
observable symptom.** Nothing in a passing handshake distinguishes good entropy from
bad, which puts it in the same category as the QEMU receive gate above — something that
has to be proved from outside, because the machine cannot see it from inside.

## Solved defect: the first TCP connection after boot truncated a large body

**Found by the stress suite on 2026-08-25; root cause established from the wire
and fixed the same week** (`TCP_WIN_CAP` in `net/tcp.kr`).

```
apex:/$ get 10.0.2.103 big.local /b
get: malformed chunked body (E201)
  tcp state 0, 87234 bytes received          <- of 100000
apex:/$ get 10.0.2.103 big.local /b
  200 -- 92 bytes of headers, 100000 bytes of body (chunked)
  fnv1a 0x18ecdf022ce50984                   <- matches the host's own hash
```

The decisive instrument was `-object filter-dump` on the netdev and a
frame-by-frame diff of the failing first connection against the succeeding
second one **in the same run**. Three mechanisms stacked:

1. **The advertised window overran the receive ring — on every connection, not
   just the first.** The guest advertised 65535 bytes against a 16-descriptor
   rx ring, and slirp delivers the whole advertised window at memory speed
   while the guest drains the ring at about half that rate (each ACK is a
   synchronous transmit). From stream offset ~46 KB on, every other frame hit a
   full ring and was dropped. The capture shows the first and second connection
   losing the *same* frames: in-order delivery stalled at byte offsets 45260,
   46720, 84314 and 85774 in both.
2. **Recovery ran at the mercy of the peer's retransmit timer.** This stack
   keeps no out-of-order data, so every gap cost one slirp RTO plus a crawl of
   resends. That is why even the *succeeding* fetch took 5.5 s.
3. **Only the first connection's RTO ladder outlasted `tcp_drain`.** slirp
   derives its RTO from its first RTT sample, counted in 500 ms slow-timer
   ticks. The guest's boot-to-SYN latency (~0.995 s) parks the first
   handshake exactly astride a tick — `SLIRP_DEBUG=call` shows `tcp_slowtimo`
   running between the SYN-ACK and its ACK — so the sample reads 2 ticks
   instead of 1 and the ladder runs 3 s then 6 s (later connections: 1.5 s
   then 3 s). `tcp_drain`'s 5 s no-progress limit sits exactly between 3 and
   6: the first connection was abandoned mid-recovery at 87234 bytes, every
   later one survived. Deterministic byte, because every timer involved is.

Two of the "established" observations needed correcting. `tcp state 0` proved
nothing — `http_get` calls `tcp_close` before the caller prints, so state 0 is
every outcome; the wire shows no RST and a FIN that arrived too early to be in
order, and the connection in fact ended by the *guest* giving up. And 87234 was
never a threshold anything crossed: loss began at ~46 KB; 87234 is merely where
recovery stood when the timers crossed (the last 1460 of it arrived during
`tcp_close`). The warm-up fetch worked not by warming anything in the guest but
by shifting the next handshake off slirp's tick.

**The fix is a ring that can honour the advertised window.** ACKs leave this
stack only after the acknowledged frame is off the ring, so peer-in-flight ≤
window also bounds ring occupancy — that is the invariant, stated at
`TCP_WIN_CAP` in `net/tcp.kr`. Two ways to satisfy it were both built and
measured lossless against this repro: capping the window at the old ring
(16384 = 12 MSS frames vs 16 descriptors) and growing the ring to fit the full
window (65535 = 45 MSS frames vs 64 descriptors, 19 spare). The ring growth
shipped, because the window is also the bandwidth-delay product a
real-internet fetch gets and 16 KB would cap a 60 ms RTT at ~270 KB/s; 48 more
descriptors cost 96 KiB of rx buffer. Either way the capture shows all 100797
bytes in exactly 70 frames, zero retransmissions, ~2 ms of data phase — cold,
first connection, every time. `test.sh`'s stress section now runs the 100 KB
fetch first and cold, as the regression row for this defect; the warm-up line
it used to need is deleted, per the contract the old version of this section
stated. The ring-wrap row grew 20 → 80 exchanges in the same change, so it
still overruns one lap of the larger ring instead of silently testing nothing.
