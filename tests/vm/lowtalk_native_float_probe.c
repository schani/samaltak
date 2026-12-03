#include <assert.h>
#include <math.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdint.h>

extern double fp_arithmetic(float, double, float *);
extern float fp_constant(void);
extern float fp_wide_cast(void);
extern float fp_wide_implicit(void);
extern float fp_wide_global(void);
extern double fp_negate(double);
extern float fp_float_negate(float);
extern int64_t fp_compare(float, double);
extern double fp_uint_to_double(uint64_t);
extern float fp_uint_to_float(uint64_t);
extern uint64_t fp_double_to_uint(double);
extern uint64_t fp_float_to_uint(float);
extern int64_t fp_signed(int32_t, double);
extern float fp_indirect(float (*)(double, int, float), float, double);

#define FIXED_TYPES \
    double a, int64_t i, float b, int64_t j, double c, int64_t k, \
    float d, int64_t l, double e, int64_t m, float f, int64_t n, \
    double g, float h, int64_t o, float s, double t, int64_t p

extern double fp_mixed(FIXED_TYPES);

float lowtalk_float_probe_fixed(FIXED_TYPES) {
    assert(a == .5 && b == 1.5f && c == 2.5 && d == 3.5f && e == 4.5);
    assert(f == 5.5f && g == 6.5 && h == 7.5f && s == 8.5f && t == 9.5);
    assert(i == -11 && j == 12 && k == -13 && l == 14);
    assert(m == -15 && n == 16 && o == -17 && p == 18);
    return -0.125f;
}

double lowtalk_float_probe_variable(float h, int marker, ...) {
    va_list ap;
    assert(h == 7.5f && marker == 19);
    va_start(ap, marker);
    for (int i = 0; i < 7; i++) {
        assert(va_arg(ap, double) == (i == 0 ? -.5 : i + .5));
        assert(va_arg(ap, long long) == (i % 2 == 0 ? -11-i : 11+i));
    }
    assert(va_arg(ap, double) == 8.5);
    assert(va_arg(ap, double) == 9.5);
    assert(va_arg(ap, long long) == 18);
    va_end(ap);
    return 1.75;
}

static float indirect(double x, int n, float y) {
    assert(x == .75 && n == -9 && y == 16777216.0f);
    return -21.25f;
}

static int compare_reference(float x, double y) {
    return (x == y) | ((x != y) << 1) | ((x < y) << 2) |
           ((x <= y) << 3) | ((x > y) << 4) | ((x >= y) << 5) |
           ((x == x) << 6) | ((x != x) << 7) | (((bool)y) << 8);
}

int main(void) {
    float cells[] = {0, 0, 19};
    float tmp = (float)(1.25 + 2.1);
    assert(fp_arithmetic(1.25f, 2.1, cells) == (double)(-tmp * tmp) + ((double)(tmp / 2) - 2.1));
    assert(cells[0] == -tmp && cells[1] == -tmp * tmp && cells[2] == 19);
    assert(fp_constant() == 16777216.0f);
    assert(fp_wide_cast() == 0x1.000002p63f);
    assert(fp_wide_implicit() == 0x1.000002p63f);
    assert(fp_wide_global() == 0x1.000002p63f);
    assert(signbit(fp_negate(0.0)) && !signbit(fp_negate(-0.0)));
    assert(signbit(fp_float_negate(0.0f)) && !signbit(fp_float_negate(-0.0f)));

    const float sides[] = {-INFINITY, -1.25f, -0.0f, 0.0f, 1.25f, INFINITY, NAN};
    for (unsigned i = 0; i < sizeof(sides) / sizeof(*sides); i++)
        for (unsigned j = 0; j < sizeof(sides) / sizeof(*sides); j++)
            assert(fp_compare(sides[i], sides[j]) == compare_reference(sides[i], sides[j]));

    const uint64_t ints[] = {0, 17, UINT64_C(1) << 63, (UINT64_C(1) << 63) + 1025,
                            (UINT64_C(1) << 63) + (UINT64_C(1) << 39) + 1, UINT64_MAX};
    for (unsigned i = 0; i < sizeof(ints) / sizeof(*ints); i++) {
        assert(fp_uint_to_double(ints[i]) == (double)ints[i]);
        assert(fp_uint_to_float(ints[i]) == (float)ints[i]);
    }
    const double doubles[] = {-0.5, 17.75, 0x1.fffffffffffffp62, 0x1p63, 0x1.0000000000001p63,
                              0x1.fffffffffffffp63};
    for (unsigned i = 0; i < sizeof(doubles) / sizeof(*doubles); i++)
        assert(fp_double_to_uint(doubles[i]) == (uint64_t)doubles[i]);
    const float floats[] = {-0.5f, 17.75f, 0x1.fffffep62f, 0x1p63f, 0x1.000002p63f, 0x1.fffffep63f};
    for (unsigned i = 0; i < sizeof(floats) / sizeof(*floats); i++)
        assert(fp_float_to_uint(floats[i]) == (uint64_t)floats[i]);
    assert(fp_signed(-100, 2.2) == -97);

    assert(fp_indirect(indirect, .75f, 16777217.0) == -21.25f);
    assert(fp_mixed(.5, -11, 1.5f, 12, 2.5, -13, 3.5f, 14, 4.5, -15,
                    5.5f, 16, 6.5, 7.5f, -17, 8.5f, 9.5, 18) == 1.625);
    return 0;
}
