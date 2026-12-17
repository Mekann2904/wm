#import <Foundation/Foundation.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static atomic_int stop = 0;
static atomic_long ok = 0;
static atomic_long failed = 0;
static NSString *firstName;
static NSString *firstReason;

static void writer(void *unused) {
    (void)unused;
    while (!atomic_load(&stop)) {
        @try {
            NSFileHandle *handle = [NSFileHandle fileHandleWithStandardError];
            [handle writeData:[NSData dataWithBytes:"x" length:1]];
            atomic_fetch_add(&ok, 1);
        } @catch (NSException *exception) {
            atomic_fetch_add(&failed, 1);
            if (firstName == nil) {
                firstName = exception.name;
                firstReason = exception.reason;
            }
        }
    }
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc != 3) return 2;
        const char *path = argv[1];
        int rounds = atoi(argv[2]);
        if (!freopen(path, "w", stderr)) return 1;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ writer(NULL); });
        for (int index = 0; index < rounds; index++) {
            if (!freopen(path, "w", stderr)) return 1;
        }
        atomic_store(&stop, 1);
        sleep(1);
        printf("filehandle rounds=%d returned=%ld raised=%ld first exception=%s reason=%s\n",
            rounds, atomic_load(&ok), atomic_load(&failed),
            firstName ? firstName.UTF8String : "none", firstReason ? firstReason.UTF8String : "none");
        return firstName ? 3 : 0;
    }
}
