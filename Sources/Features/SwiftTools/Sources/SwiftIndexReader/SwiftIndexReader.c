#include "SwiftIndexReader.h"
#include <dlfcn.h>
#include <stdlib.h>
#include <string.h>

// The indexstore.h ABI from the Swift toolchain (not an SDK header on macOS).
// Resolve only read operations so other swift-tools commands don't require the library.
typedef struct { const char *data; size_t length; } StringRef;
typedef bool (*UnitVisitor)(void *, StringRef);
typedef bool (*Visitor)(void *, void *);
#define INDEX_API(X) \
    X(void *, store_create, (const char *, void **)) \
    X(void, store_dispose, (void *)) \
    X(bool, store_units_apply_f, (void *, unsigned, void *, UnitVisitor)) \
    X(void *, unit_reader_create, (void *, const char *, void **)) \
    X(void, unit_reader_dispose, (void *)) \
    X(void, unit_reader_get_modification_time, (void *, int64_t *, int64_t *)) \
    X(bool, unit_reader_dependencies_apply_f, (void *, void *, Visitor)) \
    X(unsigned, unit_dependency_get_kind, (void *)) \
    X(bool, unit_dependency_is_system, (void *)) \
    X(StringRef, unit_dependency_get_filepath, (void *)) \
    X(StringRef, unit_dependency_get_name, (void *)) \
    X(void *, record_reader_create, (void *, const char *, void **)) \
    X(void, record_reader_dispose, (void *)) \
    X(bool, record_reader_occurrences_apply_f, (void *, void *, Visitor)) \
    X(void *, occurrence_get_symbol, (void *)) \
    X(uint64_t, occurrence_get_roles, (void *)) \
    X(void, occurrence_get_line_col, (void *, unsigned *, unsigned *)) \
    X(StringRef, symbol_get_usr, (void *)) \
    X(StringRef, symbol_get_name, (void *))

struct ZenIndex {
    void *library, *store;
#define DECLARE(result, name, args) result (*name) args;
    INDEX_API(DECLARE)
#undef DECLARE
};

ZenIndex *zen_index_open(const char *library, const char *store) {
    ZenIndex *i = calloc(1, sizeof(*i));
    if (!i) return NULL;
    if (!(i->library = dlopen(library, RTLD_LOCAL | RTLD_NOW))) goto fail;
#define LOAD(result, name, args) if (!(i->name = dlsym(i->library, "indexstore_" #name))) goto fail;
    INDEX_API(LOAD)
#undef LOAD
    if ((i->store = i->store_create(store, NULL))) return i;
fail:
    zen_index_close(i);
    return NULL;
}

void zen_index_close(ZenIndex *i) {
    if (i->store) i->store_dispose(i->store);
    if (i->library) dlclose(i->library);
    free(i);
}

typedef struct {
    ZenIndex *i;
    void (^visit)(const char *, const char *, double);
    double unitTime;
} RecordScan;

static bool dependency(void *ctx, void *dep) {
    RecordScan *s = ctx;
    if (s->i->unit_dependency_get_kind(dep) != 2 || s->i->unit_dependency_is_system(dep)) return true;
    StringRef path = s->i->unit_dependency_get_filepath(dep);
    if (path.length < 6 || memcmp(path.data + path.length - 6, ".swift", 6)) return true;
    StringRef record = s->i->unit_dependency_get_name(dep);
    char *file = strndup(path.data, path.length), *name = strndup(record.data, record.length);
    if (file && name) s->visit(file, name, s->unitTime);
    bool ok = file && name;
    free(file); free(name);
    return ok;
}

static bool unit(void *ctx, StringRef unitName) {
    RecordScan *s = ctx;
    char *name = strndup(unitName.data, unitName.length);
    if (!name) return false;
    void *reader = s->i->unit_reader_create(s->i->store, name, NULL);
    free(name);
    if (!reader) return false;
    int64_t seconds, nanos;
    s->i->unit_reader_get_modification_time(reader, &seconds, &nanos);
    s->unitTime = seconds + nanos / 1e9;
    bool ok = s->i->unit_reader_dependencies_apply_f(reader, ctx, dependency);
    s->i->unit_reader_dispose(reader);
    return ok;
}

bool zen_index_records(ZenIndex *i, void (^visit)(const char *, const char *, double)) {
    RecordScan scan = {i, visit, 0};
    return i->store_units_apply_f(i->store, 0, &scan, unit);
}

typedef struct {
    ZenIndex *i;
    const char *usr;
    uint64_t roles;
    unsigned line;
    void (^visit)(const char *, const char *, unsigned, unsigned);
} OccurrenceScan;

static bool occurrence(void *ctx, void *occ) {
    OccurrenceScan *s = ctx;
    uint64_t roles = s->i->occurrence_get_roles(occ);
    if (!(roles & s->roles) || (roles & (1 << 8))) return true; // skip implicit accessors, etc.
    unsigned line, col;
    s->i->occurrence_get_line_col(occ, &line, &col);
    if (s->line && line != s->line) return true;
    void *symbol = s->i->occurrence_get_symbol(occ);
    StringRef usr = s->i->symbol_get_usr(symbol);
    if (!usr.length || (s->usr && (strlen(s->usr) != usr.length || memcmp(s->usr, usr.data, usr.length)))) return true;
    StringRef name = s->i->symbol_get_name(symbol);
    char *id = strndup(usr.data, usr.length), *label = strndup(name.data, name.length);
    if (id && label) s->visit(id, label, line, col);
    bool ok = id && label;
    free(id); free(label);
    return ok;
}

bool zen_index_occurrences(ZenIndex *i, const char *record, unsigned line, const char *usr,
                           uint64_t roles, void (^visit)(const char *, const char *, unsigned, unsigned)) {
    void *reader = i->record_reader_create(i->store, record, NULL);
    if (!reader) return false;
    OccurrenceScan scan = {i, usr, roles, line, visit};
    bool ok = i->record_reader_occurrences_apply_f(reader, &scan, occurrence);
    i->record_reader_dispose(reader);
    return ok;
}
