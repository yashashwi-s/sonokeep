#include "CSonoKeepAtomics.h"

// Translation unit required by SwiftPM C targets; all atomic operations are static inline in the header.
int sk_sonokeep_atomics_version(void) {
    return 1;
}
