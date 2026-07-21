#import <AppKit/AppKit.h>
#import <AudioToolbox/AUCocoaUIView.h>
#import <AudioToolbox/AudioToolbox.h>

#include <cmath>
#include <iostream>

@protocol VIZRTestResizeTarget <NSObject>
- (void)requestEditorSize:(NSSize)size;
@end

namespace
{
constexpr AudioUnitPropertyID kUserLabelProperty = 7002;

int fail (const char* message)
{
    std::cerr << "FAIL: " << message << '\n';
    return 1;
}

AudioUnit openUnit (OSType type, OSType subtype)
{
    AudioComponentDescription description {};
    description.componentType = type;
    description.componentSubType = subtype;
    description.componentManufacturer = 'VIZR';
    const auto component = AudioComponentFindNext (nullptr, &description);
    AudioUnit unit = nullptr;
    if (component != nullptr)
        AudioComponentInstanceNew (component, &unit);
    return unit;
}

NSView* createView (AudioUnit unit, NSSize preferredSize)
{
    UInt32 size = sizeof (AudioUnitCocoaViewInfo);
    AudioUnitCocoaViewInfo info {};
    if (AudioUnitGetProperty (unit, kAudioUnitProperty_CocoaUI, kAudioUnitScope_Global,
                              0, &info, &size) != noErr)
        return nil;

    NSURL* bundleURL = CFBridgingRelease (info.mCocoaAUViewBundleLocation);
    NSString* className = CFBridgingRelease (info.mCocoaAUViewClass[0]);
    NSBundle* bundle = [NSBundle bundleWithURL:bundleURL];
    if (![bundle load])
        return nil;
    Class factoryClass = NSClassFromString (className);
    id<AUCocoaUIBase> factory = [[factoryClass alloc] init];
    return [factory uiViewForAudioUnit:unit withSize:preferredSize];
}
}

int main()
{
    @autoreleasepool
    {
        [NSApplication sharedApplication];

        AudioUnit audioTap = openUnit (kAudioUnitType_Effect, 'VZAS');
        AudioUnit midiTap = openUnit (kAudioUnitType_MIDIProcessor, 'VZMS');
        AudioUnit studio = openUnit (kAudioUnitType_Effect, 'VZVS');
        if (audioTap == nullptr || midiTap == nullptr || studio == nullptr)
            return fail ("The installed Visualizer 2.0.4 Audio Units could not be opened.");

        CFStringRef customName = CFSTR("Named MIDI Tap");
        if (AudioUnitSetProperty (midiTap, kUserLabelProperty, kAudioUnitScope_Global,
                                  0, &customName, sizeof (customName)) != noErr)
            return fail ("The MIDI tap rejected its custom instance name.");
        CFStringRef readName = nullptr;
        UInt32 nameSize = sizeof (readName);
        if (AudioUnitGetProperty (midiTap, kUserLabelProperty, kAudioUnitScope_Global,
                                  0, &readName, &nameSize) != noErr || readName == nullptr
            || CFStringCompare (readName, customName, 0) != kCFCompareEqualTo)
            return fail ("The MIDI tap did not publish its custom instance name.");
        CFRelease (readName);

        NSView* tapView = createView (audioTap, NSMakeSize (1600.0, 1200.0));
        if (tapView == nil || std::abs (NSWidth (tapView.frame) - 420.0) > 0.5
            || std::abs (NSHeight (tapView.frame) - 64.0) > 0.5)
            return fail ("A tap inherited Studio's large editor size instead of using its compact name row.");

        NSView* studioView = createView (studio, NSMakeSize (1200.0, 920.0));
        if (studioView == nil)
            return fail ("Visualizer Studio did not create its Cocoa editor.");
        NSWindow* window = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 1200, 920)
                                                       styleMask:NSWindowStyleMaskTitled
                                                         backing:NSBackingStoreBuffered
                                                           defer:NO];
        window.contentView = studioView;
        [(id<VIZRTestResizeTarget>) studioView requestEditorSize:NSMakeSize (1050.0, 760.0)];
        if (std::abs (window.contentView.frame.size.width - 1050.0) > 1.0
            || std::abs (window.contentView.frame.size.height - 760.0) > 1.0
            || (window.styleMask & NSWindowStyleMaskResizable) == 0)
            return fail ("Visualizer Studio did not resize its host window and editor together.");

        AudioComponentInstanceDispose (studio);
        AudioComponentInstanceDispose (midiTap);
        AudioComponentInstanceDispose (audioTap);
        std::cout << "Visualizer naming, compact tap UI, and resize host tests passed\n";
    }
    return 0;
}
