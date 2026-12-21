// `scripts/stamp.sh` writes stamp.gen.h beside this file before a build; it is not in git. A build without it
// (`swift test`, a plain `swift build`) says "dev" and "unknown".
#include "stamp.h"
#if __has_include("stamp.gen.h")
#include "stamp.gen.h"
#endif
#ifndef STAMP_VERSION
#define STAMP_VERSION "dev"
#endif
#ifndef STAMP_COMMIT
#define STAMP_COMMIT "unknown"
#endif
#ifndef STAMP_BUILT
#define STAMP_BUILT "unknown"
#endif
const char *stamp_version(void) { return STAMP_VERSION; }
const char *stamp_commit(void) { return STAMP_COMMIT; }
const char *stamp_built(void) { return STAMP_BUILT; }
