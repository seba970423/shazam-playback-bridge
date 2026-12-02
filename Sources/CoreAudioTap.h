#import <CoreAudio/CoreAudio.h>

OSStatus CreateBridgePlaybackTap(AudioObjectID excludedProcess, CFStringRef _Nonnull outputUID,
                                 AudioObjectID * _Nonnull tapID) API_AVAILABLE(macos(14.2));
