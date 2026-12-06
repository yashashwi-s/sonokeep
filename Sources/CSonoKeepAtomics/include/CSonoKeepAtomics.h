#ifndef CSONOKEEP_ATOMICS_H
#define CSONOKEEP_ATOMICS_H

#include <stdbool.h>
#include <stdint.h>

typedef struct {
    uint8_t storage;
} SKAtomicBool;

typedef struct {
    uint32_t storage;
} SKAtomicUInt32;

typedef struct {
    uint64_t storage;
} SKAtomicUInt64;

static inline void sk_atomic_bool_init(SKAtomicBool *atom, bool initial) {
    __atomic_store_n(&atom->storage, initial ? 1 : 0, __ATOMIC_RELAXED);
}

static inline bool sk_atomic_bool_load_relaxed(const SKAtomicBool *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_RELAXED) != 0;
}

static inline bool sk_atomic_bool_load_acquire(const SKAtomicBool *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_ACQUIRE) != 0;
}

static inline void sk_atomic_bool_store_relaxed(SKAtomicBool *atom, bool value) {
    __atomic_store_n(&atom->storage, value ? 1 : 0, __ATOMIC_RELAXED);
}

static inline void sk_atomic_bool_store_release(SKAtomicBool *atom, bool value) {
    __atomic_store_n(&atom->storage, value ? 1 : 0, __ATOMIC_RELEASE);
}

static inline bool sk_atomic_bool_exchange_acq_rel(SKAtomicBool *atom, bool value) {
    return __atomic_exchange_n(&atom->storage, value ? 1 : 0, __ATOMIC_ACQ_REL) != 0;
}

static inline void sk_atomic_u32_init(SKAtomicUInt32 *atom, uint32_t initial) {
    __atomic_store_n(&atom->storage, initial, __ATOMIC_RELAXED);
}

static inline uint32_t sk_atomic_u32_load_relaxed(const SKAtomicUInt32 *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_RELAXED);
}

static inline uint32_t sk_atomic_u32_load_acquire(const SKAtomicUInt32 *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_ACQUIRE);
}

static inline void sk_atomic_u32_store_relaxed(SKAtomicUInt32 *atom, uint32_t value) {
    __atomic_store_n(&atom->storage, value, __ATOMIC_RELAXED);
}

static inline void sk_atomic_u32_store_release(SKAtomicUInt32 *atom, uint32_t value) {
    __atomic_store_n(&atom->storage, value, __ATOMIC_RELEASE);
}

static inline void sk_atomic_u64_init(SKAtomicUInt64 *atom, uint64_t initial) {
    __atomic_store_n(&atom->storage, initial, __ATOMIC_RELAXED);
}

static inline uint64_t sk_atomic_u64_load_relaxed(const SKAtomicUInt64 *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_RELAXED);
}

static inline uint64_t sk_atomic_u64_load_acquire(const SKAtomicUInt64 *atom) {
    return __atomic_load_n(&atom->storage, __ATOMIC_ACQUIRE);
}

static inline void sk_atomic_u64_store_relaxed(SKAtomicUInt64 *atom, uint64_t value) {
    __atomic_store_n(&atom->storage, value, __ATOMIC_RELAXED);
}

static inline void sk_atomic_u64_store_release(SKAtomicUInt64 *atom, uint64_t value) {
    __atomic_store_n(&atom->storage, value, __ATOMIC_RELEASE);
}

#endif /* CSONOKEEP_ATOMICS_H */
