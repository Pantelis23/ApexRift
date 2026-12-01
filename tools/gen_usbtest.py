#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Reference USB CDC-ACM descriptors, built from the specifications.

    gen_usbtest.py --ref     descriptor blobs
    gen_usbtest.py --ch9     the outcome of every request in a real enumeration

Emits rows that tests/usbtest.kr must reproduce byte for byte.

WRITTEN FROM THE SPECIFICATION, NOT FROM core/usb_desc.kr, and that is the whole
value of the file. A reference transcribed from the implementation it checks
proves only that a copy was made correctly. Every constant below is written out
with the document and section it comes from, so a disagreement is settled by
reading the spec rather than by deciding which of two files looks more
authoritative:

  * USB 2.0 s9.6.1 DEVICE, s9.6.2 DEVICE_QUALIFIER, s9.6.3 CONFIGURATION,
    s9.6.4 OTHER_SPEED_CONFIGURATION, s9.6.5 INTERFACE, s9.6.6 ENDPOINT,
    s9.6.7 STRING.
  * USB CDC 1.1 s5.2.3.1 Header, s5.2.3.2 Call Management,
    s5.2.3.3 Abstract Control Management, s5.2.3.8 Union.

The layouts are spelled as explicit little-endian struct formats rather than
byte lists, so a field that moves cannot silently keep the same total length.
"""
import struct
import sys

VID, PID, BCD_DEVICE = 0x1209, 0x0001, 0x0100
EP_NOTIFY, EP_IN, EP_OUT = 0x81, 0x82, 0x02
EP_EEM_IN, EP_EEM_OUT = 0x83, 0x03
BULK_MPS_HS, BULK_MPS_FS, NOTIFY_MPS = 512, 64, 16
NOTIFY_INTERVAL = 9
LANGID = 0x0409

DT_DEVICE, DT_CONFIG, DT_STRING = 1, 2, 3
DT_INTERFACE, DT_ENDPOINT, DT_QUALIFIER, DT_OTHER_SPEED = 4, 5, 6, 7
DT_CS_INTERFACE = 0x24


def device():
    # bLength, bDescriptorType, bcdUSB, bDeviceClass, bDeviceSubClass,
    # bDeviceProtocol, bMaxPacketSize0, idVendor, idProduct, bcdDevice,
    # iManufacturer, iProduct, iSerialNumber, bNumConfigurations
    return struct.pack("<BBHBBBBHHHBBBB", 18, DT_DEVICE, 0x0200,
                       0x02, 0x00, 0x00, 64, VID, PID, BCD_DEVICE, 1, 2, 3, 1)


def qualifier():
    # bLength, bDescriptorType, bcdUSB, bDeviceClass, bDeviceSubClass,
    # bDeviceProtocol, bMaxPacketSize0, bNumConfigurations, bReserved
    return struct.pack("<BBHBBBBBB", 10, DT_QUALIFIER, 0x0200,
                       0x02, 0x00, 0x00, 64, 1, 0)


def config(dtype, bulk_mps, eem=False):
    # INTERFACE 0: class 0x02 (CDC), subclass 0x02 (ACM), protocol 0x00.
    if0 = struct.pack("<BBBBBBBBB", 9, DT_INTERFACE, 0, 0, 1, 0x02, 0x02, 0x00, 0)
    # CDC 1.1 s5.2.3.1 Header: bcdCDC 1.10.
    hdr = struct.pack("<BBBH", 5, DT_CS_INTERFACE, 0x00, 0x0110)
    # s5.2.3.2 Call Management: bmCapabilities 0, bDataInterface 1.
    cm = struct.pack("<BBBBB", 5, DT_CS_INTERFACE, 0x01, 0x00, 1)
    # s5.2.3.3 ACM: bmCapabilities bit 1 = line coding + control line state.
    acm = struct.pack("<BBBB", 4, DT_CS_INTERFACE, 0x02, 0x02)
    # s5.2.3.8 Union: control interface 0, subordinate interface 1.
    union = struct.pack("<BBBBB", 5, DT_CS_INTERFACE, 0x06, 0, 1)
    # Interrupt IN. bmAttributes 0x03 = interrupt.
    epn = struct.pack("<BBBBHB", 7, DT_ENDPOINT, EP_NOTIFY, 0x03,
                      NOTIFY_MPS, NOTIFY_INTERVAL)
    # INTERFACE 1: class 0x0A (CDC Data), two bulk endpoints.
    if1 = struct.pack("<BBBBBBBBB", 9, DT_INTERFACE, 1, 0, 2, 0x0A, 0x00, 0x00, 0)
    # bInterval is 0 for bulk: USB 2.0 s9.6.6 says the field is ignored.
    epi = struct.pack("<BBBBHB", 7, DT_ENDPOINT, EP_IN, 0x02, bulk_mps, 0)
    epo = struct.pack("<BBBBHB", 7, DT_ENDPOINT, EP_OUT, 0x02, bulk_mps, 0)

    body = if0 + hdr + cm + acm + union + epn + if1 + epi + epo
    nif = 2
    if eem:
        # INTERFACE 2: CDC-EEM. One interface, two bulk endpoints, no control
        # protocol and no alternate settings -- see core/usb_desc.kr for why EEM
        # and not ECM.
        if2 = struct.pack("<BBBBBBBBB", 9, DT_INTERFACE, 2, 0, 2, 0x02, 0x0C, 0x07, 0)
        eei = struct.pack("<BBBBHB", 7, DT_ENDPOINT, EP_EEM_IN, 0x02, bulk_mps, 0)
        eeo = struct.pack("<BBBBHB", 7, DT_ENDPOINT, EP_EEM_OUT, 0x02, bulk_mps, 0)
        body = body + if2 + eei + eeo
        nif = 3
    total = 9 + len(body)
    # bmAttributes 0xC0: bit 7 reserved-and-set, bit 6 self-powered.
    # bMaxPower 0: a self-powered device draws nothing from the host.
    head = struct.pack("<BBHBBBBB", 9, dtype, total, nif, 1, 0, 0xC0, 0)
    return head + body


def string(idx):
    if idx == 0:
        return struct.pack("<BBH", 4, DT_STRING, LANGID)
    text = {1: "Pantelis Christou",
            2: "ApexRift CDC-ACM console",
            3: "000000000001"}[idx]
    enc = text.encode("utf-16-le")
    return struct.pack("<BB", 2 + len(enc), DT_STRING) + enc


def rows():
    cfg = config(DT_CONFIG, BULK_MPS_HS)
    osc = config(DT_OTHER_SPEED, BULK_MPS_FS)
    yield "device", device()
    yield "qualifier", qualifier()
    yield "config", cfg
    yield "otherspeed", osc
    for i in (0, 1, 2, 3):
        yield "string%d" % i, string(i)


# --- chapter 9: the enumeration a real host performs --------------------------
#
# THE STEP LIST IS SHARED WITH THE GUEST; THE ANSWERS ARE NOT. Both sides replay
# the same requests in the same order -- that is an input, and inputs have to
# match or the two are not testing the same thing. What each side computes from
# them is independent: the guest runs core/usb_ch9.kr, and the expectations below
# are written from USB 2.0 s9.4 and CDC 1.1 s6.2 the same way the descriptors
# were.
#
# The order is the order Linux actually uses, not a tidied version of it:
# usbcore's first GET_DESCRIPTOR asks for 8 bytes because it does not yet know
# how large the control endpoint is, SET_ADDRESS comes before the full device
# descriptor, and cdc-acm's SET_LINE_CODING / SET_CONTROL_LINE_STATE arrive only
# when a program opens the tty -- which is why DTR is 0 for most of this and 1 at
# the end.
#
# outcome codes match core/usb_ch9.kr: 0 stall, 1 data-in, 2 ack, 3 data-out.
STALL, DATA_IN, ACK, DATA_OUT = 0, 1, 2, 3
# stall reasons, likewise
S_NONE, S_UNINIT, S_BAD_REQUEST, S_BAD_DESC, S_NO_STRING, S_RECIPIENT = 0, 1, 2, 3, 4, 5
S_BAD_CLASS, S_VENDOR, S_BAD_CONFIG, S_BAD_IFACE, S_BAD_FEATURE, S_SHORT_DATA = 6, 7, 8, 9, 10, 11


def ch9_steps():
    """(label, bmRequestType, bRequest, wValue, wIndex, wLength, outcome, reason, data)"""
    dev, qual = device(), qualifier()
    cfg = config(DT_CONFIG, BULK_MPS_HS)
    osc = config(DT_OTHER_SPEED, BULK_MPS_FS)
    lc = struct.pack("<IBBB", 115200, 0, 0, 8)
    lc2 = struct.pack("<IBBB", 9600, 2, 1, 7)
    return [
        # usbcore asks for 8 bytes first: it wants bMaxPacketSize0 and nothing
        # else. A device that returns all 18 here overruns the host's buffer.
        ("dev8",      0x80, 6, 0x0100, 0, 8,   DATA_IN,  S_NONE, dev[:8]),
        ("setaddr",   0x00, 5, 5,      0, 0,   ACK,      S_NONE, b""),
        ("dev18",     0x80, 6, 0x0100, 0, 18,  DATA_IN,  S_NONE, dev),
        ("cfg9",      0x80, 6, 0x0200, 0, 9,   DATA_IN,  S_NONE, cfg[:9]),
        ("cfgfull",   0x80, 6, 0x0200, 0, 255, DATA_IN,  S_NONE, cfg),
        ("qual",      0x80, 6, 0x0600, 0, 10,  DATA_IN,  S_NONE, qual),
        ("osc",       0x80, 6, 0x0700, 0, 255, DATA_IN,  S_NONE, osc),
        # langid 0 is what usbcore probes with; it must get our one language
        # rather than a stall.
        ("str0",      0x80, 6, 0x0300, 0, 255, DATA_IN,  S_NONE, string(0)),
        ("str2",      0x80, 6, 0x0302, 0x409, 255, DATA_IN, S_NONE, string(2)),
        ("str9",      0x80, 6, 0x0309, 0x409, 255, STALL, S_NO_STRING, b""),
        ("setcfg",    0x00, 9, 1,      0, 0,   ACK,      S_NONE, b""),
        ("getcfg",    0x80, 8, 0,      0, 1,   DATA_IN,  S_NONE, b"\x01"),
        # Self-powered, matching bmAttributes 0xC0 in the configuration.
        ("statdev",   0x80, 0, 0,      0, 2,   DATA_IN,  S_NONE, b"\x01\x00"),
        ("statif",    0x81, 0, 0,      0, 2,   DATA_IN,  S_NONE, b"\x00\x00"),
        ("statep",    0x82, 0, 0,   0x82, 2,   DATA_IN,  S_NONE, b"\x00\x00"),
        ("getif",     0x81, 10, 0,     0, 1,   DATA_IN,  S_NONE, b"\x00"),
        ("setif0",    0x01, 11, 0,     0, 0,   ACK,      S_NONE, b""),
        ("setif3",    0x01, 11, 3,     0, 0,   STALL,    S_BAD_IFACE, b""),
        ("clrhalt",   0x02, 1, 0,   0x82, 0,   ACK,      S_NONE, b""),
        ("setwake",   0x00, 3, 1,      0, 0,   STALL,    S_BAD_FEATURE, b""),
        # cdc-acm, on open(). The line coding is echoed back verbatim.
        ("getlc",     0xA1, 0x21, 0,   0, 7,   DATA_IN,  S_NONE, lc),
        ("setlc",     0x21, 0x20, 0,   0, 7,   DATA_OUT, S_NONE, lc2),
        ("getlc2",    0xA1, 0x21, 0,   0, 7,   DATA_IN,  S_NONE, lc2),
        ("dtr",       0x21, 0x22, 3,   0, 0,   ACK,      S_NONE, b""),
        # Refusals that must each be refused for their own reason.
        ("setdesc",   0x00, 7, 0x0100, 0, 18,  STALL,    S_BAD_REQUEST, b""),
        ("baddesc",   0x80, 6, 0x0F00, 0, 255, STALL,    S_BAD_DESC, b""),
        ("vendor",    0xC0, 0x01, 0,   0, 8,   STALL,    S_VENDOR, b""),
        ("badcfg",    0x00, 9, 7,      0, 0,   STALL,    S_BAD_CONFIG, b""),
        ("descif",    0x81, 6, 0x0100, 0, 18,  STALL,    S_RECIPIENT, b""),
        ("lcdev",     0x20, 0x20, 0,   0, 7,   STALL,    S_RECIPIENT, b""),
        ("badclass",  0xA1, 0x99, 0,   0, 8,   STALL,    S_BAD_CLASS, b""),
    ]


def ch9_rows():
    # `-` RATHER THAN AN EMPTY FIELD when there is no data. test.sh reads these
    # rows with `read`, which strips trailing whitespace from the last field, so
    # a row ending in an empty hex string is compared against a guest line that
    # still has its trailing space and can never match. A placeholder costs one
    # character and removes a whole class of unfalsifiable row.
    for (label, bmrt, brq, wv, wi, wl, outcome, reason, data) in ch9_steps():
        yield "ch9 %s: %d %d %s" % (label, outcome, reason, data.hex() or "-")
        if label == "setaddr":
            # SET_ADDRESS TAKES EFFECT AFTER THE STATUS STAGE (USB 2.0 s9.4.6),
            # so the address is still 0 when the request returns and 5 only once
            # the status stage completes. A device that applies it immediately
            # stops answering on the old address before the host has finished
            # the transfer, and enumeration dies at the point where it looks
            # like a controller fault. Two numbers, before and after.
            yield "ch9 addrdefer: 0 5"
        if label == "dtr":
            # wValue 3 is DTR|RTS. DTR is the bit that tells the console a
            # program opened the tty; RTS is carried because the host sends it
            # and dropping it would be a silent loss.
            yield "ch9 dtrbit: 1 1"


def main(argv):
    # TWO SEPARATE FILES, not one with two prefixes. test.sh's rowset_check
    # strips a single prefix with sed and compares the resulting row sets; a
    # reference holding both `usb ` and `ch9 ` rows would leave the other
    # prefix's lines unstripped, and they would show up as rows the guest never
    # printed. Splitting keeps each check able to fail for its own reason.
    if "--ch9" in argv:
        for r in ch9_rows():
            print(r)
        return
    if "--ref" not in argv:
        sys.exit(__doc__)
    cfg = config(DT_CONFIG, BULK_MPS_HS)
    osc = config(DT_OTHER_SPEED, BULK_MPS_FS)
    # THE TWO CONFIGURATIONS MUST DIFFER IN EXACTLY THREE PLACES: the descriptor
    # type byte at offset 1, and the two bulk wMaxPacketSize words. Checked here
    # rather than asserted in prose, because "they only differ in the endpoint
    # sizes" is the kind of claim that stops being true the first time someone
    # adds a descriptor to one branch of an if.
    if len(cfg) != len(osc):
        sys.exit("reference: the two configurations have different lengths")
    #
    # The offsets are DERIVED, not typed in -- the first hand-written list here
    # was wrong by one and this check is what said so. Walking the block:
    #   config 9 | if0 9 | header 5 | callmgmt 5 | acm 4 | union 5 | epnotify 7
    # puts interface 1 at 9+9+5+5+4+5+7 = 44, its first endpoint at 44+9 = 53,
    # and wMaxPacketSize four bytes into each 7-byte endpoint descriptor.
    ep_in_off = 9 + 9 + 5 + 5 + 4 + 5 + 7 + 9
    ep_out_off = ep_in_off + 7
    expect = [1, ep_in_off + 4, ep_in_off + 5, ep_out_off + 4, ep_out_off + 5]
    diff = [i for i in range(len(cfg)) if cfg[i] != osc[i]]
    if diff != expect:
        sys.exit("reference: configurations differ at %r, expected %r -- the type "
                 "byte and the two bulk wMaxPacketSize words" % (diff, expect))
    # THE `usb ` PREFIX IS PART OF THE REFERENCE LINE, matching what the guest
    # prints and what tools/gen_tlsrectest.py does. test.sh's rowset_check strips
    # the prefix from BOTH files with the same sed, so a reference without it
    # yields an empty row set and the check passes vacuously.
    for name, blob in rows():
        print("usb %s: %s" % (name, blob.hex()))


if __name__ == "__main__":
    main(sys.argv)
