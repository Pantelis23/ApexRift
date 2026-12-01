# SPDX-License-Identifier: GPL-3.0-only
# x86_64 kexec trampoline. Assembled here so the BYTES come from an assembler
# rather than from arithmetic in a comment.
#
# Entered in long mode with NO ARGUMENTS IN REGISTERS. Everything it needs is
# in the parameter block at PARAM: src, dst, len, entry, in that order, eight
# bytes each, written by the caller before the call.
#
# NOT a style choice -- MEASURED. This trampoline first took its arguments in
# the SysV registers (rdi, rsi, rdx, rcx), which is what a --emit=multiboot
# build passes; a --emit=uefi build passes the Microsoft x64 registers (rcx,
# rdx, r8, r9), so under UEFI the trampoline read the source POINTER as the
# entry address and jumped into the heap. `kexec abi` prints the mapping.
# Reading a memory block instead makes the calling convention irrelevant, and
# there is no second trampoline to keep in step.
#
# Lives at TRAMP, identity-mapped, outside [dst, dst+len).
.set TRAMP,      0x1600000
.set ENTRY_SLOT, TRAMP + 0x100
.set GDT_PTR,    TRAMP + 0x110
.set GDT,        TRAMP + 0x120

.set PARAM,      TRAMP + 0x140
.set STACK_TOP,  TRAMP + 0x800

.code64
.Lstart:
    cli
    # A STACK OF OUR OWN, BEFORE THE COPY TOUCHES ANYTHING.
    #
    # The copy does not use a stack -- rep movsb needs none -- but the push/push/
    # lretq that follow it do, and under UEFI the stack firmware gave us can sit
    # anywhere, INCLUDING inside [dst, dst+len). Under multiboot it cannot: that
    # build puts it at 0x3F0000, below the image. So the multiboot path worked
    # and the UEFI path reset the machine, which is exactly what was measured.
    movq $STACK_TOP, %rsp
    movq PARAM + 24, %r8            # entry, saved across the copy
    movl %r8d, ENTRY_SLOT           # and published where 32-bit code can read it
    movq PARAM + 0,  %rsi           # rsi = src
    movq PARAM + 8,  %rdi           # rdi = dst
    movq PARAM + 16, %rcx           # rcx = len
    cld
    rep movsb
    lgdt GDT_PTR
    pushq $0x08
    pushq $(TRAMP + compat32 - .Lstart)
    lretq

.code32
compat32:
    movl $0x10, %eax
    movl %eax, %ds
    movl %eax, %es
    movl %eax, %ss
    # CR4.PCIDE MUST GO FIRST. Clearing CR0.PG with CR4.PCIDE set is #GP --
    # architecturally, not as an erratum. Our own multiboot stub never enables
    # PCIDE so the multiboot path never met this; UEFI firmware may leave it on,
    # and a #GP here with no IDT of ours is a triple fault, which presents as the
    # machine resetting and the firmware booting again. Measured exactly that.
    movl %cr4, %eax
    andl $0xFFFDFFFF, %eax          # CR4.PCIDE = 0  (bit 17)
    movl %eax, %cr4
    movl %cr0, %eax
    andl $0x7FFFFFFF, %eax          # CR0.PG = 0
    movl %eax, %cr0
    movl $0xC0000080, %ecx
    rdmsr
    andl $0xFFFFFEFF, %eax          # EFER.LME = 0
    wrmsr
    movl %cr4, %eax
    andl $0xFFFFFFDF, %eax          # CR4.PAE = 0
    movl %eax, %cr4
    movl $0x2BADB002, %eax          # multiboot magic, as a loader would pass
    xorl %ebx, %ebx
    jmp *ENTRY_SLOT
