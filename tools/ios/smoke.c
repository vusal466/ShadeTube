// The iOS workflow's smoke test (docs/ipad/PLAN.md P0.2): proves the simulator toolchain builds a program and the
// booted iPad runs it. P1.1's dependency check replaces it with one that links the libraries.
#include <stdio.h>
#include <sys/utsname.h>
#include <TargetConditionals.h>

int main(void) {
    struct utsname u;
    if (!TARGET_OS_SIMULATOR || uname(&u) != 0) return 1;
    printf("smoke: ok (%s %s, built for the iOS simulator)\n", u.sysname, u.machine);
    return 0;
}
