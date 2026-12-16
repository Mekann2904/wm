#include <ApplicationServices/ApplicationServices.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>

static void *refuse(CFIndex size, CFOptionFlags hint, void *info) {
    (void)size; (void)hint; (void)info;
    return NULL;
}

int main(int argc, char **argv) {
    if (argc > 1) {
        CFRelease(NULL);
        printf("CFRelease(NULL) returned\n");
        return 0;
    }
    const void *keys[] = { kAXTrustedCheckOptionPrompt };
    const void *values[] = { kCFBooleanFalse };
    CFAllocatorContext context;
    for (unsigned index = 0; index < sizeof context / sizeof(void *); index++) ((void **)&context)[index] = NULL;
    context.version = 0;
    context.allocate = refuse;
    CFAllocatorRef refusing = CFAllocatorCreate(kCFAllocatorDefault, &context);
    CFDictionaryRef options = CFDictionaryCreate(
        refusing, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    printf("CFDictionaryCreate with an allocator that refuses every allocation returned %s\n",
        options ? "a dictionary" : "NULL");
    CFDictionaryRef normal = CFDictionaryCreate(
        kCFAllocatorDefault, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    printf("CFDictionaryCreate with kCFAllocatorDefault, the host's allocator, returned %s of %lu entries\n",
        normal ? "a dictionary" : "NULL", normal ? (unsigned long)CFDictionaryGetCount(normal) : 0UL);
    if (normal) CFRelease(normal);
    return 0;
}
