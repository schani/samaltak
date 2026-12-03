#define _GNU_SOURCE
#include <sched.h>
#include <stdint.h>
#include <stdarg.h>
#include <assert.h>

extern int64_t cv_smash(int64_t);

double cv_mixed_impl(int64_t a, ...) {
    va_list ap;
    va_start(ap, a);
    int64_t b = va_arg(ap, int64_t);
    int64_t c = va_arg(ap, int64_t);
    int64_t d = va_arg(ap, int64_t);
    int64_t e = va_arg(ap, int64_t);
    int64_t f = va_arg(ap, int64_t);
    int64_t g = va_arg(ap, int64_t);
    double x = va_arg(ap, double);
    va_end(ap);
    assert(a == b + 1 && b == d + 2 && c == d + 2 && d == f + 2);
    assert(e == 3 * (f + 1) + 3 && g == f + 14 && x == (double) f + 0.25);
    return a + 2*b + 3*c + 4*d + 5*e + 6*f + 7*g + 8*x;
}

static int64_t callback(int64_t x, int64_t y, int64_t z) {
    return cv_smash(x + 2*y + 3*z);
}

extern uint64_t cv_hot_abi(int64_t (*)(int64_t, int64_t, int64_t), uint64_t, int64_t,
                           const cpu_set_t *, uint64_t, uint64_t, uint64_t);

static uint64_t ref_hot_abi(uint64_t seed, int64_t steps, uint64_t bias, uint64_t stride, uint64_t extra) {
    uint64_t x = seed, y = x + 13, z = x + 27, u = x + 38, v = x + 51, w = x + 89;
    for (int64_t i = 0; i < steps; ++i) {
        if ((i & 31) == 9) {
            int64_t f = i - 5;
            x ^= (uint64_t)cv_smash(callback(i, cv_smash(i - 4), i - 2) + 2*(i + 1)
                                    + 3*(i - 1) + 4*(i - 2));
            if (i + 2*(i - 1) + 3*(i - 1) + 4*(i - 3) +
                5*cv_smash(f + 1) + 6*f + 7*(f + 14) + 8*(f + .25) > 2.0*steps)
                y ^= 987;
            z ^= 3;
        }
        x = (x + y + bias) ^ w;
        y = (y + z + stride) ^ x;
        z = (z + u + extra) ^ y;
        u = (u + v + bias) ^ z;
        v = (v + w + stride) ^ u;
        w = (w + x + extra) ^ v;
    }
    return x ^ y ^ z ^ u ^ v ^ w;
}

extern uint64_t cv_short(uint64_t, uint64_t, uint64_t, uint64_t, uint64_t, uint64_t);

static uint64_t ref_short(uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    uint64_t scratch = (uint64_t)cv_smash((int64_t)a);
    return a + b + c + d + e + f + (a ^ c) + (b ^ d) + (e ^ f) + a*b + c*d + e*f + (scratch ^ (scratch << 3));
}

int main(void) {
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(1, &set);
    CPU_SET(5, &set);
    CPU_SET(25, &set);
    for (int64_t n = -300; n <= 300; ++n) {
        assert(cv_hot_abi(callback, n, n + 301, &set, 23 + n, 91 - n, 8*n) ==
               ref_hot_abi(n, n + 301, 23 + n, 91 - n, 8*n));
        assert(cv_short(n, n+1, n+2, n+3, n+4, n+5) ==
               ref_short(n, n+1, n+2, n+3, n+4, n+5));
    }
}
