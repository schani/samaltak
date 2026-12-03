#define _GNU_SOURCE
#include <dlfcn.h>
#include <emmintrin.h>
#include <pthread.h>
#include <sched.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <sys/timerfd.h>
#include <time.h>

#if !defined(__linux__) || !defined(__x86_64__) || !defined(__GLIBC__) || !defined(__LP64__)
#error "The native Lowtalk ABI probe requires x86-64 glibc/Linux LP64"
#endif

typedef struct {
    uint8_t tag;
    union {
        uint64_t word;
        uint8_t bytes[9];
    };
    uint8_t tail;
} lt_abi_union;

typedef struct {
    uint8_t tag;
    pthread_mutex_t mutexes[2];
    struct timeval clock;
    lt_abi_union variants[2];
    __m128i vector;
    uint8_t tail;
} lt_abi_record;

#define LAYOUT(type) do { \
    printf("size\t%s\t%zu\n", #type, sizeof(type)); \
    printf("align\t%s\t%zu\n", #type, _Alignof(type)); \
} while (0)
#define FIELD(type, member) printf("offset\t%s\t%s\t%zu\n", #type, #member, offsetof(type, member))
#define MACRO(name) printf("macro\t%s\t%jd\n", #name, (intmax_t)(intptr_t)(name))

#ifdef LT_ABI_NATIVE
extern int lt_abi_cpu_count(const cpu_set_t *);
extern size_t lt_abi_cpu_set_size(void);
extern void *lt_abi_map_failed(void);
extern int32_t lt_abi_read_usec(struct timeval *);
extern void lt_abi_write_usec(struct timeval *, int32_t);
#endif

int main(void)
{
    LAYOUT(struct timespec);
    FIELD(struct timespec, tv_sec);
    FIELD(struct timespec, tv_nsec);
    LAYOUT(struct timeval);
    FIELD(struct timeval, tv_sec);
    FIELD(struct timeval, tv_usec);
    printf("storage\tstruct timeval\ttv_usec\t%zu\n", sizeof(((struct timeval *)0)->tv_usec));
    _Static_assert(__builtin_types_compatible_p(__typeof__(((struct timeval *)0)->tv_usec), int64_t),
                   "tv_usec is a signed 64-bit field");
    LAYOUT(struct itimerspec);
    FIELD(struct itimerspec, it_interval);
    FIELD(struct itimerspec, it_value);
    LAYOUT(pthread_t);
    LAYOUT(pthread_attr_t);
    LAYOUT(pthread_mutex_t);
    LAYOUT(pthread_mutexattr_t);
    LAYOUT(pthread_cond_t);
    LAYOUT(pthread_condattr_t);
    LAYOUT(cpu_set_t);
    LAYOUT(__m128i);
    LAYOUT(const struct timeval[3]);
    LAYOUT(void *);

    LAYOUT(lt_abi_union);
    FIELD(lt_abi_union, tag);
    FIELD(lt_abi_union, word);
    FIELD(lt_abi_union, bytes);
    FIELD(lt_abi_union, tail);
    LAYOUT(lt_abi_record);
    FIELD(lt_abi_record, tag);
    FIELD(lt_abi_record, mutexes);
    FIELD(lt_abi_record, clock);
    FIELD(lt_abi_record, variants);
    FIELD(lt_abi_record, vector);
    FIELD(lt_abi_record, tail);

    MACRO(PROT_READ);
    MACRO(PROT_WRITE);
    MACRO(PROT_EXEC);
    MACRO(MAP_PRIVATE);
    MACRO(MAP_ANON);
    MACRO(MAP_FIXED);
    MACRO(MAP_NORESERVE);
    MACRO(MAP_FAILED);
    MACRO(MADV_DONTNEED);
    MACRO(CLOCK_MONOTONIC);
    MACRO(CLOCK_THREAD_CPUTIME_ID);
    MACRO(TFD_CLOEXEC);
    MACRO(SEEK_SET);
    MACRO(RTLD_NOW);
    MACRO(RTLD_LOCAL);
    MACRO(memory_order_relaxed);

    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(0, &set);
    CPU_SET(67, &set);
    CPU_SET(CPU_SETSIZE - 1, &set);
    if (CPU_COUNT(&set) != 3 || __sched_cpucount(sizeof(set), &set) != 3)
        return 1;
#ifdef LT_ABI_NATIVE
    if (lt_abi_cpu_count(&set) != CPU_COUNT(&set) ||
        lt_abi_cpu_set_size() != sizeof(set) || lt_abi_map_failed() != MAP_FAILED)
        return 2;
    struct timeval tv = {.tv_sec = 123, .tv_usec = 0x1234567800000000L};
    lt_abi_write_usec(&tv, -37);
    if (tv.tv_sec != 123 || tv.tv_usec != -37 || lt_abi_read_usec(&tv) != -37)
        return 3;
#endif
    return 0;
}
