// ApolloSwiftRuntime — shared helpers for reading Apollo's private Swift stored
// properties (title/subtitle strings, action arrays, boolean flags) directly off
// ivar offsets, without an @objc-visible getter.
//
// Swift stored properties on a class are laid out inline at a fixed ivar offset
// but have no ObjC getter unless explicitly @objc; these helpers read them by
// name via the ObjC runtime's ivar list, exactly like MSHookIvar but usable
// outside a %hook block (see AGENTS.md's "Swift Struct Ivars and iOS Version
// Pitfalls" for why this is necessary and its limits).
//
// static inline, header-only: each including .xm gets its own copy, so there is
// no shared translation unit to add to the Makefile.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>

// Decodes a Swift String stored inline across two 64-bit words (small-string
// representation, <=15 UTF-8 bytes) or bridges a heap-allocated Swift String via
// its private _bridgeToObjectiveC symbol. See AGENTS.md's "Decoding Swift small
// strings from assembly" for the byte layout this mirrors.
static inline NSString *ApolloDecodeSwiftString(uint64_t w0, uint64_t w1) {
    if (w1 == 0) {
        return nil;
    }

    uint8_t disc = (uint8_t)(w1 >> 56);
    if (disc >= 0xE0 && disc <= 0xEF) {
        NSUInteger len = disc - 0xE0;
        if (len == 0) return @"";

        char buf[16] = {0};
        memcpy(buf, &w0, 8);
        uint64_t w1clean = w1 & 0x00FFFFFFFFFFFFFFULL;
        memcpy(buf + 8, &w1clean, 7);
        return [[NSString alloc] initWithBytes:buf length:len encoding:NSUTF8StringEncoding];
    }

    // Swift returns owned (+1); without ns_returns_retained ARC would retain
    // the result again and leak every large-string decode.
    typedef NSString *(*BridgeFn)(uint64_t, uint64_t) __attribute__((ns_returns_retained));
    static BridgeFn sBridge = NULL;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sBridge = (BridgeFn)dlsym(RTLD_DEFAULT,
            "$sSS10FoundationE19_bridgeToObjectiveCSo8NSStringCyF");
    });

    return sBridge ? sBridge(w0, w1) : nil;
}

// Ivar names are always compile-time C strings: nonnull makes a NULL literal a
// build error instead of a runtime check. A nil `object` needs no check either:
// object_getClass(nil) is Nil and class_getInstanceVariable(Nil, ...) is NULL,
// so every reader below falls through to its "missing ivar" result.
#define APOLLO_IVAR_NAME __attribute__((nonnull(2)))

static inline APOLLO_IVAR_NAME ptrdiff_t ApolloIvarOffset(Class cls, const char *name) {
    Ivar ivar = class_getInstanceVariable(cls, name);
    return ivar ? ivar_getOffset(ivar) : -1;
}

// Storage of the one-word ivar `name` on `object`, when `object` is an instance
// of `className` or of a runtime subclass of it, and `following` starts exactly
// one pointer after `name`. NULL otherwise. The layout is read from `className`
// itself, never from the object's class: Firebase's GoogleUtilities moves the
// app delegate of older Apollo builds onto a generated GUL_ subclass, and a
// subclass can declare an ivar of the same name. Superclass ivars never move.
static inline __attribute__((nonnull(2, 3, 4)))
void *ApolloPointerIvarSlot(id object, const char *className, const char *name, const char *following) {
    Class cls = objc_getClass(className);
    if (!cls || ![object isKindOfClass:cls]) return NULL;
    Ivar ivar = class_getInstanceVariable(cls, name);
    Ivar next = class_getInstanceVariable(cls, following);
    if (!ivar || !next || ivar_getOffset(next) - ivar_getOffset(ivar) != (ptrdiff_t)sizeof(void *)) return NULL;
    return (uint8_t *)(__bridge void *)object + ivar_getOffset(ivar);
}

static inline APOLLO_IVAR_NAME void *ApolloReadRawIvar(id object, const char *name) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0) return NULL;
    uint8_t *base = (uint8_t *)(__bridge void *)object;
    return *(void **)(base + offset);
}

static inline APOLLO_IVAR_NAME id ApolloReadObjectIvar(id object, const char *name) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0) return nil;
    uint8_t *base = (uint8_t *)(__bridge void *)object;
    void *value = *(void **)(base + offset);
    return (__bridge id)value;
}

// ObjC-object ivar read through object_getIvar, which (unlike
// ApolloReadObjectIvar's raw load) also honors ObjC __weak ivars. Superclass
// ivars resolve via class_getInstanceVariable. Use for ivars typed as ObjC
// objects; Swift weak refs need ApolloReadSwiftWeakObjectIvar, Swift value
// types (String, Bool, structs) the typed readers here.
// No @try or nil guards needed: libobjc's object_getIvar returns nil itself for
// a nil/tagged object or NULL ivar, then does a plain load or objc_loadWeak —
// it never sends a message and cannot raise (verified from its disassembly).
static inline APOLLO_IVAR_NAME id ApolloObjectIvar(id object, const char *name) {
    return object_getIvar(object, class_getInstanceVariable(object_getClass(object), name));
}

// Swift weak storage must be loaded by its runtime, not object_getIvar.
// The loader returns +1 ownership; transfer it to ARC.
static inline APOLLO_IVAR_NAME id ApolloReadSwiftWeakObjectIvar(id object, const char *name) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0) return nil;
    typedef void *(*LoadStrongFunction)(void *slot);
    static LoadStrongFunction loadStrong;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        loadStrong = (LoadStrongFunction)dlsym(RTLD_DEFAULT, "swift_unknownObjectWeakLoadStrong");
    });
    if (!loadStrong) return nil;
    void *value = loadStrong((uint8_t *)(__bridge void *)object + offset);
    return (__bridge_transfer id)value;
}

static inline APOLLO_IVAR_NAME BOOL ApolloReadBoolIvar(id object, const char *name, BOOL defaultValue) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0) return defaultValue;
    uint8_t *base = (uint8_t *)(__bridge void *)object;
    return *(uint8_t *)(base + offset) != 0;
}

static inline APOLLO_IVAR_NAME NSString *ApolloReadSwiftStringIvar(id object, const char *name) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0) return nil;
    uint8_t *base = (uint8_t *)(__bridge void *)object;
    return ApolloDecodeSwiftString(*(uint64_t *)(base + offset), *(uint64_t *)(base + offset + 0x08));
}

// Optional enum with an Int64 raw value, stored inline (Apollo's currentSort,
// currentTimeSort): the raw value, then an is-nil byte. Reading answers NO for
// .none; both answer NO, touching nothing, when the ivar is missing or doesn't
// fit inside the instance.
static inline APOLLO_IVAR_NAME BOOL ApolloReadOptionalEnumIvar(id object, const char *name, int64_t *outRaw) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0 || (size_t)(offset + 9) > class_getInstanceSize(object_getClass(object))) return NO;
    const uint8_t *base = (const uint8_t *)(__bridge const void *)object;
    if (*(base + offset + 8) & 0x1) return NO;
    int64_t raw = 0;
    memcpy(&raw, base + offset, sizeof(raw));
    if (outRaw) *outRaw = raw;
    return YES;
}

static inline APOLLO_IVAR_NAME BOOL ApolloWriteOptionalEnumIvar(id object, const char *name, int64_t raw) {
    ptrdiff_t offset = ApolloIvarOffset(object_getClass(object), name);
    if (offset < 0 || (size_t)(offset + 9) > class_getInstanceSize(object_getClass(object))) return NO;
    uint8_t *base = (uint8_t *)(__bridge void *)object;
    memcpy(base + offset, &raw, sizeof(raw));
    *(base + offset + 8) = 0;
    return YES;
}

// Element count of a Swift Array<T> stored inline as a buffer pointer (the count
// word sits at buffer+0x10; see ApolloNativeActionMenus.xm's action-array layout
// comments for the full element stride/offset convention built on top of this).
static inline int64_t ApolloSwiftArrayCount(void *buffer) {
    if (!buffer) return 0;
    int64_t count = *(int64_t *)((uint8_t *)buffer + 0x10);
    return count > 0 ? count : 0;
}
