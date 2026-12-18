#import "TVBPWebKitView.h"
#import "TVBPWebKitCrashShims.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Ensures WKUIDelegate JS dialog completion blocks are always invoked exactly once,
// preventing WebKit NSInternalInconsistencyException if dismissed via Siri Remote Menu.
@interface TVBPCompletionGuard : NSObject
+ (instancetype)guardWithFallback:(dispatch_block_t)fallback;
- (void)fulfill;
@end

@implementation TVBPCompletionGuard {
    dispatch_block_t _fallback;
}

+ (instancetype)guardWithFallback:(dispatch_block_t)fallback {
    TVBPCompletionGuard *guard = [TVBPCompletionGuard new];
    guard->_fallback = [fallback copy];
    return guard;
}

- (void)fulfill {
    _fallback = nil;
}

- (void)dealloc {
    if (_fallback != nil) {
        dispatch_block_t block = _fallback;
        _fallback = nil;
        block();
    }
}

@end

// Breaks WKWebView -> WKUserContentController -> Handler -> TVBPWebKitView retain cycle.
@interface TVBPWeakScriptMessageForwarder : NSObject
@property (nonatomic, weak) TVBPWebKitView *target;
@end

@interface TVBPWebKitView (ScriptMessageForwarding)
- (void)handleScriptMessageFromController:(id)controller message:(id)message;
@end

@implementation TVBPWeakScriptMessageForwarder

+ (void)initialize {
    if (self == [TVBPWeakScriptMessageForwarder class]) {
        Protocol *proto = objc_getProtocol("WKScriptMessageHandler");
        if (proto != NULL) {
            class_addProtocol(self, proto);
        }
    }
}

- (void)userContentController:(id)userContentController didReceiveScriptMessage:(id)message {
    [self.target handleScriptMessageFromController:userContentController message:message];
}

@end

@interface TVBPWebKitRuntimeInfo ()
@property (nonatomic, readwrite) BOOL available;
@property (nonatomic, copy, readwrite) NSString *loadedFrameworkPath;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *enabledMediaFlags;
@property (nonatomic, copy, readwrite) NSString *diagnosticSummary;
@end

@implementation TVBPWebKitRuntimeInfo
@end

static NSString *sLoadedWebKitPath = @"unloaded";
static NSArray<NSString *> *sLastEnabledMediaFlags = nil;
static void *kTVBPWebViewKVOContext = &kTVBPWebViewKVOContext;

static void TVBPEnsureWebKitLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (NSClassFromString(@"WKWebView") != Nil) {
            sLoadedWebKitPath = @"already-loaded-in-process";
            return;
        }
        NSArray<NSString *> *candidates = @[
            @"/System/Library/Frameworks/WebKit.framework/WebKit",
            @"/System/Library/PrivateFrameworks/WebKit.framework/WebKit",
            @"/System/Library/StagedFrameworks/Safari/WebKit.framework/WebKit"
        ];
        for (NSString *path in candidates) {
            void *handle = dlopen(path.UTF8String, RTLD_NOW | RTLD_GLOBAL);
            if (handle != NULL && NSClassFromString(@"WKWebView") != Nil) {
                sLoadedWebKitPath = path;
                break;
            }
        }
        if (NSClassFromString(@"WKWebView") == Nil) {
            const char *err = dlerror();
            sLoadedWebKitPath = err != NULL
                ? [NSString stringWithFormat:@"dlopen-failed: %s", err]
                : @"class-WKWebView-not-found";
        }
    });
}

static BOOL TVBPSetBoolSelector(id target, NSString *selectorName, BOOL value) {
    if (target == nil) return NO;
    SEL sel = NSSelectorFromString(selectorName);
    if (![target respondsToSelector:sel]) return NO;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(target, sel, value);
    return YES;
}

static id _Nullable TVBPDefaultWebsiteDataStore(void) {
    TVBPEnsureWebKitLoaded();
    static id sharedStore = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        // On tvOS 18-26 (and especially inside LiveContainerTV), WebKit's default Library/WebKit/WebsiteData
        // path fails sandbox extension creation (NSCocoaErrorDomain Code=513 Operation not permitted).
        // Redirect all persistent website storage into our writable Caches/TVBrowserProWebData folder.
        Class cfgClass = NSClassFromString(@"_WKWebsiteDataStoreConfiguration");
        Class storeClass = NSClassFromString(@"WKWebsiteDataStore");
        SEL initWithCfgSel = NSSelectorFromString(@"_initWithConfiguration:");
        if (cfgClass != Nil && storeClass != Nil && [storeClass instancesRespondToSelector:initWithCfgSel]) {
            id cfg = [[cfgClass alloc] init];
            NSURL *caches = [[NSFileManager defaultManager] URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
            if (cfg != nil && caches != nil) {
                NSURL *base = [caches URLByAppendingPathComponent:@"TVBrowserProWebData" isDirectory:YES];
                NSDictionary<NSString *, NSString *> *folderSelectors = @{
                    @"_setIndexedDBDatabaseDirectory:": @"IndexedDB",
                    @"_setWebStorageDirectory:": @"LocalStorage",
                    @"_setCacheStorageDirectory:": @"CacheStorage",
                    @"setGeneralStorageDirectory:": @"General",
                    @"_setServiceWorkerRegistrationDirectory:": @"ServiceWorkers",
                    @"_setResourceLoadStatisticsDirectory:": @"ResourceLoadStatistics",
                    @"setNetworkCacheDirectory:": @"NetworkCache",
                    @"_setMediaKeysStorageDirectory:": @"MediaKeys",
                };
                for (NSString *selName in folderSelectors) {
                    SEL sel = NSSelectorFromString(selName);
                    if (![cfg respondsToSelector:sel]) continue;
                    NSURL *dir = [base URLByAppendingPathComponent:folderSelectors[selName] isDirectory:YES];
                    [[NSFileManager defaultManager] createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
                    ((void (*)(id, SEL, id))objc_msgSend)(cfg, sel, dir);
                }
                id customStore = ((id (*)(id, SEL, id))objc_msgSend)([storeClass alloc], initWithCfgSel, cfg);
                if (customStore != nil) {
                    sharedStore = customStore;
                    return;
                }
            }
        }
        SEL defaultSel = NSSelectorFromString(@"defaultDataStore");
        if (storeClass != Nil && [storeClass respondsToSelector:defaultSel]) {
            sharedStore = ((id (*)(id, SEL))objc_msgSend)((id)storeClass, defaultSel);
        }
    });
    return sharedStore;
}

@interface TVBPWebKitView ()
@property (nonatomic, strong, nullable) UIView *wkWebView;
@property (nonatomic, strong, nullable) id userContentController;
@property (nonatomic, strong, nullable) TVBPWeakScriptMessageForwarder *messageForwarder;
@property (nonatomic, copy) NSArray<NSString *> *registeredChannels;
@property (nonatomic, assign) BOOL kvoRegistered;
@property (nonatomic, assign) BOOL tornDown;
@end

@implementation TVBPWebKitView

+ (TVBPWebKitRuntimeInfo *)runtimeInfo {
    TVBPEnsureWebKitLoaded();
    BOOL hasWK = (NSClassFromString(@"WKWebView") != Nil && NSClassFromString(@"WKWebViewConfiguration") != Nil);
    TVBPWebKitRuntimeInfo *info = [TVBPWebKitRuntimeInfo new];
    info.available = hasWK;
    info.loadedFrameworkPath = sLoadedWebKitPath ?: @"unknown";
    info.enabledMediaFlags = sLastEnabledMediaFlags ?: @[];
    info.diagnosticSummary = [NSString stringWithFormat:
        @"WKWebView=%@ path=%@ privacyStanceShim=%@ mediaFlags=[%@]",
        hasWK ? @"YES" : @"NO",
        info.loadedFrameworkPath,
        TVBPPrivacyStanceShimInstalled() ? @"PATCHED" : @"NOT_NEEDED_OR_MISSING",
        [info.enabledMediaFlags componentsJoinedByString:@","]
    ];
    return info;
}

- (instancetype)initWithUserAgent:(NSString *)userAgent
             documentStartScripts:(NSArray<NSString *> *)documentStartScripts
               documentEndScripts:(NSArray<NSString *> *)documentEndScripts
                  messageChannels:(NSArray<NSString *> *)messageChannels {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        self.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];
        self.clipsToBounds = YES;
        self.registeredChannels = messageChannels ?: @[];
        [self setupPrivateWKWebViewWithUserAgent:userAgent
                            documentStartScripts:documentStartScripts
                              documentEndScripts:documentEndScripts
                                 messageChannels:messageChannels];
    }
    return self;
}

- (void)dealloc {
    [self teardown];
}

- (void)setupPrivateWKWebViewWithUserAgent:(NSString *)userAgent
                      documentStartScripts:(NSArray<NSString *> *)documentStartScripts
                        documentEndScripts:(NSArray<NSString *> *)documentEndScripts
                           messageChannels:(NSArray<NSString *> *)messageChannels {
    TVBPEnsureWebKitLoaded();

    Protocol *navProto = objc_getProtocol("WKNavigationDelegate");
    if (navProto != NULL) {
        class_addProtocol([self class], navProto);
    }
    Protocol *uiProto = objc_getProtocol("WKUIDelegate");
    if (uiProto != NULL) {
        class_addProtocol([self class], uiProto);
    }

    Class configClass = NSClassFromString(@"WKWebViewConfiguration");
    Class webViewClass = NSClassFromString(@"WKWebView");
    if (configClass == Nil || webViewClass == Nil) {
        return;
    }

    id config = [[configClass alloc] init];
    if (config == nil) {
        return;
    }

    // Core inline HTML5 video playback configuration.
    TVBPSetBoolSelector(config, @"setAllowsInlineMediaPlayback:", YES);
    TVBPSetBoolSelector(config, @"setAllowsAirPlayForMediaPlayback:", YES);
    TVBPSetBoolSelector(config, @"setAllowsPictureInPictureMediaPlayback:", NO);

    SEL autoplaySel = NSSelectorFromString(@"setMediaTypesRequiringUserActionForPlayback:");
    if ([config respondsToSelector:autoplaySel]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(config, autoplaySel, 0);
    }

    id defaultStore = TVBPDefaultWebsiteDataStore();
    SEL setStoreSel = NSSelectorFromString(@"setWebsiteDataStore:");
    if (defaultStore != nil && [config respondsToSelector:setStoreSel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(config, setStoreSel, defaultStore);
    }

    // Enable modern HTML5 MSE / ManagedMediaSource & Fullscreen preferences when present on tvOS WebKit.
    SEL prefsSel = NSSelectorFromString(@"preferences");
    if ([config respondsToSelector:prefsSel]) {
        id prefs = ((id (*)(id, SEL))objc_msgSend)(config, prefsSel);
        if (prefs != nil) {
            NSMutableArray<NSString *> *enabledFlags = [NSMutableArray array];
            NSArray<NSString *> *prefSetters = @[
                @"setJavaScriptCanOpenWindowsAutomatically:",
                @"_setMediaSourceEnabled:",
                @"_setManagedMediaSourceEnabled:",
                @"_setMediaCapabilityGrantsEnabled:",
                @"_setVideoQualityIncludesDisplayCompositingEnabled:"
            ];
            // Explicitly disable private WebKit element fullscreen windows on tvOS,
            // because WKFullScreenWindowController spawns a trapped key UIWindow with no tvOS exit handler.
            TVBPSetBoolSelector(prefs, @"setElementFullscreenEnabled:", NO);
            TVBPSetBoolSelector(prefs, @"_setFullScreenEnabled:", NO);
            for (NSString *setter in prefSetters) {
                if (TVBPSetBoolSelector(prefs, setter, YES)) {
                    [enabledFlags addObject:setter];
                }
            }
            sLastEnabledMediaFlags = [enabledFlags copy];
        }
    }

    // Configure WKUserContentController for JS scripts & native message bridge.
    SEL uccSel = NSSelectorFromString(@"userContentController");
    if ([config respondsToSelector:uccSel]) {
        id ucc = ((id (*)(id, SEL))objc_msgSend)(config, uccSel);
        if (ucc != nil) {
            self.userContentController = ucc;
            [self addScripts:documentStartScripts injectionTime:0 toUserContentController:ucc];
            [self addScripts:documentEndScripts injectionTime:1 toUserContentController:ucc];

            TVBPWeakScriptMessageForwarder *forwarder = [TVBPWeakScriptMessageForwarder new];
            forwarder.target = self;
            self.messageForwarder = forwarder;

            SEL addHandlerSel = NSSelectorFromString(@"addScriptMessageHandler:name:");
            if ([ucc respondsToSelector:addHandlerSel]) {
                for (NSString *channel in messageChannels) {
                    if (channel.length > 0) {
                        ((void (*)(id, SEL, id, id))objc_msgSend)(ucc, addHandlerSel, forwarder, channel);
                    }
                }
            }
        }
    }

    SEL initSel = NSSelectorFromString(@"initWithFrame:configuration:");
    id rawWebView = ((id (*)(id, SEL))objc_msgSend)((id)webViewClass, @selector(alloc));
    if ([rawWebView respondsToSelector:initSel]) {
        rawWebView = ((id (*)(id, SEL, CGRect, id))objc_msgSend)(rawWebView, initSel, self.bounds, config);
    } else {
        rawWebView = [rawWebView init];
    }

    if (![rawWebView isKindOfClass:[UIView class]]) {
        return;
    }

    UIView *webView = (UIView *)rawWebView;
    webView.frame = self.bounds;
    webView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    webView.opaque = YES;
    webView.backgroundColor = [UIColor colorWithRed:0.05 green:0.06 blue:0.09 alpha:1.0];

    SEL setNavDelegate = NSSelectorFromString(@"setNavigationDelegate:");
    if ([webView respondsToSelector:setNavDelegate]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webView, setNavDelegate, self);
    }

    SEL setUIDelegate = NSSelectorFromString(@"setUIDelegate:");
    if ([webView respondsToSelector:setUIDelegate]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webView, setUIDelegate, self);
    }

    self.wkWebView = webView;
    [self addSubview:webView];

    if (userAgent.length > 0) {
        self.customUserAgent = userAgent;
    }

    UIScrollView *sv = self.webScrollView;
    if (sv != nil) {
        sv.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        sv.contentInset = UIEdgeInsetsZero;
        sv.scrollIndicatorInsets = UIEdgeInsetsZero;
        sv.bounces = YES;
        sv.showsVerticalScrollIndicator = YES;
        sv.showsHorizontalScrollIndicator = NO;
    }

    [self registerKVO];
}

- (void)addScripts:(NSArray<NSString *> *)scripts
     injectionTime:(NSInteger)injectionTime
toUserContentController:(id)ucc {
    Class userScriptClass = NSClassFromString(@"WKUserScript");
    SEL initScriptSel = NSSelectorFromString(@"initWithSource:injectionTime:forMainFrameOnly:");
    SEL addScriptSel = NSSelectorFromString(@"addUserScript:");
    if (userScriptClass == Nil || ![ucc respondsToSelector:addScriptSel]) {
        return;
    }

    for (NSString *source in scripts) {
        if (source.length == 0) continue;
        id allocated = ((id (*)(id, SEL))objc_msgSend)((id)userScriptClass, @selector(alloc));
        if ([allocated respondsToSelector:initScriptSel]) {
            // forMainFrameOnly: NO ensures iframe video/input events are also observed cleanly.
            id scriptObj = ((id (*)(id, SEL, id, NSInteger, BOOL))objc_msgSend)(
                allocated,
                initScriptSel,
                source,
                injectionTime,
                NO
            );
            if (scriptObj != nil) {
                ((void (*)(id, SEL, id))objc_msgSend)(ucc, addScriptSel, scriptObj);
            }
        }
    }
}

- (void)registerKVO {
    if (self.kvoRegistered || self.wkWebView == nil) return;
    NSArray<NSString *> *keys = @[@"URL", @"title", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward"];
    for (NSString *key in keys) {
        @try {
            [self.wkWebView addObserver:self forKeyPath:key options:NSKeyValueObservingOptionNew context:kTVBPWebViewKVOContext];
        } @catch (__unused NSException *ex) {
            // Ignore any key missing on a specific tvOS WebKit version.
        }
    }
    self.kvoRegistered = YES;
}

- (void)unregisterKVO {
    if (!self.kvoRegistered || self.wkWebView == nil) return;
    NSArray<NSString *> *keys = @[@"URL", @"title", @"estimatedProgress", @"loading", @"canGoBack", @"canGoForward"];
    for (NSString *key in keys) {
        @try {
            [self.wkWebView removeObserver:self forKeyPath:key context:kTVBPWebViewKVOContext];
        } @catch (__unused NSException *ex) {
        }
    }
    self.kvoRegistered = NO;
}

- (void)teardown {
    if (self.tornDown) return;
    self.tornDown = YES;

    [self unregisterKVO];

    if (self.userContentController != nil) {
        SEL removeSel = NSSelectorFromString(@"removeScriptMessageHandlerForName:");
        if ([self.userContentController respondsToSelector:removeSel]) {
            for (NSString *channel in self.registeredChannels) {
                ((void (*)(id, SEL, id))objc_msgSend)(self.userContentController, removeSel, channel);
            }
        }
        self.userContentController = nil;
    }

    if (self.wkWebView != nil) {
        SEL stopSel = NSSelectorFromString(@"stopLoading");
        if ([self.wkWebView respondsToSelector:stopSel]) {
            ((void (*)(id, SEL))objc_msgSend)(self.wkWebView, stopSel);
        }
        SEL setNav = NSSelectorFromString(@"setNavigationDelegate:");
        if ([self.wkWebView respondsToSelector:setNav]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.wkWebView, setNav, nil);
        }
        SEL setUI = NSSelectorFromString(@"setUIDelegate:");
        if ([self.wkWebView respondsToSelector:setUI]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.wkWebView, setUI, nil);
        }
        [self.wkWebView removeFromSuperview];
        self.wkWebView = nil;
    }
    self.messageForwarder.target = nil;
    self.messageForwarder = nil;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (self.wkWebView != nil && !CGRectEqualToRect(self.wkWebView.frame, self.bounds)) {
        self.wkWebView.frame = self.bounds;
    }
}

#pragma mark - Properties

- (BOOL)isWebKitReady {
    return self.wkWebView != nil;
}

- (nullable UIScrollView *)webScrollView {
    if (self.wkWebView == nil) return nil;
    @try {
        id val = [self.wkWebView valueForKey:@"scrollView"];
        return [val isKindOfClass:[UIScrollView class]] ? (UIScrollView *)val : nil;
    } @catch (__unused NSException *ex) {
        return nil;
    }
}

- (nullable NSURL *)currentURL {
    if (self.wkWebView == nil) return nil;
    @try {
        id val = [self.wkWebView valueForKey:@"URL"];
        return [val isKindOfClass:[NSURL class]] ? (NSURL *)val : nil;
    } @catch (__unused NSException *ex) {
        return nil;
    }
}

- (nullable NSString *)currentTitle {
    if (self.wkWebView == nil) return nil;
    @try {
        id val = [self.wkWebView valueForKey:@"title"];
        return [val isKindOfClass:[NSString class]] ? (NSString *)val : nil;
    } @catch (__unused NSException *ex) {
        return nil;
    }
}

- (BOOL)isLoading {
    if (self.wkWebView == nil) return NO;
    @try {
        return [[self.wkWebView valueForKey:@"loading"] boolValue];
    } @catch (__unused NSException *ex) {
        return NO;
    }
}

- (double)estimatedProgress {
    if (self.wkWebView == nil) return 0.0;
    @try {
        return [[self.wkWebView valueForKey:@"estimatedProgress"] doubleValue];
    } @catch (__unused NSException *ex) {
        return 0.0;
    }
}

- (BOOL)canGoBack {
    if (self.wkWebView == nil) return NO;
    @try {
        return [[self.wkWebView valueForKey:@"canGoBack"] boolValue];
    } @catch (__unused NSException *ex) {
        return NO;
    }
}

- (BOOL)canGoForward {
    if (self.wkWebView == nil) return NO;
    @try {
        return [[self.wkWebView valueForKey:@"canGoForward"] boolValue];
    } @catch (__unused NSException *ex) {
        return NO;
    }
}

- (void)setCustomUserAgent:(NSString *)customUserAgent {
    _customUserAgent = [customUserAgent copy];
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"setCustomUserAgent:");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.wkWebView, sel, _customUserAgent);
    }
}

#pragma mark - Navigation Actions

- (void)loadURLRequest:(NSURLRequest *)request {
    if (self.wkWebView == nil || request == nil) return;
    SEL sel = NSSelectorFromString(@"loadRequest:");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((id (*)(id, SEL, id))objc_msgSend)(self.wkWebView, sel, request);
    }
}

- (void)loadHTMLString:(NSString *)html baseURL:(nullable NSURL *)baseURL {
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"loadHTMLString:baseURL:");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((id (*)(id, SEL, id, id))objc_msgSend)(self.wkWebView, sel, html ?: @"", baseURL);
    }
}

- (void)reloadPage {
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"reload");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((id (*)(id, SEL))objc_msgSend)(self.wkWebView, sel);
    }
}

- (void)stopLoadingPage {
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"stopLoading");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((void (*)(id, SEL))objc_msgSend)(self.wkWebView, sel);
    }
}

- (void)goBackPage {
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"goBack");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((id (*)(id, SEL))objc_msgSend)(self.wkWebView, sel);
    }
}

- (void)goForwardPage {
    if (self.wkWebView == nil) return;
    SEL sel = NSSelectorFromString(@"goForward");
    if ([self.wkWebView respondsToSelector:sel]) {
        ((id (*)(id, SEL))objc_msgSend)(self.wkWebView, sel);
    }
}

- (void)setPageZoomFactor:(double)zoomFactor {
    if (self.wkWebView == nil) return;
    double clamped = fmax(0.75, fmin(1.50, zoomFactor));
    SEL publicSel = NSSelectorFromString(@"setPageZoom:");
    SEL privateSel = NSSelectorFromString(@"_setPageZoomFactor:");
    if ([self.wkWebView respondsToSelector:publicSel]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(self.wkWebView, publicSel, (CGFloat)clamped);
    } else if ([self.wkWebView respondsToSelector:privateSel]) {
        ((void (*)(id, SEL, double))objc_msgSend)(self.wkWebView, privateSel, clamped);
    } else {
        NSString *js = [NSString stringWithFormat:@"document.documentElement.style.zoom='%.2f';", clamped];
        [self evaluateJavaScript:js completion:nil];
    }
}

- (void)evaluateJavaScript:(NSString *)script
                completion:(nullable void (^)(id _Nullable result, NSError * _Nullable error))completion {
    if (self.wkWebView == nil || script.length == 0) {
        if (completion != nil) {
            NSError *err = [NSError errorWithDomain:@"TVBPWebKitView"
                                               code:-1
                                           userInfo:@{NSLocalizedDescriptionKey: @"WKWebView is unavailable"}];
            completion(nil, err);
        }
        return;
    }

    SEL sel = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
    if (![self.wkWebView respondsToSelector:sel]) {
        if (completion != nil) {
            NSError *err = [NSError errorWithDomain:@"TVBPWebKitView"
                                               code:-2
                                           userInfo:@{NSLocalizedDescriptionKey: @"evaluateJavaScript selector unavailable"}];
            completion(nil, err);
        }
        return;
    }

    void (^handler)(id, NSError *) = ^(id result, NSError *error) {
        if (completion != nil) {
            completion(result, error);
        }
    };
    ((void (*)(id, SEL, id, void (^)(id, NSError *)))objc_msgSend)(self.wkWebView, sel, script, handler);
}

#pragma mark - KVO

- (void)observeValueForKeyPath:(NSString *)keyPath
                      ofObject:(id)object
                        change:(NSDictionary<NSKeyValueChangeKey, id> *)change
                       context:(void *)context {
    if (context != kTVBPWebViewKVOContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }

    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didUpdateProgress:loading:canGoBack:canGoForward:url:title:)]) {
        [self.delegate tvbpWebView:self
                 didUpdateProgress:self.estimatedProgress
                           loading:self.isLoading
                         canGoBack:self.canGoBack
                      canGoForward:self.canGoForward
                               url:self.currentURL
                             title:self.currentTitle];
    }
}

#pragma mark - Script Message Forwarding

- (void)handleScriptMessageFromController:(__unused id)controller message:(id)message {
    if (message == nil) return;
    NSString *name = nil;
    id body = nil;
    @try {
        name = [message valueForKey:@"name"];
        body = [message valueForKey:@"body"];
    } @catch (__unused NSException *ex) {
        return;
    }
    if (name.length > 0 && body != nil && [self.delegate respondsToSelector:@selector(tvbpWebView:didReceiveScriptMessage:body:)]) {
        [self.delegate tvbpWebView:self didReceiveScriptMessage:name body:body];
    }
}

#pragma mark - WKNavigationDelegate (Dynamic Runtime Conformance)

- (void)webView:(__unused id)webView didStartProvisionalNavigation:(__unused id)navigation {
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didStartNavigationWithURL:)]) {
        [self.delegate tvbpWebView:self didStartNavigationWithURL:self.currentURL];
    }
}

- (void)webView:(__unused id)webView didCommitNavigation:(__unused id)navigation {
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didCommitNavigationWithURL:)]) {
        [self.delegate tvbpWebView:self didCommitNavigationWithURL:self.currentURL];
    }
}

- (void)webView:(__unused id)webView didFinishNavigation:(__unused id)navigation {
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didFinishNavigationWithURL:title:)]) {
        [self.delegate tvbpWebView:self didFinishNavigationWithURL:self.currentURL title:self.currentTitle];
    }
}

- (void)webView:(__unused id)webView didFailProvisionalNavigation:(__unused id)navigation withError:(NSError *)error {
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didFailNavigationWithError:isProvisional:)]) {
        [self.delegate tvbpWebView:self didFailNavigationWithError:error isProvisional:YES];
    }
}

- (void)webView:(__unused id)webView didFailNavigation:(__unused id)navigation withError:(NSError *)error {
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didFailNavigationWithError:isProvisional:)]) {
        [self.delegate tvbpWebView:self didFailNavigationWithError:error isProvisional:NO];
    }
}

- (void)webViewWebContentProcessDidTerminate:(__unused id)webView {
    if ([self.delegate respondsToSelector:@selector(tvbpWebViewWebContentProcessDidTerminate:)]) {
        [self.delegate tvbpWebViewWebContentProcessDidTerminate:self];
    }
}

- (void)webView:(__unused id)webView
decidePolicyForNavigationAction:(id)navigationAction
                decisionHandler:(void (^)(NSInteger policy))decisionHandler {
    if (decisionHandler == nil) return;

    NSURL *url = nil;
    BOOL isMainFrame = YES;

    SEL reqSel = NSSelectorFromString(@"request");
    if ([navigationAction respondsToSelector:reqSel]) {
        NSURLRequest *req = ((id (*)(id, SEL))objc_msgSend)(navigationAction, reqSel);
        url = req.URL;
    }

    SEL targetFrameSel = NSSelectorFromString(@"targetFrame");
    if ([navigationAction respondsToSelector:targetFrameSel]) {
        id targetFrame = ((id (*)(id, SEL))objc_msgSend)(navigationAction, targetFrameSel);
        if (targetFrame == nil) {
            // target="_blank" link: open in a new tab instead of silently dropping.
            if (url != nil && [self.delegate respondsToSelector:@selector(tvbpWebView:didRequestNewTabWithURL:)]) {
                [self.delegate tvbpWebView:self didRequestNewTabWithURL:url];
                decisionHandler(0);
                return;
            }
        } else {
            SEL mainFrameSel = NSSelectorFromString(@"isMainFrame");
            if ([targetFrame respondsToSelector:mainFrameSel]) {
                isMainFrame = ((BOOL (*)(id, SEL))objc_msgSend)(targetFrame, mainFrameSel);
            }
        }
    }

    BOOL allow = YES;
    if (url != nil && [self.delegate respondsToSelector:@selector(tvbpWebView:shouldAllowNavigationToURL:isMainFrame:)]) {
        allow = [self.delegate tvbpWebView:self shouldAllowNavigationToURL:url isMainFrame:isMainFrame];
    }
    decisionHandler(allow ? 1 : 0);
}

#pragma mark - WKUIDelegate (Dynamic Runtime Conformance)

- (nullable id)webView:(__unused id)webView
createWebViewWithConfiguration:(__unused id)configuration
           forNavigationAction:(id)navigationAction
                windowFeatures:(__unused id)windowFeatures {
    SEL reqSel = NSSelectorFromString(@"request");
    if ([navigationAction respondsToSelector:reqSel]) {
        NSURLRequest *req = ((id (*)(id, SEL))objc_msgSend)(navigationAction, reqSel);
        if (req.URL != nil && [self.delegate respondsToSelector:@selector(tvbpWebView:didRequestNewTabWithURL:)]) {
            [self.delegate tvbpWebView:self didRequestNewTabWithURL:req.URL];
        }
    }
    return nil;
}

- (void)webView:(__unused id)webView
runJavaScriptAlertPanelWithMessage:(NSString *)message
                  initiatedByFrame:(__unused id)frame
                 completionHandler:(void (^)(void))completionHandler {
    TVBPCompletionGuard *guard = [TVBPCompletionGuard guardWithFallback:^{
        if (completionHandler != nil) completionHandler();
    }];
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didRequestJavaScriptAlert:completion:)]) {
        [self.delegate tvbpWebView:self didRequestJavaScriptAlert:message ?: @"" completion:^{
            [guard fulfill];
            if (completionHandler != nil) completionHandler();
        }];
    } else {
        [guard fulfill];
        if (completionHandler != nil) completionHandler();
    }
}

- (void)webView:(__unused id)webView
runJavaScriptConfirmPanelWithMessage:(NSString *)message
                    initiatedByFrame:(__unused id)frame
                   completionHandler:(void (^)(BOOL result))completionHandler {
    TVBPCompletionGuard *guard = [TVBPCompletionGuard guardWithFallback:^{
        if (completionHandler != nil) completionHandler(NO);
    }];
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didRequestJavaScriptConfirm:completion:)]) {
        [self.delegate tvbpWebView:self didRequestJavaScriptConfirm:message ?: @"" completion:^(BOOL confirmed) {
            [guard fulfill];
            if (completionHandler != nil) completionHandler(confirmed);
        }];
    } else {
        [guard fulfill];
        if (completionHandler != nil) completionHandler(NO);
    }
}

- (void)webView:(__unused id)webView
runJavaScriptTextInputPanelWithPrompt:(NSString *)prompt
                          defaultText:(nullable NSString *)defaultText
                     initiatedByFrame:(__unused id)frame
                    completionHandler:(void (^)(NSString * _Nullable result))completionHandler {
    TVBPCompletionGuard *guard = [TVBPCompletionGuard guardWithFallback:^{
        if (completionHandler != nil) completionHandler(nil);
    }];
    if ([self.delegate respondsToSelector:@selector(tvbpWebView:didRequestJavaScriptPrompt:defaultText:completion:)]) {
        [self.delegate tvbpWebView:self
        didRequestJavaScriptPrompt:prompt ?: @""
                       defaultText:defaultText
                        completion:^(NSString * _Nullable result) {
            [guard fulfill];
            if (completionHandler != nil) completionHandler(result);
        }];
    } else {
        [guard fulfill];
        if (completionHandler != nil) completionHandler(nil);
    }
}

#pragma mark - Cookies & Storage

+ (void)fetchAllCookiesWithCompletion:(void (^)(NSArray<NSHTTPCookie *> *cookies))completion {
    if (completion == nil) return;
    id store = TVBPDefaultWebsiteDataStore();
    SEL cookieStoreSel = NSSelectorFromString(@"httpCookieStore");
    if (store == nil || ![store respondsToSelector:cookieStoreSel]) {
        completion(@[]);
        return;
    }
    id cookieStore = ((id (*)(id, SEL))objc_msgSend)(store, cookieStoreSel);
    SEL getAllSel = NSSelectorFromString(@"getAllCookies:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:getAllSel]) {
        completion(@[]);
        return;
    }
    ((void (*)(id, SEL, void (^)(NSArray<NSHTTPCookie *> *)))objc_msgSend)(cookieStore, getAllSel, ^(NSArray<NSHTTPCookie *> *cookies) {
        completion(cookies ?: @[]);
    });
}

+ (void)clearAllWebsiteDataWithCompletion:(nullable void (^)(void))completion {
    id store = TVBPDefaultWebsiteDataStore();
    Class storeClass = NSClassFromString(@"WKWebsiteDataStore");
    SEL allTypesSel = NSSelectorFromString(@"allWebsiteDataTypes");
    SEL removeSel = NSSelectorFromString(@"removeDataOfTypes:modifiedSince:completionHandler:");
    if (store == nil || storeClass == Nil || ![storeClass respondsToSelector:allTypesSel] || ![store respondsToSelector:removeSel]) {
        if (completion != nil) completion();
        return;
    }
    NSSet<NSString *> *types = ((id (*)(id, SEL))objc_msgSend)((id)storeClass, allTypesSel);
    ((void (*)(id, SEL, id, id, void (^)(void)))objc_msgSend)(store, removeSel, types, [NSDate distantPast], ^{
        if (completion != nil) completion();
    });
}

+ (void)clearAllCookiesWithCompletion:(nullable void (^)(void))completion {
    id store = TVBPDefaultWebsiteDataStore();
    SEL removeSel = NSSelectorFromString(@"removeDataOfTypes:modifiedSince:completionHandler:");
    if (store == nil || ![store respondsToSelector:removeSel]) {
        if (completion != nil) completion();
        return;
    }
    NSSet<NSString *> *cookieTypes = [NSSet setWithObject:@"WKWebsiteDataTypeCookies"];
    ((void (*)(id, SEL, id, id, void (^)(void)))objc_msgSend)(store, removeSel, cookieTypes, [NSDate distantPast], ^{
        if (completion != nil) completion();
    });
}

@end
