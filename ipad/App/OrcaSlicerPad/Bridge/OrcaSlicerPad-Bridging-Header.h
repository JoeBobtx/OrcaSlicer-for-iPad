// Exposes the round-2 contract (Core/Bridge/include/OrcaCore.h, owned by r2-core) to Swift.
// OrcaCore.h forward-declares CAMetalLayer and MTLDevice; Swift needs the full types.
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import "OrcaCore.h"
