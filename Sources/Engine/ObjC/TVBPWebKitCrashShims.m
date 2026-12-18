#import "TVBPWebKitCrashShims.h"

#import <execinfo.h>
#import <fcntl.h>
#import <mach/mach.h>
#import <objc/runtime.h>
#import <signal.h>
#import <stdio.h>
#import <string.h>
#import <unistd.h>

static BOOL sPrivacyStanceShimInstalled = NO;
static char sCrashFilePathBuffer[1024] = {0};

static NSInteger TVBPPrivacyStanceUnknown(__unused id self, __unused SEL _cmd) {
    return 0;
}

/// On newer tvOS builds, private WebKit's WebCoreNSURLSessionTaskTransactionMetrics may omit
/// _privacyStance / privacyStance, causing an unrecognized selector crash during network metrics collection.
@interface TVBPPrivacyStanceShimLoader : NSObject
@end

@implementation TVBPPrivacyStanceShimLoader

+ (void)load {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Class metricsClass = objc_getClass("WebCoreNSURLSessionTaskTransactionMetrics");
        if (metricsClass == Nil) {
            return;
        }

        const char *typeEncoding = "q@:";
        SEL privateSel = NSSelectorFromString(@"_privacyStance");
        SEL publicSel = NSSelectorFromString(@"privacyStance");

        BOOL patched = NO;
        if (class_getInstanceMethod(metricsClass, privateSel) == NULL) {
            patched = class_addMethod(metricsClass, privateSel, (IMP)TVBPPrivacyStanceUnknown, typeEncoding) || patched;
        }
        if (class_getInstanceMethod(metricsClass, publicSel) == NULL) {
            patched = class_addMethod(metricsClass, publicSel, (IMP)TVBPPrivacyStanceUnknown, typeEncoding) || patched;
        }
        sPrivacyStanceShimInstalled = patched;
    });
}

@end

BOOL TVBPPrivacyStanceShimInstalled(void) {
    return sPrivacyStanceShimInstalled;
}

static void TVBPWriteRawCrashHeader(int fd, const char *reason) {
    if (fd < 0) return;
    const char *prefix = "=== TV Browser Pro Crash Report ===\nReason: ";
    (void)write(fd, prefix, strlen(prefix));
    if (reason != NULL) {
        (void)write(fd, reason, strlen(reason));
    }
    const char *sep = "\nBacktrace:\n";
    (void)write(fd, sep, strlen(sep));
}

static void TVBPSignalCrashHandler(int sig) {
    if (sCrashFilePathBuffer[0] != '\0') {
        int fd = open(sCrashFilePathBuffer, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            const char *sigName = "UNKNOWN_SIGNAL";
            switch (sig) {
                case SIGABRT: sigName = "SIGABRT"; break;
                case SIGSEGV: sigName = "SIGSEGV"; break;
                case SIGBUS:  sigName = "SIGBUS"; break;
                case SIGILL:  sigName = "SIGILL"; break;
                case SIGFPE:  sigName = "SIGFPE"; break;
                case SIGTRAP: sigName = "SIGTRAP"; break;
                default: break;
            }
            TVBPWriteRawCrashHeader(fd, sigName);
            void *frames[64];
            int count = backtrace(frames, 64);
            backtrace_symbols_fd(frames, count, fd);
            close(fd);
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void TVBPUncaughtExceptionHandler(NSException *exception) {
    if (sCrashFilePathBuffer[0] == '\0') {
        return;
    }
    NSString *path = [NSString stringWithUTF8String:sCrashFilePathBuffer];
    NSMutableString *report = [NSMutableString string];
    [report appendString:@"=== TV Browser Pro Uncaught NSException ===\n"];
    [report appendFormat:@"Date: %@\n", [NSDate date]];
    [report appendFormat:@"Name: %@\n", exception.name ?: @"(unknown)"];
    [report appendFormat:@"Reason: %@\n", exception.reason ?: @"(none)"];
    [report appendString:@"CallStack:\n"];
    for (NSString *sym in exception.callStackSymbols) {
        [report appendFormat:@"  %@\n", sym];
    }
    [report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

void TVBPInstallCrashHandlers(NSString *crashLogPath) {
    if (crashLogPath.length == 0) return;

    NSString *dir = [crashLogPath stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];

    const char *utf8 = crashLogPath.UTF8String;
    if (utf8 != NULL) {
        strncpy(sCrashFilePathBuffer, utf8, sizeof(sCrashFilePathBuffer) - 1);
        sCrashFilePathBuffer[sizeof(sCrashFilePathBuffer) - 1] = '\0';
    }

    NSSetUncaughtExceptionHandler(&TVBPUncaughtExceptionHandler);

    int signalsToCatch[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP };
    for (size_t i = 0; i < sizeof(signalsToCatch) / sizeof(signalsToCatch[0]); i++) {
        signal(signalsToCatch[i], TVBPSignalCrashHandler);
    }
}

NSString * _Nullable TVBPReadPreviousCrashLog(NSString *crashLogPath) {
    if (crashLogPath.length == 0) return nil;
    if (![[NSFileManager defaultManager] fileExistsAtPath:crashLogPath]) {
        return nil;
    }
    return [NSString stringWithContentsOfFile:crashLogPath encoding:NSUTF8StringEncoding error:nil];
}

void TVBPClearCrashLog(NSString *crashLogPath) {
    if (crashLogPath.length == 0) return;
    [[NSFileManager defaultManager] removeItemAtPath:crashLogPath error:nil];
}

static void TVBPStartPipeForwarder(int targetFD, NSString *streamName, void (^lineCallback)(NSString *, NSString *)) {
    int pipeFDs[2];
    if (pipe(pipeFDs) != 0) {
        return;
    }

    int originalFD = dup(targetFD);
    if (originalFD < 0) {
        close(pipeFDs[0]);
        close(pipeFDs[1]);
        return;
    }

    if (dup2(pipeFDs[1], targetFD) < 0) {
        close(originalFD);
        close(pipeFDs[0]);
        close(pipeFDs[1]);
        return;
    }
    close(pipeFDs[1]);

    int readFD = pipeFDs[0];
    dispatch_queue_t q = dispatch_queue_create("com.tvbrowserpro.stdio.capture", DISPATCH_QUEUE_SERIAL);
    dispatch_async(q, ^{
        NSMutableData *pending = [NSMutableData data];
        char buf[2048];
        while (1) {
            ssize_t n = read(readFD, buf, sizeof(buf));
            if (n <= 0) {
                break;
            }
            // Mirror back to original console fd so Xcode/system logs stay intact.
            (void)write(originalFD, buf, (size_t)n);

            [pending appendBytes:buf length:(NSUInteger)n];
            while (1) {
                const uint8_t *bytes = pending.bytes;
                NSUInteger len = pending.length;
                NSUInteger newlineIndex = NSNotFound;
                for (NSUInteger i = 0; i < len; i++) {
                    if (bytes[i] == '\n') {
                        newlineIndex = i;
                        break;
                    }
                }
                if (newlineIndex == NSNotFound) {
                    if (len > 8192) {
                        NSString *chunk = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
                        if (chunk.length > 0) {
                            lineCallback(streamName, chunk);
                        }
                        [pending setLength:0];
                    }
                    break;
                }
                NSString *line = [[NSString alloc] initWithBytes:bytes length:newlineIndex encoding:NSUTF8StringEncoding];
                [pending replaceBytesInRange:NSMakeRange(0, newlineIndex + 1) withBytes:NULL length:0];
                if (line.length > 0) {
                    lineCallback(streamName, line);
                }
            }
        }
        close(readFD);
        close(originalFD);
    });
}

void TVBPStartStdioLogCapture(void (^lineCallback)(NSString *streamName, NSString *line)) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        setvbuf(stdout, NULL, _IOLBF, 0);
        setvbuf(stderr, NULL, _IONBF, 0);
        void (^copied)(NSString *, NSString *) = [lineCallback copy];
        TVBPStartPipeForwarder(STDERR_FILENO, @"STDERR", copied);
        TVBPStartPipeForwarder(STDOUT_FILENO, @"STDOUT", copied);
    });
}

double TVBPCurrentMemoryUsageMB(void) {
    struct mach_task_basic_info info;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) {
        return 0.0;
    }
    return (double)info.resident_size / (1024.0 * 1024.0);
}
