#include <assert.h>
#include <stdint.h>
#include <stdio.h>

uint8_t __lt_invariant_1 = 77;
extern int64_t lt_collision(uint8_t *, uint8_t *, int64_t);

int main(int argc, char **argv)
{
    const int expected = argc > 1 ? 4 : __lt_invariant_1;
    uint8_t hay[] = {5, 7}, needle[] = {42};
    assert(lt_collision(hay, needle, 1) == expected);
    assert(lt_collision(NULL, NULL, -1) == expected);
    hay[1] = 42;
    assert(lt_collision(hay, needle, 1) == 1);
}
