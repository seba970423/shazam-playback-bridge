#import "CoreAudioTap.h"
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <Foundation/Foundation.h>

OSStatus CreateBridgePlaybackTap(AudioObjectID excludedProcess, CFStringRef outputUID,
                                 AudioObjectID *tapID) {
    // The Swift device-specific initializer can be missing on Sonoma. Resolve
    // the class only when using the tap, then configure it with its properties.
    Class tapClass = NSClassFromString(@"CATapDescription");
    CATapDescription *description = [[tapClass alloc] init];
    if (description == nil) {
        return kAudioHardwareUnsupportedOperationError;
    }
    description.name = @"Shazam Playback Bridge";
    description.processes = @[@(excludedProcess)];
    description.exclusive = YES;
    description.mixdown = NO;
    description.deviceUID = (__bridge NSString *)outputUID;
    description.stream = @0;
    description.privateTap = YES;
    description.muteBehavior = CATapUnmuted;

    return AudioHardwareCreateProcessTap(description, tapID);
}
