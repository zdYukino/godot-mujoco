/* Test-only glibc LD_AUDIT observer. Never linked into the addon.
 * Godot's deep-bound extension loading defeats ordinary LD_PRELOAD wrappers.
 */
#define _GNU_SOURCE
#include <link.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

typedef void *(*compile_fn)(void *, const void *);
static compile_fn native_compile;

__attribute__((constructor)) static void probe_loaded(void) {
    fprintf(stderr, "GMJ_NATIVE_COMPILE_PROBE pid=%ld event=loaded\n", (long)getpid());
    fflush(stderr);
}

static void *observe_compile(void *spec, const void *vfs) {
    fprintf(stderr, "GMJ_NATIVE_COMPILE_PROBE pid=%ld event=mj_compile\n", (long)getpid());
    fflush(stderr);
    return native_compile(spec, vfs);
}

unsigned int la_version(unsigned int version) {
    (void)version;
    return LAV_CURRENT;
}

unsigned int la_objopen(struct link_map *map, Lmid_t lmid, uintptr_t *cookie) {
    (void)map;
    (void)lmid;
    (void)cookie;
    return LA_FLG_BINDTO | LA_FLG_BINDFROM;
}

uintptr_t la_symbind64(Elf64_Sym *sym, unsigned int ndx,
                       uintptr_t *refcook, uintptr_t *defcook,
                       unsigned int *flags, const char *name) {
    (void)ndx;
    (void)refcook;
    (void)defcook;
    (void)flags;
    if (strcmp(name, "mj_compile") != 0) return sym->st_value;
    native_compile = (compile_fn)sym->st_value;
    fprintf(stderr, "GMJ_NATIVE_COMPILE_PROBE pid=%ld event=bound\n", (long)getpid());
    fflush(stderr);
    return (uintptr_t)&observe_compile;
}
