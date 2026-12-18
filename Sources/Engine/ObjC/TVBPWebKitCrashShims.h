#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns YES if the tvOS WebCoreNSURLSessionTaskTransactionMetrics privacyStance shim was installed.
FOUNDATION_EXPORT BOOL TVBPPrivacyStanceShimInstalled(void);

/// Installs uncaught Obj-C exception and POSIX signal crash handlers that persist a readable crash log.
FOUNDATION_EXPORT void TVBPInstallCrashHandlers(NSString *crashLogPath);

/// Reads the persisted crash log from a previous session if present, otherwise nil.
FOUNDATION_EXPORT NSString * _Nullable TVBPReadPreviousCrashLog(NSString *crashLogPath);

/// Deletes any stored crash log file.
FOUNDATION_EXPORT void TVBPClearCrashLog(NSString *crashLogPath);

/// Tees stdout and stderr into a callback so NSLog, WebKit stderr, and AVFoundation warnings stream to the Log Port.
FOUNDATION_EXPORT void TVBPStartStdioLogCapture(void (^lineCallback)(NSString *streamName, NSString *line));

/// Returns the current process resident memory footprint in megabytes (via mach_task_basic_info).
FOUNDATION_EXPORT double TVBPCurrentMemoryUsageMB(void);

NS_ASSUME_NONNULL_END
