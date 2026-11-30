#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <sys/types.h>
#include <sys/sysctl.h>
#include <mach-o/dyld-interposing.h>
#include <dlfcn.h>

// ptrace bypass
int my_ptrace(int req, pid_t pid, caddr_t addr, int data) {
    if (req == 31) return 0;
    int (*real)(int,pid_t,caddr_t,int) = dlsym(RTLD_NEXT, "ptrace");
    return real ? real(req, pid, addr, data) : 0;
}
DYLD_INTERPOSE(my_ptrace, ptrace)

// sysctl bypass (P_TRACED flag)
int my_sysctl(int *name, u_int nl, void *op, size_t *ol, void *np, size_t nl2) {
    int (*real)(int*,u_int,void*,size_t*,void*,size_t) = dlsym(RTLD_NEXT, "sysctl");
    int r = real(name, nl, op, ol, np, nl2);
    if (nl == 4 && name[0]==1 && name[1]==14 && name[2]==1 && op)
        ((int*)op)[8] &= ~0x800;
    return r;
}
DYLD_INTERPOSE(my_sysctl, sysctl)

// jailbreak path bypass
static const char *jb[] = {
    "/Applications/Cydia.app","/Library/MobileSubstrate",
    "/bin/bash","/usr/sbin/sshd","/etc/apt",NULL
};
static int is_jb(const char *p) {
    if (!p) return 0;
    for (int i=0; jb[i]; i++)
        if (strcmp(p, jb[i])==0) return 1;
    return 0;
}

int my_stat(const char *p, void *b) {
    if (is_jb(p)) { errno=ENOENT; return -1; }
    int (*real)(const char*,void*) = dlsym(RTLD_NEXT,"stat");
    return real(p,b);
}
DYLD_INTERPOSE(my_stat, stat)

int my_access(const char *p, int m) {
    if (is_jb(p)) { errno=ENOENT; return -1; }
    int (*real)(const char*,int) = dlsym(RTLD_NEXT,"access");
    return real(p,m);
}
DYLD_INTERPOSE(my_access, access)

__attribute__((constructor))
static void init(void) {}
