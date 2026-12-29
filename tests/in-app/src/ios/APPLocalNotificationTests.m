#import "APPLocalNotificationTests.h"

@implementation APPLocalNotificationTests

/**
 * The LN_TESTS launch environment variable. It is missing if a notification started the app,
 * the page then gets the last one with started: false.
 */
- (void) config:(CDVInvokedUrlCommand*)command
{
    NSString* config = NSProcessInfo.processInfo.environment[@"LN_TESTS"];
    if (config) [NSUserDefaults.standardUserDefaults setObject:config forKey:@"LN_TESTS"];
    NSDictionary* message = @{ @"started": @(config != nil),
                               @"config": [NSUserDefaults.standardUserDefaults stringForKey:@"LN_TESTS"] ?: NSNull.null };
    [self.commandDelegate sendPluginResult:[CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsDictionary:message]
                                callbackId:command.callbackId];
}

/** POST args[1] (JSON string) to args[0]. Native, because the https page may not call an http server. */
- (void) report:(CDVInvokedUrlCommand*)command
{
    NSMutableURLRequest* request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:command.arguments[0]]];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [command.arguments[1] dataUsingEncoding:NSUTF8StringEncoding];
    [[NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData* data, NSURLResponse* response, NSError* error) {
        CDVPluginResult* result = error ? [CDVPluginResult resultWithStatus:CDVCommandStatus_ERROR messageAsString:error.description]
                                        : [CDVPluginResult resultWithStatus:CDVCommandStatus_OK];
        [self.commandDelegate sendPluginResult:result callbackId:command.callbackId];
    }] resume];
}

@end
