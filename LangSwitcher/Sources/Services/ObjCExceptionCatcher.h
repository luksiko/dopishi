#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL LSRunCatchingObjCException(void (NS_NOESCAPE ^block)(void), NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
