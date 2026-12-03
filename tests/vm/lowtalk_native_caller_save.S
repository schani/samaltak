.text
.globl cv_smash
.type cv_smash, @function
cv_smash:
    movq %rsp, %rax
    andq $15, %rax
    cmpq $8, %rax
    jne 1f
    leaq 3(%rdi,%rdi,2), %rax
    movabsq $0x12345678901234, %rdi
    movq $-121, %rsi
    movq $-231, %rdx
    movq $-351, %rcx
    movq $-791, %r8
    movq $-1211, %r9
    movq $-3111, %r10
    movq $-9911, %r11
    pxor %xmm0, %xmm0
    pxor %xmm1, %xmm1
    ret
1:
    ud2
.size cv_smash, .-cv_smash

.globl cv_four
.type cv_four, @function
cv_four:
    leaq (%rdi,%rsi,2), %rdi
    leaq (%rdx,%rdx,2), %rdx
    leaq (%rdi,%rcx,4), %rdi
    addq %rdx, %rdi
    jmp cv_smash
.size cv_four, .-cv_four

.globl cv_mixed
.type cv_mixed, @function
cv_mixed:
    cmpb $1, %al
    jne 1f
    jmp cv_mixed_impl
1:
    ud2
.size cv_mixed, .-cv_mixed

.globl __sched_cpucount
.type __sched_cpucount, @function
__sched_cpucount:
    cmpq $128, %rdi
    jne 1f
    cmpq $33554466, (%rsi)
    jne 1f
    xorl %edi, %edi
    jmp cv_smash
1:
    ud2
.size __sched_cpucount, .-__sched_cpucount

.section .note.GNU-stack,"",@progbits
