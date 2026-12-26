#import "ObjCExceptionCatcher.h"

BOOL LSRunCatchingObjCException(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable error) {
    @try {
        block();
        return YES;
    } @catch (NSException *exception) {
        if (error != NULL) {
            NSString *message = exception.reason ?: exception.name;
            NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
            if (message != nil) {
                userInfo[NSLocalizedDescriptionKey] = message;
            }
            if (exception.name != nil) {
                userInfo[@"exceptionName"] = exception.name;
            }
            *error = [NSError errorWithDomain:@"com.dopishi.objcException" code:1 userInfo:userInfo];
        }
        return NO;
    }
}
