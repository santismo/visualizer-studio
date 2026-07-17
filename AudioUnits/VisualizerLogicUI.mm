#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AUCocoaUIView.h>

#include "LogicSourceRegistry.h"

#include <algorithm>
#include <cmath>

namespace {

NSColor* VIZRNeonColor(NSUInteger index, CGFloat hueOffset)
{
	const CGFloat hue = std::fmod(hueOffset + 0.52 + static_cast<CGFloat>(index) * 0.137, 1.0);
	return [NSColor colorWithHue:hue saturation:0.84 brightness:0.98 alpha:1.0];
}

NSString* VIZRSourceName(const visualizer::logic::SourceSnapshot& source)
{
	const auto end = std::find(source.label.begin(), source.label.end(), '\0');
	const auto length = static_cast<NSUInteger>(std::distance(source.label.begin(), end));
	if (length == 0) {
		return source.type == static_cast<std::uint32_t>(visualizer::logic::SignalType::MIDI) ? @"MIDI Source" : @"Audio Source";
	}
	NSString* name = [[NSString alloc] initWithBytes:source.label.data() length:length encoding:NSUTF8StringEncoding];
	return name ?: @"Logic Source";
}

void VIZRDrawText(NSString* text, NSRect rect, NSFont* font, NSColor* color, NSTextAlignment alignment = NSTextAlignmentLeft)
{
	NSMutableParagraphStyle* paragraph = [[NSMutableParagraphStyle alloc] init];
	paragraph.alignment = alignment;
	[text drawInRect:rect withAttributes:@{
		NSFontAttributeName: font,
		NSForegroundColorAttributeName: color,
		NSParagraphStyleAttributeName: paragraph,
	}];
}

} // namespace

@interface VIZRVisualizerView : NSView
@property(nonatomic) AudioUnit audioUnit;
@property(nonatomic, strong) NSTimer* refreshTimer;
@property(nonatomic, strong) NSSegmentedControl* styleControl;
@property(nonatomic, strong) NSButton* labelsButton;
@property(nonatomic, strong) NSButton* randomButton;
@property(nonatomic) CGFloat hueOffset;
@property(nonatomic) CFTimeInterval startTime;
@end

@implementation VIZRVisualizerView

- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)audioUnit
{
	self = [super initWithFrame:frame];
	if (self == nil) { return nil; }
	_audioUnit = audioUnit;
	_hueOffset = 0.0;
	_startTime = CACurrentMediaTime();
	self.wantsLayer = YES;
	self.layer.backgroundColor = [NSColor blackColor].CGColor;

	_styleControl = [[NSSegmentedControl alloc] initWithFrame:NSZeroRect];
	_styleControl.segmentCount = 3;
	[_styleControl setLabel:@"Spectrum" forSegment:0];
	[_styleControl setLabel:@"Orbit" forSegment:1];
	[_styleControl setLabel:@"Grid" forSegment:2];
	_styleControl.selectedSegment = 0;
	_styleControl.trackingMode = NSSegmentSwitchTrackingSelectOne;
	_styleControl.target = self;
	_styleControl.action = @selector(changeStyle:);
	[self addSubview:_styleControl];

	_labelsButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_labelsButton.title = @"Labels";
	_labelsButton.buttonType = NSButtonTypeSwitch;
	_labelsButton.state = NSControlStateValueOn;
	_labelsButton.target = self;
	_labelsButton.action = @selector(changeStyle:);
	[self addSubview:_labelsButton];

	_randomButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_randomButton.title = @"Randomize";
	_randomButton.bezelStyle = NSBezelStyleTexturedRounded;
	_randomButton.target = self;
	_randomButton.action = @selector(randomize:);
	[self addSubview:_randomButton];

	__weak VIZRVisualizerView* weakSelf = self;
	_refreshTimer = [NSTimer scheduledTimerWithTimeInterval:(1.0 / 30.0) repeats:YES block:^(NSTimer* _) {
		[weakSelf setNeedsDisplay:YES];
	}];
	return self;
}

- (void)dealloc
{
	[_refreshTimer invalidate];
}

- (void)layout
{
	[super layout];
	const CGFloat top = NSHeight(self.bounds) - 43.0;
	_styleControl.frame = NSMakeRect(NSWidth(self.bounds) - 330.0, top, 210.0, 26.0);
	_labelsButton.frame = NSMakeRect(NSWidth(self.bounds) - 116.0, top + 2.0, 74.0, 22.0);
	_randomButton.frame = NSMakeRect(NSWidth(self.bounds) - 202.0, 12.0, 94.0, 27.0);
}

- (void)changeStyle:(id)sender
{
	[self setNeedsDisplay:YES];
}

- (void)randomize:(id)sender
{
	self.hueOffset = static_cast<CGFloat>(arc4random_uniform(10'000)) / 10'000.0;
	self.styleControl.selectedSegment = arc4random_uniform(3);
	[self setNeedsDisplay:YES];
}

- (BOOL)isFlipped { return NO; }

- (void)drawRect:(NSRect)dirtyRect
{
	const NSRect bounds = self.bounds;
	[[NSColor colorWithCalibratedRed:0.012 green:0.018 blue:0.040 alpha:1.0] setFill];
	NSRectFill(bounds);

	const CFTimeInterval time = CACurrentMediaTime() - self.startTime;
	const auto sources = visualizer::logic::gRegistry.snapshots();
	VIZRDrawText(@"V I S U A L I Z E R   S T U D I O", NSMakeRect(24, NSHeight(bounds) - 40, 300, 22),
		[NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightBold], [NSColor colorWithCalibratedRed:0.54 green:0.88 blue:1.0 alpha:1.0]);
	NSString* status = [NSString stringWithFormat:@"%lu LIVE SOURCE%@  ·  IN LOGIC", (unsigned long)sources.size(), sources.size() == 1 ? @"" : @"S"];
	VIZRDrawText(status, NSMakeRect(24, NSHeight(bounds) - 61, 340, 17),
		[NSFont systemFontOfSize:10 weight:NSFontWeightMedium], [NSColor colorWithWhite:0.58 alpha:1.0]);

	const CGFloat top = NSHeight(bounds) - 76.0;
	const CGFloat bottom = 56.0;
	const CGFloat availableHeight = std::max(80.0, top - bottom);
	if (sources.empty()) {
		VIZRDrawText(@"Insert this plugin on your Stereo Out to start visualizing the master mix.",
			NSMakeRect(24, bottom + availableHeight * 0.5, NSWidth(bounds) - 48, 24),
			[NSFont systemFontOfSize:15 weight:NSFontWeightMedium], [NSColor colorWithWhite:0.68 alpha:1.0], NSTextAlignmentCenter);
		return;
	}

	const NSUInteger count = sources.size();
	const NSUInteger columns = count == 1 ? 1 : (count <= 4 ? 2 : 3);
	const NSUInteger rows = static_cast<NSUInteger>(std::ceil(static_cast<CGFloat>(count) / columns));
	const CGFloat gap = 12.0;
	const CGFloat tileWidth = (NSWidth(bounds) - 48.0 - gap * (columns - 1)) / columns;
	const CGFloat tileHeight = (availableHeight - gap * (rows - 1)) / rows;

	for (NSUInteger index = 0; index < count; ++index) {
		const NSUInteger row = index / columns;
		const NSUInteger column = index % columns;
		const NSRect tile = NSMakeRect(24.0 + column * (tileWidth + gap),
			top - (row + 1) * tileHeight - row * gap, tileWidth, tileHeight);
		[self drawSource:sources[index] index:index rect:tile time:time];
	}
}

- (void)drawSource:(const visualizer::logic::SourceSnapshot&)source index:(NSUInteger)index rect:(NSRect)tile time:(CFTimeInterval)time
{
	const CGFloat level = std::clamp(std::max(source.peak, source.rms * 3.6F), 0.04F, 1.0F);
	NSColor* neon = VIZRNeonColor(index, self.hueOffset);
	NSColor* panel = [NSColor colorWithCalibratedWhite:0.05 alpha:0.96];
	[panel setFill];
	[[NSBezierPath bezierPathWithRoundedRect:tile xRadius:14 yRadius:14] fill];
	[[neon colorWithAlphaComponent:0.32] setStroke];
	NSBezierPath* border = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tile, 0.5, 0.5) xRadius:14 yRadius:14];
	border.lineWidth = 1.0;
	[border stroke];

	const NSRect visual = NSInsetRect(NSMakeRect(tile.origin.x, tile.origin.y + 8, tile.size.width, tile.size.height - 38), 16, 8);
	const NSInteger style = self.styleControl.selectedSegment;
	if (style == 0) {
		const NSUInteger bars = 30;
		const CGFloat barWidth = visual.size.width / bars;
		for (NSUInteger bar = 0; bar < bars; ++bar) {
			const CGFloat modulation = 0.25 + 0.75 * std::fabs(std::sin(time * (2.0 + level * 6.0) + bar * 0.47 + index));
			const CGFloat height = std::max(3.0, visual.size.height * level * modulation);
			NSRect barRect = NSMakeRect(visual.origin.x + bar * barWidth + 1.0, visual.origin.y + (visual.size.height - height) * 0.5,
				std::max(2.0, barWidth - 2.0), height);
			[[neon colorWithAlphaComponent:0.34 + 0.62 * modulation] setFill];
			[[NSBezierPath bezierPathWithRoundedRect:barRect xRadius:2 yRadius:2] fill];
		}
	} else if (style == 1) {
		const NSPoint center = NSMakePoint(NSMidX(visual), NSMidY(visual));
		const CGFloat radius = std::min(visual.size.width, visual.size.height) * (0.16 + level * 0.25);
		for (NSUInteger ring = 0; ring < 5; ++ring) {
			const CGFloat scale = 1.0 + ring * 0.37 + 0.08 * std::sin(time * 2.3 + ring);
			NSRect ellipse = NSMakeRect(center.x - radius * scale, center.y - radius * scale, radius * scale * 2, radius * scale * 2);
			[[neon colorWithAlphaComponent:0.7 - ring * 0.11] setStroke];
			NSBezierPath* path = [NSBezierPath bezierPathWithOvalInRect:ellipse];
			path.lineWidth = 1.4 + level * 1.8;
			[path stroke];
		}
	} else {
		const NSUInteger dots = 52;
		for (NSUInteger dot = 0; dot < dots; ++dot) {
			const CGFloat x = visual.origin.x + visual.size.width * (0.5 + 0.46 * std::sin(time * (0.7 + level * 4.0) + dot * 1.91));
			const CGFloat y = visual.origin.y + visual.size.height * (0.5 + 0.42 * std::cos(time * (0.9 + level * 4.5) + dot * 2.23));
			const CGFloat size = 1.5 + level * 8.0 * (0.4 + 0.6 * std::fabs(std::sin(dot + time)));
			[[neon colorWithAlphaComponent:0.18 + level * 0.72] setFill];
			[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(x - size, y - size, size * 2, size * 2)] fill];
		}
	}

	if (self.labelsButton.state == NSControlStateValueOn) {
		VIZRDrawText(VIZRSourceName(source), NSMakeRect(tile.origin.x + 16, tile.origin.y + 12, tile.size.width - 62, 18),
			[NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], [NSColor colorWithWhite:0.93 alpha:1.0]);
		NSString* type = source.type == static_cast<std::uint32_t>(visualizer::logic::SignalType::MIDI) ? @"MIDI" :
			(source.type == static_cast<std::uint32_t>(visualizer::logic::SignalType::Master) ? @"MASTER" : @"AUDIO");
		VIZRDrawText(type, NSMakeRect(NSMaxX(tile) - 56, tile.origin.y + 13, 40, 16),
			[NSFont monospacedSystemFontOfSize:9 weight:NSFontWeightBold], [neon colorWithAlphaComponent:0.95], NSTextAlignmentRight);
	}
}

@end

@interface VIZRVisualizerViewFactory : NSObject <AUCocoaUIBase>
@end

@implementation VIZRVisualizerViewFactory

- (unsigned)interfaceVersion { return 0; }

- (NSView*)uiViewForAudioUnit:(AudioUnit)audioUnit withSize:(NSSize)preferredSize
{
	const NSSize size = NSMakeSize(std::max<CGFloat>(preferredSize.width, 820.0), std::max<CGFloat>(preferredSize.height, 530.0));
	return [[VIZRVisualizerView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) audioUnit:audioUnit];
}

- (NSString*)description { return @"Visualizer Studio View"; }

@end
