#pragma once
#include <stdbool.h>
#include <stdint.h>

// A read-only adapter for the active Swift toolchain's libIndexStore.
// Callback strings are valid only for the duration of the call.
typedef struct ZenIndex ZenIndex;
#pragma clang assume_nonnull begin
ZenIndex * _Nullable zen_index_open(const char *library, const char *store);
void zen_index_close(ZenIndex *index);
bool zen_index_records(ZenIndex *index, void (^visit)(const char *file, const char *record, double unitTime));
bool zen_index_occurrences(ZenIndex *index, const char *record, unsigned line, const char * _Nullable usr,
                           uint64_t roles, void (^visit)(const char *usr, const char *name, unsigned line, unsigned column));
#pragma clang assume_nonnull end
