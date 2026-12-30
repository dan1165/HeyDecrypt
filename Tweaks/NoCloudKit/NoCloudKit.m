// NoCloudKit — compatibility tweak for sideloaded apps that use
// NSPersistentCloudKitContainer without valid iCloud entitlements.
//
// It prevents Core Data from configuring CloudKit sync and makes CKContainer
// lookups return nil so apps fall back to a local-only store instead of
// crashing on entitlement validation.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static id hc_return_nil(id self, SEL _cmd) {
    return nil;
}

static id hc_return_nil_1(id self, SEL _cmd, id arg1) {
    return nil;
}

static id hc_return_nil_2(id self, SEL _cmd, id arg1, id arg2) {
    return nil;
}

static void hc_hook_class_method(Class cls, const char *name, IMP replacement, const char *types) {
    SEL selector = sel_registerName(name);
    Method method = class_getClassMethod(cls, selector);
    if (method != NULL) {
        method_setImplementation(method, replacement);
    } else {
        class_addMethod(object_getClass(cls), selector, replacement, types);
    }
}

static void hc_install_hooks(void) {
    // Keep NSPersistentStoreDescription.cloudKitContainerOptions nil. Without
    // CloudKit options, NSPersistentCloudKitContainer opens the local SQLite
    // store exactly like NSPersistentContainer.
    Class descriptionClass = objc_getClass("NSPersistentStoreDescription");
    if (descriptionClass != Nil) {
        Method setter = class_getInstanceMethod(descriptionClass, sel_registerName("setCloudKitContainerOptions:"));
        if (setter != NULL) {
            method_setImplementation(setter, (IMP)hc_return_nil_1);
        }
        Method getter = class_getInstanceMethod(descriptionClass, sel_registerName("cloudKitContainerOptions"));
        if (getter != NULL) {
            method_setImplementation(getter, (IMP)hc_return_nil);
        }
    }

    // Fallback for code paths that call CloudKit directly. Core Data treats a
    // nil CKContainer as unavailable and skips CloudKit mirroring setup.
    Class containerClass = objc_getClass("CKContainer");
    if (containerClass != Nil) {
        hc_hook_class_method(containerClass, "defaultContainer", (IMP)hc_return_nil, "@@:");
        hc_hook_class_method(containerClass, "containerWithIdentifier:", (IMP)hc_return_nil_1, "@@:@");
        hc_hook_class_method(containerClass, "containerWithIdentifier:options:", (IMP)hc_return_nil_2, "@@:@@");
    }
}

__attribute__((constructor))
static void hc_initialize(void) {
    @autoreleasepool {
        hc_install_hooks();
    }
}
