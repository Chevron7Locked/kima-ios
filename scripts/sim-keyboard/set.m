// Host side of scripts/sim-keyboard.sh: attach or detach the simulated hardware keyboard on one
// device, the call behind I/O > Keyboard > Connect Hardware Keyboard. CoreSimulator keeps no stored
// setting for it (it is live device state, with no getter), so there is no defaults key to flip.
// Usage: set <udid> 0|1      Exit: 0 done, 2 usage, 3..7 CoreSimulator would not take the call.
#include <dlfcn.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) return 3;
        NSString *developerDir = [NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"] length]
            ? NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"] : @"/Applications/Xcode.app/Contents/Developer";
        NSError *err = nil;
        id ctx = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
            NSClassFromString(@"SimServiceContext"), NSSelectorFromString(@"sharedServiceContextForDeveloperDir:error:"),
            developerDir, &err);
        id set = ctx ? ((id (*)(id, SEL, NSError **))objc_msgSend)(ctx, NSSelectorFromString(@"defaultDeviceSetWithError:"), &err) : nil;
        if (!set) { fprintf(stderr, "sim-keyboard: no device set: %s\n", err.description.UTF8String); return 4; }
        NSDictionary *devices = ((id (*)(id, SEL))objc_msgSend)(set, NSSelectorFromString(@"devicesByUDID"));
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:@(argv[1])];
        id device = uuid ? devices[uuid] : nil;
        if (!device) { fprintf(stderr, "sim-keyboard: no device %s\n", argv[1]); return 6; }
        BOOL ok = ((BOOL (*)(id, SEL, BOOL, unsigned long long, NSError **))objc_msgSend)(
            device, NSSelectorFromString(@"setHardwareKeyboardEnabled:keyboardType:error:"), argv[2][0] == '1', 0, &err);
        if (!ok) { fprintf(stderr, "sim-keyboard: %s\n", err.description.UTF8String); return 7; }
    }
    return 0;
}
