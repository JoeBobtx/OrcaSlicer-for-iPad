// Link check for OrcaCore: references the bridge so every symbol the core needs must resolve.
#import <Foundation/Foundation.h>
#import "OrcaCore.h"
int main(int argc, char **argv)
{
    @autoreleasepool {
        NSError *error = nil;
        id<OCEngine> engine = argc > 3 ? [OCCore engineWithResources:@(argv[1]) data:@(argv[2]) language:@"en" error:&error] : nil;
        return engine ? 0 : 1;
    }
}
