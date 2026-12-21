#ifndef STAMP_H
#define STAMP_H
// The version, git commit and build time baked into a build (`scripts/stamp.sh` writes them before it).
const char *stamp_version(void);
const char *stamp_commit(void);
const char *stamp_built(void);
#endif
