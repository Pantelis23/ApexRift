# The curated root set

Every certificate here is compiled into the image by `tools/mkroots.py`, which
writes `crypto/ca_roots.kr`. **There is no automatic import from a system trust
store and there must not be one**: the point of this directory is that each root
is here because somebody named a reason, and a script that pulled in whatever
the build machine happened to trust would destroy exactly that property.

## Why not the Mozilla bundle

Shipping the ~140-root NSS set would mean this machine believes a certificate
issued by any of ~140 organisations. For a system whose premise is not trusting
things by default, that is the wrong default — and it is a decision that gets
made once and then never revisited. Two roots can be read, checked and argued
about; a hundred and forty cannot.

The cost is accepted and is real: an HTTPS site whose chain ends somewhere else
will not validate until its root is added here. A pin still works for any host,
and pins win over the chain wherever both exist.

## What is here, and why

| file | why |
|---|---|
| `isrg-root-x1.pem` | Let's Encrypt's RSA root. Most of the public web that this project would fetch chains to it, and it is the anchor the `kernrift.org` path terminates at — ISRG Root X2 is cross-signed by X1, so a chain ending at either reaches this one. RSA-2048, expires 2035-06-04. |
| `isrg-root-x2.pem` | Let's Encrypt's ECDSA root, P-384. `kernrift.org` chains through it (leaf → YE1 → ISRG Root YE → X2), and shipping it means a server that sends the SHORTER chain — ending at X2 rather than continuing to X1 — still validates. P-384, expires 2040-09-17. |

## Fingerprints

Checked against the values ISRG publishes, not merely against the copy on the
build machine. Re-check with:

    openssl x509 -in roots/isrg-root-x1.pem -noout -fingerprint -sha256

    ISRG Root X1  96:BC:EC:06:26:49:76:F3:74:60:77:9A:CF:28:C5:A7:
                  CF:E8:A3:C0:AA:E1:1A:8F:FC:EE:05:C0:BD:DF:08:C6
    ISRG Root X2  69:72:9B:8E:15:A8:6E:FC:17:7A:57:AF:B7:17:1D:FC:
                  64:AD:D2:8C:2F:CA:8C:F1:50:7E:34:45:3C:CB:14:70

## Expiry is a real date, not a formality

X1 expires **2035-06-04** and X2 **2040-09-17**. Certificate expiry is enforced
here, so on those dates these stop working and the image needs new roots. That
is a property of the trust anchor and not a bug to be worked around by
disabling the check.

## Adding one

Drop the PEM here, regenerate, and say why in the table above:

    tools/mkroots.py crypto/ca_roots.kr roots/*.pem

The ArFS file `ca` is still read and is **additive** — built-in roots cannot be
removed by writing the filesystem, and an operator can add their own without
reflashing.
