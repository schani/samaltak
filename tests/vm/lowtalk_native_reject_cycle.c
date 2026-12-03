#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

extern int64_t lt_reject(uint8_t *, uint8_t *, int64_t);
static uint8_t *protect_base;
static size_t page;
static int calls, mode;

int lt_reject_clobber(uint8_t *needle, int64_t p)
{
    ++calls;
    if (mode) {
        assert(p == 0);
        assert(mprotect(protect_base, page, PROT_NONE) == 0);
        return mode == 2;
    }
    if (p == 0) {
        needle[0] = 42;
        return 0;
    }
    assert(p == 2 && needle[0] == 42);
    return 1;
}

static uint8_t *guarded(void)
{
    uint8_t *p = mmap(NULL, page * 3, PROT_NONE, MAP_ANONYMOUS | MAP_PRIVATE, -1, 0);
    assert(p != MAP_FAILED);
    assert(mprotect(p + page, page, PROT_READ | PROT_WRITE) == 0);
    return p + page;
}

int main(void)
{
    page = (size_t)sysconf(_SC_PAGESIZE);
    assert(page >= 4096);
    uint8_t *hay_page = guarded(), *needle_page = guarded();
    for (int end = 0; end <= 1; ++end) {
        uint8_t *hay = hay_page + (end ? page - 3 : 0);
        uint8_t *needle = needle_page + (end ? page - 1 : 0);
        mode = 0;
        calls = 0;
        assert(lt_reject(NULL, NULL, -1) == -1 && calls == 0);
        for (int alias = 0; alias <= 1; ++alias) {
            hay[0] = 10;
            hay[1] = 10; /* A stale needle would call again at p == 1. */
            hay[2] = 42;
            needle[0] = 10;
            calls = 0;
            assert(lt_reject(hay, alias ? hay : needle, 2) == 2 && calls == 2);
        }
        for (mode = 1; mode <= 2; ++mode) {
            calls = 0;
            hay[0] = needle[0] = 10;
            protect_base = needle_page;
            assert(lt_reject(hay, needle, 0) == (mode == 1 ? -1 : 0) && calls == 1);
            assert(mprotect(needle_page, page, PROT_READ | PROT_WRITE) == 0);
        }
    }
    assert(munmap(hay_page - page, 3 * page) == 0);
    assert(munmap(needle_page - page, 3 * page) == 0);
    puts("reject-cycle: clobber, alias, zero trip, post-clobber exit at both guard edges");
}
