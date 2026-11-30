#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dlfcn.h>
#include <errno.h>
#include <sys/sysctl.h>
#include <sys/types.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include "fishhook/fishhook.h"

static int (*orig_ptrace)(int, pid_t, caddr_t, int);
int hook_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == 31) return 0;
    return orig_ptrace ? orig_ptrace(req, pid, addr, data) : 0;
}

static int (*orig_sysctl)(int*, u_int, void*, size_t*, void*, size_t);
int hook_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    int ret = orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (namelen == 4 && name[0] == 1 && name[1] == 14 && name[2] == 1 && oldp)
        ((int*)oldp)[8] &= ~0x800;
    return ret;
}

static uint32_t (*orig_dyld_image_count)(void);
static const char* (*orig_dyld_get_image_name)(uint32_t);

static const char *hidden[] = {"libsystem_utils","TigerMod","bypass",NULL};
static int should_hide(const char *n) {
    if (!n) return 0;
    for (int i = 0; hidden[i]; i++)
        if (strstr(n, hidden[i])) return 1;
    return 0;
}

uint32_t hook_dyld_image_count(void) {
    uint32_t c = orig_dyld_image_count(), h = 0;
    for (uint32_t i = 0; i < c; i++)
        if (should_hide(_dyld_get_image_name(i))) h++;
    return c - h;
}

const char* hook_dyld_get_image_name(uint32_t idx) {
    uint32_t c = orig_dyld_image_count(), vi = 0;
    for (uint32_t i = 0; i < c; i++) {
        const char *n = _dyld_get_image_name(i);
        if (should_hide(n)) continue;
        if (vi++ == idx) return n;
    }
    return NULL;
}

static int (*orig_stat)(const char*, void*);
static int (*orig_access)(const char*, int);
static void* (*orig_fopen)(const char*, const char*);

static const char *jb[] = {
    "/Applications/Cydia.app","/Library/MobileSubstrate",
    "/bin/bash","/usr/sbin/sshd","/etc/apt",
    "/private/var/lib/apt","/var/lib/cydia",NULL
};
static int is_jb(const char *p) {
    if (!p) return 0;
    for (int i = 0; jb[i]; i++)
        if (strcmp(p, jb[i]) == 0) return 1;
    return 0;
}

int hook_stat(const char *p, void *b) {
    if (is_jb(p)) { errno=ENOENT; return -1; }
    return orig_stat(p, b);
}
int hook_access(const char *p, int m) {
    if (is_jb(p)) { errno=ENOENT; return -1; }
    return orig_access(p, m);
}
void* hook_fopen(const char *p, const char *m) {
    if (is_jb(p)) { errno=ENOENT; return NULL; }
    return orig_fopen(p, m);
}

__attribute__((constructor))
static void init(void) {
    struct rebinding r[] = {
        {"ptrace",              hook_ptrace,              (void**)&orig_ptrace},
        {"sysctl",              hook_sysctl,              (void**)&orig_sysctl},
        {"_dyld_image_count",   hook_dyld_image_count,    (void**)&orig_dyld_image_count},
        {"_dyld_get_image_name",hook_dyld_get_image_name, (void**)&orig_dyld_get_image_name},
        {"stat",                hook_stat,                (void**)&orig_stat},
        {"access",              hook_access,              (void**)&orig_access},
        {"fopen",               hook_fopen,               (void**)&orig_fopen},
    };
    rebind_symbols(r, sizeof(r)/sizeof(r[0]));
}
