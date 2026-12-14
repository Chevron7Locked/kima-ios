// Device side of scripts/sim-keyboard.sh, run inside the simulator by `simctl spawn`: prints 1 when
// the device sees a hardware keyboard attached, 0 when it does not. Read-only.
#include <dlfcn.h>
#include <stdio.h>

int main(void) {
    void *gs = dlopen("/System/Library/PrivateFrameworks/GraphicsServices.framework/GraphicsServices", RTLD_NOW);
    int (*attached)(void) = gs ? (int (*)(void))dlsym(gs, "GSEventIsHardwareKeyboardAttached") : NULL;
    if (!attached) return 2;
    printf("%d\n", attached() ? 1 : 0);
    return 0;
}
