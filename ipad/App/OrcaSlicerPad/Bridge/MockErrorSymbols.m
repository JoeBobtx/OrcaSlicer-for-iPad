// Mock builds (ORCA_CORE=0) do not link OrcaCore.xcframework, which defines these constants.
// Swift still needs them for OCError / OCErrorDomain, so the mock defines them here.
#import "OrcaCore.h"

#if !ORCA_CORE
NSErrorDomain const OCErrorDomain = @"OCErrorDomain";
NSString * const OCErrorCxxTypeKey = @"OCErrorCxxType";
NSString * const OCErrorCommandKey = @"OCErrorCommand";
#endif
