#import <Cordova/CDVPlugin.h>
#import <WebKit/WebKit.h>

@interface UaePassMobile : CDVPlugin <WKNavigationDelegate>
@property (nonatomic, strong) NSString *callbackId;
@property (nonatomic, strong) NSString *prodScheme;
@property (nonatomic, strong) NSString *targetScheme;
@property (nonatomic, strong) NSString *redirectScheme;
@property (nonatomic, strong) NSString *resumePath;
@property (nonatomic, strong) UIViewController *authVC;
@property (nonatomic, strong) WKWebView *webView;
@end

@implementation UaePassMobile

#pragma mark - Public commands

- (void)start:(CDVInvokedUrlCommand *)command {
    NSDictionary *cfg = command.arguments[0];
    self.callbackId     = command.callbackId;
    self.prodScheme     = cfg[@"prodScheme"]     ?: @"uaepass://";
    self.targetScheme   = cfg[@"targetScheme"]   ?: @"uaepassstg://";
    self.redirectScheme = cfg[@"redirectScheme"];   // e.g. com.outsystemsenterprise.mictst.MIC://
    self.resumePath     = cfg[@"resumePath"]     ?: @"uaepass_resume";
    NSString *authUrl   = cfg[@"authUrl"];

    dispatch_async(dispatch_get_main_queue(), ^{
        [self presentWebViewLoading:authUrl];
    });
}

- (void)resume:(CDVInvokedUrlCommand *)command {
    // Reuse the callbackId from start() so the code returns on the original promise.
    // If your app was killed while backgrounded you may need to re-issue start() state;
    // here we just load the mobileWaiting URL in a webview sharing the default cookie store.
    NSString *mobileWaiting = command.arguments[0];
    if (command.callbackId) { self.callbackId = command.callbackId; }

    dispatch_async(dispatch_get_main_queue(), ^{
        [self presentWebViewLoading:mobileWaiting];
    });
}

#pragma mark - Webview

- (void)presentWebViewLoading:(NSString *)urlString {
    WKWebViewConfiguration *conf = [[WKWebViewConfiguration alloc] init];
    // Default persistent data store => cookies (IdP session) survive across
    // start() -> app backgrounded -> resume() in a fresh webview.
    conf.websiteDataStore = [WKWebsiteDataStore defaultDataStore];

    self.webView = [[WKWebView alloc] initWithFrame:UIScreen.mainScreen.bounds configuration:conf];
    self.webView.navigationDelegate = self;

    self.authVC = [[UIViewController alloc] init];
    self.authVC.view = self.webView;

    // Simple close affordance
    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"Cancel" forState:UIControlStateNormal];
    close.frame = CGRectMake(16, 48, 80, 32);
    [close addTarget:self action:@selector(userCancelled) forControlEvents:UIControlEventTouchUpInside];
    [self.webView addSubview:close];

    UIViewController *top = [self topViewController];
    self.authVC.modalPresentationStyle = UIModalPresentationFullScreen;
    [top presentViewController:self.authVC animated:YES completion:nil];

    [self.webView loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:urlString]]];
}

- (void)webView:(WKWebView *)webView
    decidePolicyForNavigationAction:(WKNavigationAction *)navigationAction
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decisionHandler {

    NSString *url = navigationAction.request.URL.absoluteString;
    NSLog(@"[UaePass] nav -> %@", url);  // watch this in Console to see the real payload

    // ---- 1) Outbound handoff to the UAE PASS app ----
    if ([url.lowercaseString hasPrefix:self.prodScheme.lowercaseString]) {
        NSString *rewritten = [self rewriteHandoff:url];
        NSURL *appUrl = [NSURL URLWithString:rewritten];
        [[UIApplication sharedApplication] openURL:appUrl options:@{} completionHandler:^(BOOL ok) {
            if (!ok) { [self finishWithError:@"Could not open UAE PASS app (installed? scheme whitelisted?)"]; }
        }];
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    // ---- 2) Final redirect back to your redirect_uri with the code ----
    if (self.redirectScheme.length && [url hasPrefix:self.redirectScheme]) {
        NSString *code  = [self queryValue:@"code"  from:url];
        NSString *error = [self queryValue:@"error" from:url];
        if (code.length)      { [self finishWithCode:code]; }
        else                  { [self finishWithError:error.length ? error : @"No code in redirect"]; }
        decisionHandler(WKNavigationActionPolicyCancel);
        return;
    }

    decisionHandler(WKNavigationActionPolicyAllow);
}

#pragma mark - Rewrite

/**
 * Turn the incoming
 *   uaepass://<host/path>?successurl=<A>&failureurl=<B>
 * into
 *   uaepassstg://<host/path>?successurl=<redirectScheme>MIC/<resumePath>?url=<enc A>
 *                            &failureurl=<redirectScheme>MIC/<resumePath>?url=<enc B>
 *
 * NOTE: UAE PASS sends successurl/failureurl values UNENCODED (nested ?...&...),
 * so we split on the &failureurl= boundary rather than URL-parsing. Adjust the
 * boundary/casing here against the exact payload you see in the NSLog above.
 */
- (NSString *)rewriteHandoff:(NSString *)url {
    // a) swap only the leading scheme, never the *.uaepass.ae domains later on
    NSString *body = [url substringFromIndex:self.prodScheme.length];
    NSString *out  = [self.targetScheme stringByAppendingString:body];

    // b) locate the two callbacks (case-insensitive keys)
    NSString *lower = out.lowercaseString;
    NSRange sRange = [lower rangeOfString:@"successurl="];
    NSRange fRange = [lower rangeOfString:@"failureurl="];
    if (sRange.location == NSNotFound || fRange.location == NSNotFound) {
        NSLog(@"[UaePass] callbacks not found - launching scheme-swapped URL as-is");
        return out;  // still tries the staging app; return trip may not route back
    }

    NSUInteger sValStart = sRange.location + sRange.length;
    // successurl value runs until the "&failureurl=" that precedes fRange
    NSRange ampBeforeF = [lower rangeOfString:@"&failureurl=" options:0
                                        range:NSMakeRange(sValStart, fRange.location - sValStart + 1)];
    NSUInteger sValEnd = (ampBeforeF.location != NSNotFound) ? ampBeforeF.location : fRange.location - 1;
    NSString *successVal = [out substringWithRange:NSMakeRange(sValStart, sValEnd - sValStart)];

    NSUInteger fValStart = fRange.location + fRange.length;
    NSString *failureVal = [out substringFromIndex:fValStart];

    NSString *wrappedSuccess = [self wrap:successVal];
    NSString *wrappedFailure = [self wrap:failureVal];

    NSString *head = [out substringToIndex:sRange.location]; // up to "successurl="
    return [NSString stringWithFormat:@"%@successurl=%@&failureurl=%@",
            head, wrappedSuccess, wrappedFailure];
}

- (NSString *)wrap:(NSString *)original {
    NSString *enc = [original stringByAddingPercentEncodingWithAllowedCharacters:
                     [NSCharacterSet alphanumericCharacterSet]];
    // redirectScheme already ends with "://" e.g. com.outsystemsenterprise.mictst.MIC://
    return [NSString stringWithFormat:@"%@MIC/%@?url=%@", self.redirectScheme, self.resumePath, enc];
}

#pragma mark - Helpers

- (NSString *)queryValue:(NSString *)key from:(NSString *)url {
    NSURLComponents *c = [NSURLComponents componentsWithString:url];
    for (NSURLQueryItem *item in c.queryItems) {
        if ([item.name isEqualToString:key]) return item.value;
    }
    return nil;
}

- (void)finishWithCode:(NSString *)code {
    CDVPluginResult *r = [CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsString:code];
    [self.commandDelegate sendPluginResult:r callbackId:self.callbackId];
    [self dismiss];
}

- (void)finishWithError:(NSString *)msg {
    CDVPluginResult *r = [CDVPluginResult resultWithStatus:CDVCommandStatus_ERROR messageAsString:msg];
    [self.commandDelegate sendPluginResult:r callbackId:self.callbackId];
    [self dismiss];
}

- (void)userCancelled { [self finishWithError:@"cancelled"]; }

- (void)dismiss {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.authVC dismissViewControllerAnimated:YES completion:nil];
        self.authVC = nil; self.webView = nil;
    });
}

- (UIViewController *)topViewController {
    UIViewController *root = UIApplication.sharedApplication.keyWindow.rootViewController;
    while (root.presentedViewController) { root = root.presentedViewController; }
    return root;
}

@end
