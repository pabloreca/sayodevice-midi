# Entry stubs: each replaces one 4-byte vendor instruction with a jump here,
# does its work and jumps back. Vendor addresses (v_*) and BC_REPLAY come from build.py.

.macro SAVE
    addi sp, sp, -64
    sw ra, 0(sp)
    sw a0, 4(sp)
    sw a1, 8(sp)
    sw a2, 12(sp)
    sw a3, 16(sp)
    sw a4, 20(sp)
    sw a5, 24(sp)
    sw a6, 28(sp)
    sw a7, 32(sp)
    sw t0, 36(sp)
    sw t1, 40(sp)
    sw t2, 44(sp)
    sw t3, 48(sp)
    sw t4, 52(sp)
    sw t5, 56(sp)
    sw t6, 60(sp)
.endm
.macro RESTORE
    lw ra, 0(sp)
    lw a0, 4(sp)
    lw a1, 8(sp)
    lw a2, 12(sp)
    lw a3, 16(sp)
    lw a4, 20(sp)
    lw a5, 24(sp)
    lw a6, 28(sp)
    lw a7, 32(sp)
    lw t0, 36(sp)
    lw t1, 40(sp)
    lw t2, 44(sp)
    lw t3, 48(sp)
    lw t4, 52(sp)
    lw t5, 56(sp)
    lw t6, 60(sp)
    addi sp, sp, 64
.endm

    .section .text.hooks, "ax"
    .option norelax

# vendor broadcast(type a0, data a1, len a2), first instruction replaced
    .globl hook_bc
hook_bc:
    SAVE
    call on_bc
    RESTORE
    BC_REPLAY
    j v_bc_resume

# USB interrupt, IN token dispatch: a4 = token | endpoint
    .globl hook_in
hook_in:
    li a3, 0x24
    beq a4, a3, 1f
    li a3, 0x22
    j v_in_resume
1:  SAVE
    call on_in4
    RESTORE
    j v_irq_ack

# USB bus reset: a5 = 0x40008000
    .globl hook_rst
hook_rst:
    sb zero, 0x2e(a5)
    SAVE
    call on_rst
    RESTORE
    j v_rst_resume

# USB init: a5 = 0x40008000, a4 = 0x10
    .globl hook_init
hook_init:
    sb a4, 0x2e(a5)
    SAVE
    call on_init
    RESTORE
    j v_init_resume

# GET_DESCRIPTOR(configuration): must leave the descriptor pointer in a5
    .globl hook_cfg
hook_cfg:
    SAVE
    call build_cfg
    sw a0, 24(sp)
    RESTORE
    j v_cfg_resume

# vendor command dispatcher, "no such command" path: s0 = reply, a0 = request (for cmd > 0x27)
    .globl hook_cmd
hook_cmd:
    lbu t0, 2(s0)
    li t1, 0x7e
    beq t0, t1, 1f
    li a5, -0x3fc
    j v_cmd_nosuch
1:  mv a1, s0
    call midi_cmd
    li a0, 0
    j v_cmd_done
