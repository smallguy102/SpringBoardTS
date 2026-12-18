#import <UIKit/UIKit.h>
#include <substrate.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <spawn.h>
#include "fishhook/fishhook.h"
#import "IgnoredAssertionHandler.h"
#include "xpc/xpc.h"
#import "PrivateAPI.h"
@import Darwin;

int (*_LSServerMain)(int argc, char *argv[], char *envp[]);
extern void PerformHook(void* _target, void* _replacement, void** orig);
extern void redirectFunction(void *patchAddr, void *target);
extern bool os_variant_has_internal_content(const char* subsystem);

bool hook_os_variant_has_internal_content(const char* subsystem) {
	 return true;
}

void hook_os_unfair_lock_assert_owner() {
    // do nothing
}
    

void* hook_exit(int status) {
    NSLog(@"Ignored exit(%d)", status);
    // do not exit under any circumstances
    return NULL;
}

int (*SBSystemAppMain)(int argc, char *argv[], char *envp[]);
static void cp(const char *tag) {
    FILE *f = fopen("/var/mobile/Documents/springboardts_checkpoints.txt", "a");
    if (f) { fprintf(f, "%s cpu=%.3f wall=%.3f\n", tag, (double)clock()/CLOCKS_PER_SEC, CFAbsoluteTimeGetCurrent()); fclose(f); }
}
int main(int argc, char *argv[], char *envp[]) {
    cp("main-start");
    // initialize lsd
    dispatch_async(dispatch_get_main_queue(), ^{
        // once lsd hits the run loop, stop it to continue
        CFRunLoopStop(CFRunLoopGetMain());
    });
    void *csHandle = dlopen("/System/Library/Frameworks/CoreServices.framework/CoreServices", 0);
    _LSServerMain = dlsym(csHandle,"_LSServerMain");
    // _LSServerMain skipped: its LaunchServices database build takes ~6s of launch CPU.
    cp("lsserver-done");
    
    // Create symlinks (only works in LiveContainer)
    NSURL *fakeSBURL = NSBundle.mainBundle.bundleURL;
    NSURL *realSBURL = [NSURL fileURLWithPath:@"/System/Library/CoreServices/SpringBoard.app"];
    NSArray *realSBFiles = [NSFileManager.defaultManager contentsOfDirectoryAtURL:realSBURL includingPropertiesForKeys:@[] options:NSDirectoryEnumerationSkipsHiddenFiles error:nil];
    for(NSURL *file in realSBFiles) {
        [NSFileManager.defaultManager createSymbolicLinkAtURL:[fakeSBURL URLByAppendingPathComponent:file.lastPathComponent] withDestinationURL:file error:nil];
    }
    
    // Ignore all assertions
    cp("symlinks-done");
    [NSThread.currentThread.threadDictionary setObject:[IgnoredAssertionHandler new] forKey:NSAssertionHandlerKey];
    
    // os_unfair_lock_assert_owner hook removed: the arm64 replacement is called from arm64e
    // system code and faults with an address-size fault (unsigned pointer).
    
    // Avoid frameworks crashing due to not being SpringBoard :)
    // Ignore lock assertions (needs the arm64e slice so the replacement pointer is signed)
    // Patch the function entry to jump to our replacement (no breakpoint needed).
    redirectFunction((void *)((uint64_t)os_unfair_lock_assert_owner & 0x7fffffffff),
                     (void *)((uint64_t)hook_os_unfair_lock_assert_owner & 0x7fffffffff));
    // Direct code patch: breakpoint hooks cost an exception round trip per call, and this
    // function is called many times during startup.
    redirectFunction((void *)((uint64_t)os_variant_has_internal_content & 0x7fffffffff),
                     (void *)((uint64_t)hook_os_variant_has_internal_content & 0x7fffffffff));
    cp("hook-done");
    dlopen("/System/Library/PrivateFrameworks/SpringBoardHome.framework/SpringBoardHome", RTLD_GLOBAL);
    cp("springboardhome-done");
    // Initialize UIScreen before SpringBoard loads, so its initializer does not re-enter
    // SpringBoardHome's sb_thisDeviceDisplayEdgeInfo dispatch_once ("trying to lock recursively").
    [UIScreen mainScreen];
    void *handle = dlopen("/System/Library/PrivateFrameworks/SpringBoard.framework/SpringBoard", RTLD_GLOBAL);
    cp("springboard-fw-done");
    
    // Disable lock screen
    NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:@"com.apple.springboard"];
    [defaults setBool:YES forKey:@"SBDontLockAfterCrash"];
    [defaults setBool:YES forKey:@"SBDontLockEver"];
    
    void *tweakHandle = dlopen("@executable_path/SpringBoardTweak.dylib", RTLD_GLOBAL|RTLD_NOW);
    cp("tweak-done");
    if (!tweakHandle) {
        FILE *ef = fopen("/var/mobile/Documents/springboardts_checkpoints.txt", "a");
        if (ef) { fprintf(ef, "TWEAK DLOPEN FAILED: %s\n", dlerror()); fclose(ef); }
    }
    
    dlopen("/var/jb/usr/lib/TweakInject/FLEXing.dylib", RTLD_GLOBAL|RTLD_NOW);
    cp("flex-done");
    SBSystemAppMain = dlsym(handle, "SBSystemAppMain");
    cp("before-sbsystemappmain");
	 return SBSystemAppMain(argc, argv, envp);
}
