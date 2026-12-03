.text
.globl lowtalk_abi_guarded_nested
.type lowtalk_abi_guarded_nested, @function
lowtalk_abi_guarded_nested:
    pushq %rbx
    pushq %rbp
    pushq %r12
    pushq %r13
    pushq %r14
    pushq %r15
    subq $8, %rsp

    .macro sentinel register, value
    movabsq $\value, \register
    .endm
    sentinel %rbx, 0x1968102132435465
    sentinel %rbp, 0x2a79213243546576
    sentinel %r12, 0x3b89324354657687
    sentinel %r13, 0x4c99435465768798
    sentinel %r14, 0x5daa5465768798a9
    sentinel %r15, 0x6ebb65768798a9ba

    # Match LowtalkNativeABIProbe>>guardedNested, including two stack arguments.
    pushq $-83
    pushq $71
    movq $19, %rdi
    movq $-23, %rsi
    movq $31, %rdx
    movq $-43, %rcx
    movq $53, %r8
    movq $-61, %r9
    call abi_nested
    addq $24, %rsp

    .macro check register, value
    movabsq $\value, %r10
    cmpq %r10, \register
    jne .Lcorrupt
    .endm
    check %rbx, 0x1968102132435465
    check %rbp, 0x2a79213243546576
    check %r12, 0x3b89324354657687
    check %r13, 0x4c99435465768798
    check %r14, 0x5daa5465768798a9
    check %r15, 0x6ebb65768798a9ba
    jmp .Lrestore
.Lcorrupt:
    movq $-70001, %rax
.Lrestore:
    popq %r15
    popq %r14
    popq %r13
    popq %r12
    popq %rbp
    popq %rbx
    ret
.size lowtalk_abi_guarded_nested, .-lowtalk_abi_guarded_nested

.globl lowtalk_abi_aligned
.type lowtalk_abi_aligned, @function
lowtalk_abi_aligned:
    leaq 8(%rsp), %r11
    testq $15, %r11
    jnz .Lunaligned
    # %al bounds the number of vector arguments to a variadic call.
    cmpb $8, %al
    ja .Lbad_varargs
    movq %rdi, %rax
    # A call may overwrite every volatile register.
    movq $-100, %rcx
    movq $-200, %rdx
    movq $-300, %rsi
    movq $-400, %rdi
    movq $-500, %r8
    movq $-600, %r9
    movq $-700, %r10
    movq $-800, %r11
    ret
.Lunaligned:
    movq $-70002, %rax
    ret
.Lbad_varargs:
    movq $-70003, %rax
    ret
.size lowtalk_abi_aligned, .-lowtalk_abi_aligned

.globl lowtalk_abi_invoke
.type lowtalk_abi_invoke, @function
lowtalk_abi_invoke:
    movq %rdi, %rax
    movq %rsi, %rdi
    jmp *%rax
.size lowtalk_abi_invoke, .-lowtalk_abi_invoke

.section .note.GNU-stack,"",@progbits
