#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class TVBPWebKitView;

@protocol TVBPWebKitViewDelegate <NSObject>
@optional
- (BOOL)tvbpWebView:(TVBPWebKitView *)webView
shouldAllowNavigationToURL:(NSURL *)url
        isMainFrame:(BOOL)isMainFrame
    NS_SWIFT_NAME(tvbpWebView(_:shouldAllowNavigationTo:isMainFrame:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didRequestNewTabWithURL:(NSURL *)url
    NS_SWIFT_NAME(tvbpWebView(_:didRequestNewTabWith:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didStartNavigationWithURL:(nullable NSURL *)url
    NS_SWIFT_NAME(tvbpWebView(_:didStartNavigationWith:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didCommitNavigationWithURL:(nullable NSURL *)url
    NS_SWIFT_NAME(tvbpWebView(_:didCommitNavigationWith:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didFinishNavigationWithURL:(nullable NSURL *)url
              title:(nullable NSString *)title
    NS_SWIFT_NAME(tvbpWebView(_:didFinishNavigationWith:title:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didFailNavigationWithError:(NSError *)error
      isProvisional:(BOOL)isProvisional
    NS_SWIFT_NAME(tvbpWebView(_:didFailNavigationWithError:isProvisional:));
- (void)tvbpWebViewWebContentProcessDidTerminate:(TVBPWebKitView *)webView
    NS_SWIFT_NAME(tvbpWebViewWebContentProcessDidTerminate(_:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didUpdateProgress:(double)progress
            loading:(BOOL)loading
          canGoBack:(BOOL)canGoBack
       canGoForward:(BOOL)canGoForward
                url:(nullable NSURL *)url
              title:(nullable NSString *)title
    NS_SWIFT_NAME(tvbpWebView(_:didUpdateProgress:loading:canGoBack:canGoForward:url:title:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didReceiveScriptMessage:(NSString *)channelName
               body:(id)body
    NS_SWIFT_NAME(tvbpWebView(_:didReceiveScriptMessage:body:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didRequestJavaScriptAlert:(NSString *)message
         completion:(void (^)(void))completion
    NS_SWIFT_NAME(tvbpWebView(_:didRequestJavaScriptAlert:completion:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didRequestJavaScriptConfirm:(NSString *)message
         completion:(void (^)(BOOL confirmed))completion
    NS_SWIFT_NAME(tvbpWebView(_:didRequestJavaScriptConfirm:completion:));
- (void)tvbpWebView:(TVBPWebKitView *)webView
didRequestJavaScriptPrompt:(NSString *)prompt
        defaultText:(nullable NSString *)defaultText
         completion:(void (^)(NSString * _Nullable result))completion
    NS_SWIFT_NAME(tvbpWebView(_:didRequestJavaScriptPrompt:defaultText:completion:));
@end

@interface TVBPWebKitRuntimeInfo : NSObject
@property (nonatomic, readonly) BOOL available;
@property (nonatomic, copy, readonly) NSString *loadedFrameworkPath;
@property (nonatomic, copy, readonly) NSArray<NSString *> *enabledMediaFlags;
@property (nonatomic, copy, readonly) NSString *diagnosticSummary;
@end

@interface TVBPWebKitView : UIView

@property (nonatomic, weak, nullable) id<TVBPWebKitViewDelegate> delegate;
@property (nonatomic, readonly) BOOL isWebKitReady;
@property (nonatomic, readonly, nullable) UIScrollView *webScrollView;
@property (nonatomic, readonly, nullable) NSURL *currentURL;
@property (nonatomic, readonly, nullable) NSString *currentTitle;
@property (nonatomic, readonly) BOOL isLoading;
@property (nonatomic, readonly) double estimatedProgress;
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
@property (nonatomic, copy, nullable) NSString *customUserAgent;

+ (TVBPWebKitRuntimeInfo *)runtimeInfo;

- (instancetype)initWithUserAgent:(NSString *)userAgent
             documentStartScripts:(NSArray<NSString *> *)documentStartScripts
               documentEndScripts:(NSArray<NSString *> *)documentEndScripts
                  messageChannels:(NSArray<NSString *> *)messageChannels;

- (void)loadURLRequest:(NSURLRequest *)request NS_SWIFT_NAME(loadURLRequest(_:));
- (void)loadHTMLString:(NSString *)html baseURL:(nullable NSURL *)baseURL;
- (void)reloadPage;
- (void)stopLoadingPage;
- (void)goBackPage;
- (void)goForwardPage;
- (void)setPageZoomFactor:(double)zoomFactor;

/// Always asynchronous; never spins nested run loops on tvOS.
- (void)evaluateJavaScript:(NSString *)script
                completion:(nullable void (^)(id _Nullable result, NSError * _Nullable error))completion
    NS_SWIFT_DISABLE_ASYNC;

- (void)teardown;

+ (void)fetchAllCookiesWithCompletion:(void (^)(NSArray<NSHTTPCookie *> *cookies))completion
    NS_SWIFT_NAME(fetchAllCookies(completion:));
+ (void)clearAllWebsiteDataWithCompletion:(nullable void (^)(void))completion
    NS_SWIFT_NAME(clearAllWebsiteData(completion:));
+ (void)clearAllCookiesWithCompletion:(nullable void (^)(void))completion
    NS_SWIFT_NAME(clearAllCookies(completion:));

@end

NS_ASSUME_NONNULL_END
