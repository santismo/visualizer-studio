#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AUCocoaUIView.h>
#import <AudioUnit/AudioUnit.h>
#import <QuartzCore/QuartzCore.h>

#include "LogicSourceRegistry.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <mach/mach_time.h>
#include <vector>

namespace {

constexpr AudioUnitPropertyID kVIZRUserLabelProperty = 7002;

constexpr std::size_t kSpectrumBins = 64;
constexpr std::size_t kSpectrogramRows = 56;
using SourceSnapshot = visualizer::logic::SourceSnapshot;
using Spectrum = std::array<float, kSpectrumBins>;

enum VIZRVisualStyle : NSInteger {
	VIZRVisualAuto = 0,
	VIZRVisualOscilloscope,
	VIZRVisualSpectrum,
	VIZRVisualSpectrogram,
	VIZRVisualVectorscope,
	VIZRVisualMeter,
	VIZRVisualPianoRoll,
	VIZRVisualKeyboard,
	VIZRVisualShader,
	VIZRVisualMilkDrop,
};

enum VIZRLayout : NSInteger { VIZRLayoutGrid = 0, VIZRLayoutFocus, VIZRLayoutSplit, VIZRLayoutMosaic, VIZRLayoutOrbit, VIZRLayoutStory };
enum VIZRCanvas : NSInteger { VIZRCanvasWide = 0, VIZRCanvasSquare, VIZRCanvasPortrait, VIZRCanvasPhone, VIZRCanvasCircle };
enum VIZRSourceFilter : NSInteger { VIZRFilterTracks = 0, VIZRFilterAll, VIZRFilterMaster, VIZRFilterAudio, VIZRFilterMIDI, VIZRFilterMIDICombined };
enum VIZRMIDINoteShape : NSInteger { VIZRNoteBar = 0, VIZRNoteCapsule, VIZRNoteDiamond, VIZRNoteOrb, VIZRNoteArrow, VIZRNoteRandomShape, VIZRNoteTrackEmoji, VIZRNoteRandomEmoji };
enum VIZRScopeColorMode : NSInteger { VIZRScopeColorTrack = 0, VIZRScopeColorSpectrum, VIZRScopeColorCustom, VIZRScopeColorRandom };
enum VIZRMIDINoteColorMode : NSInteger { VIZRMIDIColorTrack = 0, VIZRMIDIColorSpectrum, VIZRMIDIColorGradient, VIZRMIDIColorCustom, VIZRMIDIColorRandom };
enum VIZRScopeViewMode : NSInteger { VIZRScopeOverlay = 0, VIZRScopeMono, VIZRScopeSplit, VIZRScopeXY };
constexpr std::uint64_t kVIZRCombinedMIDIID = 0x2FFFFFFFFFFFFFFFULL;
bool VIZRIsMIDI(const SourceSnapshot& source) { return source.type == static_cast<std::uint32_t>(visualizer::logic::SignalType::MIDI); }
bool VIZRIsMaster(const SourceSnapshot& source) { return source.type == static_cast<std::uint32_t>(visualizer::logic::SignalType::Master); }

NSColor* VIZRColor(NSUInteger index, CGFloat hueOffset, NSInteger palette, CGFloat alpha = 1.0)
{
	if (palette == 3) { return [NSColor colorWithCalibratedWhite:0.92 - (index % 3) * 0.15 alpha:alpha]; }
	const CGFloat paletteStart[] = { 0.52, 0.53, 0.94 };
	const CGFloat paletteStep[] = { 0.137, 0.072, 0.052 };
	const CGFloat saturation[] = { 0.84, 0.76, 0.88 };
	const CGFloat brightness[] = { 0.98, 0.99, 1.00 };
	const NSInteger selected = std::clamp<NSInteger>(palette, 0, 2);
	const CGFloat hue = std::fmod(hueOffset + paletteStart[selected] + static_cast<CGFloat>(index) * paletteStep[selected], 1.0);
	return [NSColor colorWithHue:hue saturation:saturation[selected] brightness:brightness[selected] alpha:alpha];
}

NSColor* VIZRShiftedColor(NSColor* base, CGFloat hueShift, CGFloat alpha)
{
	NSColor* rgb = [base colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace] ?: base;
	CGFloat hue = 0.55, saturation = 0.82, brightness = 0.96, ignoredAlpha = 1.0;
	[rgb getHue:&hue saturation:&saturation brightness:&brightness alpha:&ignoredAlpha];
	return [NSColor colorWithHue:std::fmod(hue + hueShift + 1.0, 1.0)
					 saturation:std::clamp(saturation + 0.04, 0.0, 1.0)
					 brightness:brightness alpha:alpha];
}

NSColor* VIZRRandomColor(std::uint64_t seed, CGFloat alpha)
{
	seed ^= seed >> 33U;
	seed *= 0xff51afd7ed558ccdULL;
	seed ^= seed >> 33U;
	const CGFloat hue = static_cast<CGFloat>(seed % 997U) / 997.0;
	return [NSColor colorWithHue:hue saturation:0.78 brightness:0.98 alpha:alpha];
}

NSFont* VIZRFont(CGFloat size, NSFontWeight weight)
{
	return [NSFont systemFontOfSize:size weight:std::min(weight, NSFontWeightMedium)];
}

NSColor* VIZRHeat(float value, NSColor* accent)
{
	const CGFloat normalized = std::clamp<CGFloat>(value, 0.0, 1.0);
	if (normalized < 0.03) { return [NSColor colorWithCalibratedWhite:0.025 alpha:1.0]; }
	return [accent blendedColorWithFraction:1.0 - normalized ofColor:[NSColor colorWithCalibratedRed:1.0 green:0.18 + normalized * 0.42 blue:0.04 alpha:1.0]];
}

NSString* VIZRSourceName(const SourceSnapshot& source)
{
	const auto end = std::find(source.label.begin(), source.label.end(), '\0');
	const auto length = static_cast<NSUInteger>(std::distance(source.label.begin(), end));
	if (length == 0) { return VIZRIsMIDI(source) ? @"MIDI Source" : (VIZRIsMaster(source) ? @"Master Mix" : @"Audio Source"); }
	NSString* name = [[NSString alloc] initWithBytes:source.label.data() length:length encoding:NSUTF8StringEncoding];
	return name ?: @"Logic Source";
}

void VIZRDrawText(NSString* text, NSRect rect, NSFont* font, NSColor* color, NSTextAlignment alignment = NSTextAlignmentLeft)
{
	// Logic treats an Objective-C exception from a plug-in view as fatal. AppKit's
	// dictionary literal rejects nil values, so protect every value before building
	// the attribute set instead of allowing a transient AppKit allocation failure to
	// take down the host.
	if (text == nil || font == nil || color == nil) { return; }
	NSMutableParagraphStyle* paragraph = [[NSMutableParagraphStyle alloc] init];
	if (paragraph == nil) {
		[text drawInRect:rect withAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color }];
		return;
	}
	paragraph.alignment = alignment;
	[text drawInRect:rect withAttributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: paragraph }];
}

float VIZREnergy(const SourceSnapshot& source, CGFloat gain)
{
	return std::clamp<float>(std::max(source.peak, source.rms * 3.8F) * static_cast<float>(gain), 0.0F, 1.0F);
}

Spectrum VIZRSpectrumFor(const SourceSnapshot& source)
{
	Spectrum spectrum{};
	constexpr double pi = 3.14159265358979323846;
	for (std::size_t bin = 0; bin < kSpectrumBins; ++bin) {
		// Linear DFT bins are calculated from the actual latest PCM window. The UI uses
		// a logarithmic magnitude scale, not fabricated bar modulation.
		const std::size_t frequency = bin + 1;
		double real = 0.0;
		double imaginary = 0.0;
		for (std::size_t sample = 0; sample < visualizer::logic::kWaveformSize; ++sample) {
			const double window = 0.5 - 0.5 * std::cos(2.0 * pi * sample / (visualizer::logic::kWaveformSize - 1));
			const double phase = 2.0 * pi * frequency * sample / visualizer::logic::kWaveformSize;
			const double value = source.waveformLeft[sample] * window;
			real += value * std::cos(phase);
			imaginary -= value * std::sin(phase);
		}
		const double magnitude = std::sqrt(real * real + imaginary * imaginary) / visualizer::logic::kWaveformSize;
		spectrum[bin] = static_cast<float>(std::clamp(std::log1p(magnitude * 210.0) / std::log(211.0), 0.0, 1.0));
	}
	return spectrum;
}

std::vector<NSRect> VIZRGrid(NSRect content, NSUInteger count, NSUInteger columns)
{
	const CGFloat gap = 12.0;
	columns = std::max<NSUInteger>(1, std::min(columns, count));
	const NSUInteger rows = static_cast<NSUInteger>(std::ceil(static_cast<CGFloat>(count) / columns));
	const CGFloat width = (content.size.width - gap * (columns - 1)) / columns;
	const CGFloat height = (content.size.height - gap * (rows - 1)) / rows;
	std::vector<NSRect> tiles;
	for (NSUInteger index = 0; index < count; ++index) {
		const NSUInteger row = index / columns;
		const NSUInteger column = index % columns;
		tiles.emplace_back(NSMakeRect(content.origin.x + column * (width + gap), content.origin.y + content.size.height - (row + 1) * height - row * gap, width, height));
	}
	return tiles;
}

std::vector<NSRect> VIZRLayoutTiles(NSInteger layout, NSRect content, NSUInteger count)
{
	if (count <= 1) { return { content }; }
	const CGFloat gap = 12.0;
	if (layout == VIZRLayoutGrid) { return VIZRGrid(content, count, count <= 4 ? 2 : 3); }
	if (layout == VIZRLayoutSplit) { return VIZRGrid(content, count, 2); }
	if (layout == VIZRLayoutFocus || layout == VIZRLayoutMosaic) {
		std::vector<NSRect> tiles;
		const CGFloat leftWidth = content.size.width * (layout == VIZRLayoutFocus ? 0.64 : 0.58) - gap * 0.5;
		const CGFloat rightWidth = content.size.width - leftWidth - gap;
		tiles.emplace_back(NSMakeRect(content.origin.x, content.origin.y, leftWidth, content.size.height));
		const NSUInteger sideCount = count - 1;
		const CGFloat sideHeight = (content.size.height - gap * (sideCount - 1)) / sideCount;
		for (NSUInteger index = 0; index < sideCount; ++index) {
			tiles.emplace_back(NSMakeRect(NSMaxX(content) - rightWidth, content.origin.y + content.size.height - (index + 1) * sideHeight - index * gap, rightWidth, sideHeight));
		}
		return tiles;
	}
	if (layout == VIZRLayoutStory) {
		std::vector<NSRect> tiles;
		const CGFloat heroHeight = content.size.height * 0.58 - gap * 0.5;
		tiles.emplace_back(NSMakeRect(content.origin.x, NSMaxY(content) - heroHeight, content.size.width, heroHeight));
		const NSUInteger bottomCount = count - 1;
		const CGFloat width = (content.size.width - gap * (bottomCount - 1)) / bottomCount;
		for (NSUInteger index = 0; index < bottomCount; ++index) {
			tiles.emplace_back(NSMakeRect(content.origin.x + index * (width + gap), content.origin.y, width, content.size.height - heroHeight - gap));
		}
		return tiles;
	}
	std::vector<NSRect> tiles;
	const CGFloat centreSize = std::min(content.size.width, content.size.height) * 0.54;
	tiles.emplace_back(NSMakeRect(NSMidX(content) - centreSize * 0.5, NSMidY(content) - centreSize * 0.5, centreSize, centreSize));
	const NSUInteger outerCount = count - 1;
	const CGFloat size = std::min(content.size.width, content.size.height) * (outerCount > 4 ? 0.23 : 0.29);
	const CGFloat radiusX = std::max(0.0, content.size.width * 0.5 - size * 0.55);
	const CGFloat radiusY = std::max(0.0, content.size.height * 0.5 - size * 0.55);
	for (NSUInteger index = 0; index < outerCount; ++index) {
		const CGFloat angle = static_cast<CGFloat>(M_PI_2 + index * 2.0 * M_PI / outerCount);
		tiles.emplace_back(NSMakeRect(NSMidX(content) + std::cos(angle) * radiusX - size * 0.5, NSMidY(content) + std::sin(angle) * radiusY - size * 0.5, size, size));
	}
	return tiles;
}

NSRect VIZRFittedCanvas(NSRect available, NSInteger canvas)
{
	const CGFloat ratios[] = { 16.0 / 9.0, 1.0, 4.0 / 5.0, 9.0 / 16.0, 1.0 };
	const CGFloat ratio = ratios[std::clamp<NSInteger>(canvas, 0, 4)];
	CGFloat width = available.size.width;
	CGFloat height = width / ratio;
	if (height > available.size.height) { height = available.size.height; width = height * ratio; }
	return NSMakeRect(NSMidX(available) - width * 0.5, NSMidY(available) - height * 0.5, width, height);
}

NSBezierPath* VIZRCanvasPath(NSRect canvas, NSInteger kind)
{
	if (kind == VIZRCanvasCircle) { return [NSBezierPath bezierPathWithOvalInRect:canvas]; }
	return [NSBezierPath bezierPathWithRoundedRect:canvas xRadius:(kind == VIZRCanvasPhone ? 34.0 : 18.0) yRadius:(kind == VIZRCanvasPhone ? 34.0 : 18.0)];
}

CGFloat VIZRSnap(CGFloat value, CGFloat increment)
{
	return std::round(value / increment) * increment;
}

std::vector<const visualizer::logic::MIDINoteSpan*> VIZRVisibleMIDISpans(const SourceSnapshot& source, NSInteger historyCount)
{
	std::vector<const visualizer::logic::MIDINoteSpan*> spans;
	spans.reserve(source.midiNoteSpans.size());
	for (const auto& span : source.midiNoteSpans) {
		if (span.sequence != 0) { spans.push_back(&span); }
	}
	std::sort(spans.begin(), spans.end(), [](const auto* left, const auto* right) { return left->sequence < right->sequence; });
	if (historyCount == 1 && !spans.empty()) {
		const double latestBeat = spans.back()->startBeat;
		constexpr double chordTolerance = 0.06;
		spans.erase(std::remove_if(spans.begin(), spans.end(), [latestBeat, chordTolerance](const auto* span) {
			const double spanEnd = span->active ? std::numeric_limits<double>::infinity() : span->endBeat;
			const bool sameChord = std::abs(span->startBeat - latestBeat) <= chordTolerance;
			const bool overlapsChord = span->startBeat <= latestBeat && spanEnd + chordTolerance >= latestBeat;
			return !sameChord && !overlapsChord;
		}), spans.end());
	} else if (historyCount > 1 && spans.size() > static_cast<std::size_t>(historyCount)) {
		spans.erase(spans.begin(), spans.end() - historyCount);
	}
	return spans;
}

} // namespace

@interface VIZRVisualizerSpectrogramBuffer : NSObject {
@public
	std::array<Spectrum, kSpectrogramRows> rows;
	std::uint64_t lastFrames;
}
@end
@implementation VIZRVisualizerSpectrogramBuffer @end

// Source IDs encode the source type in their high bits, so they do not fit in
// NSControl's NSInteger tag. Keep the full identifier directly on controls.
@interface VIZRVisualizerSourceListButton : NSButton
@property(nonatomic) std::uint64_t visualizerSourceID;
@end
@implementation VIZRVisualizerSourceListButton @end

@interface VIZRSourceNameView : NSView
@property(nonatomic) AudioUnit audioUnit;
@property(nonatomic, strong) NSTextField* nameField;
@property(nonatomic, strong) NSTextField* statusLabel;
@end

@implementation VIZRSourceNameView
- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)audioUnit
{
	self = [super initWithFrame:frame];
	if (self == nil) { return nil; }
	_audioUnit = audioUnit;
	self.wantsLayer = YES;
	self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	self.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.045 alpha:1.0].CGColor;

	_statusLabel = [NSTextField labelWithString:@"Tap name shown in Visualizer (blank uses Logic’s track name)"];
	_statusLabel.font = VIZRFont(10.0, NSFontWeightRegular);
	_statusLabel.textColor = [NSColor colorWithWhite:0.66 alpha:1.0];
	_statusLabel.frame = NSMakeRect(12, NSHeight(frame) - 24, NSWidth(frame) - 24, 14);
	_statusLabel.autoresizingMask = NSViewWidthSizable | NSViewMinYMargin;
	[self addSubview:_statusLabel];

	_nameField = [[NSTextField alloc] initWithFrame:NSMakeRect(12, 12, NSWidth(frame) - 110, 28)];
	_nameField.placeholderString = @"Type a name for this tap";
	_nameField.font = VIZRFont(12.0, NSFontWeightMedium);
	_nameField.target = self;
	_nameField.action = @selector(applyName:);
	_nameField.autoresizingMask = NSViewWidthSizable;
	[self addSubview:_nameField];

	NSButton* apply = [[NSButton alloc] initWithFrame:NSMakeRect(NSWidth(frame) - 90, 12, 78, 28)];
	apply.title = @"Apply";
	apply.bezelStyle = NSBezelStyleTexturedSquare;
	apply.font = VIZRFont(11.0, NSFontWeightSemibold);
	apply.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
	apply.target = self;
	apply.action = @selector(applyName:);
	apply.autoresizingMask = NSViewMinXMargin;
	[self addSubview:apply];

	CFStringRef current = nullptr;
	UInt32 size = sizeof(current);
	if (AudioUnitGetProperty(audioUnit, kVIZRUserLabelProperty, kAudioUnitScope_Global, 0, &current, &size) == noErr && current != nullptr) {
		_nameField.stringValue = (__bridge_transfer NSString*)current;
	}
	return self;
}

- (NSSize)intrinsicContentSize { return NSMakeSize(420.0, 64.0); }

- (void)applyName:(id)sender
{
	NSString* trimmed = [self.nameField.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
	self.nameField.stringValue = trimmed;
	CFStringRef value = (__bridge CFStringRef)trimmed;
	const OSStatus result = AudioUnitSetProperty(self.audioUnit, kVIZRUserLabelProperty,
		kAudioUnitScope_Global, 0, &value, sizeof(value));
	self.statusLabel.stringValue = result == noErr
		? (trimmed.length == 0 ? @"Using Logic’s track name in Visualizer." : @"Tap name updated in Visualizer.")
		: @"The host did not accept the tap name.";
}
@end

@interface VIZRSourceNameViewFactory : NSObject <AUCocoaUIBase>
@end
@implementation VIZRSourceNameViewFactory
- (unsigned)interfaceVersion { return 0; }
- (NSView*)uiViewForAudioUnit:(AudioUnit)audioUnit withSize:(NSSize)preferredSize
{
	// Logic can pass the last Studio editor size as this hint when it swaps among
	// the three components. A tap only needs its name row, so never inherit that
	// unrelated large window size.
	(void)preferredSize;
	return [[VIZRSourceNameView alloc] initWithFrame:NSMakeRect(0, 0, 420.0, 64.0) audioUnit:audioUnit];
}
- (NSString*)description { return @"Visualizer Tap Name"; }
@end

@protocol VIZRVisualizerResizeTarget <NSObject>
- (void)requestEditorSize:(NSSize)size;
@end

@interface VIZRVisualizerResizeHandle : NSView
@property(nonatomic) NSPoint initialScreenPoint;
@property(nonatomic) NSSize initialViewSize;
@property(nonatomic, weak) id<VIZRVisualizerResizeTarget> resizeTarget;
@end

@implementation VIZRVisualizerResizeHandle
- (BOOL)acceptsFirstMouse:(NSEvent*)event { (void)event; return YES; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.resizeLeftRightCursor]; }
- (void)drawRect:(NSRect)dirtyRect
{
	(void)dirtyRect;
	[[NSColor colorWithWhite:0.54 alpha:0.72] setStroke];
	for (CGFloat inset = 4.0; inset <= 12.0; inset += 4.0) {
		NSBezierPath* line = [NSBezierPath bezierPath];
		[line moveToPoint:NSMakePoint(NSWidth(self.bounds) - inset, 2.0)];
		[line lineToPoint:NSMakePoint(NSWidth(self.bounds) - 2.0, inset)];
		line.lineWidth = 1.0;
		[line stroke];
	}
}
- (void)mouseDown:(NSEvent*)event
{
	self.initialScreenPoint = event.locationInWindow;
	self.initialScreenPoint = [self.window convertPointToScreen:self.initialScreenPoint];
	self.initialViewSize = self.resizeTarget == nil ? NSZeroSize : [(NSView*)self.resizeTarget frame].size;
}
- (void)mouseDragged:(NSEvent*)event
{
	NSWindow* window = self.window;
	if (window == nil || self.resizeTarget == nil) { return; }
	NSPoint current = [window convertPointToScreen:event.locationInWindow];
	const CGFloat widthDelta = current.x - self.initialScreenPoint.x;
	const CGFloat heightDelta = self.initialScreenPoint.y - current.y;
	const CGFloat newWidth = std::clamp(self.initialViewSize.width + widthDelta, 820.0, 2560.0);
	const CGFloat newHeight = std::clamp(self.initialViewSize.height + heightDelta, 620.0, 1800.0);
	[self.resizeTarget requestEditorSize:NSMakeSize(newWidth, newHeight)];
}
@end

@interface VIZRVisualizerSourceSettings : NSObject
@property(nonatomic) CGFloat widthScale;
@property(nonatomic) CGFloat heightScale;
@property(nonatomic) CGFloat offsetX;
@property(nonatomic) CGFloat offsetY;
@property(nonatomic) CGFloat sensitivity;
@property(nonatomic) CGFloat rotation;
@property(nonatomic) CGFloat pianoRollBeats;
@property(nonatomic) NSInteger midiHistoryCount;
@property(nonatomic) CGFloat scopeZoom;
@property(nonatomic) CGFloat scopeLineWidth;
@property(nonatomic) NSInteger scopeTrailCount;
@property(nonatomic) CGFloat scopeTrailSpacing;
@property(nonatomic) CGFloat scopeTrailFade;
@property(nonatomic) CGFloat scopeTrailSpread;
@property(nonatomic) NSInteger scopeColorMode;
@property(nonatomic) NSInteger midiColorMode;
@property(nonatomic) CGFloat midiHueSpread;
@property(nonatomic) CGFloat midiVelocityColor;
@property(nonatomic) NSInteger scopeViewMode;
@property(nonatomic) NSInteger noteShape;
@property(nonatomic) NSInteger emojiIndex;
@property(nonatomic) BOOL visible;
@property(nonatomic, copy) NSColor* color;
@property(nonatomic, copy) NSColor* secondaryColor;
@property(nonatomic) BOOL hasMIDIClockAnchor;
@property(nonatomic) double rawMIDITransportBeat;
@property(nonatomic) double displayedMIDITransportBeat;
@property(nonatomic) NSTimeInterval midiClockAnchorTime;
@property(nonatomic) NSTimeInterval midiFallbackUntil;
@property(nonatomic) std::uint64_t observedMIDIEventCount;
@end
@implementation VIZRVisualizerSourceSettings
- (instancetype)init
{
	self = [super init];
	if (self != nil) {
		_widthScale = 1.0;
		_heightScale = 1.0;
		_sensitivity = 1.0;
		_pianoRollBeats = 8.0;
		_midiHistoryCount = 0;
		_scopeZoom = 1.0;
		_scopeLineWidth = 1.45;
		_scopeTrailCount = 0;
		_scopeTrailSpacing = 5.0;
		_scopeTrailFade = 0.28;
		_scopeTrailSpread = 0.65;
		_scopeColorMode = VIZRScopeColorTrack;
		_midiColorMode = VIZRMIDIColorTrack;
		_midiHueSpread = 0.42;
		_midiVelocityColor = 0.55;
		_scopeViewMode = VIZRScopeOverlay;
		_noteShape = VIZRNoteBar;
		_emojiIndex = -1;
		_visible = YES;
		_hasMIDIClockAnchor = NO;
		_rawMIDITransportBeat = 0.0;
		_displayedMIDITransportBeat = 0.0;
		_midiClockAnchorTime = 0.0;
		_midiFallbackUntil = 0.0;
		_observedMIDIEventCount = 0;
	}
	return self;
}
@end

@interface VIZRVisualizerView : NSView <VIZRVisualizerResizeTarget> {
	std::vector<SourceSnapshot> _cachedSources;
}
@property(nonatomic) AudioUnit audioUnit;
@property(nonatomic, strong) NSTimer* refreshTimer;
@property(nonatomic, strong) NSPopUpButton* sourceMenu;
@property(nonatomic, strong) NSPopUpButton* viewMenu;
@property(nonatomic, strong) NSPopUpButton* layoutMenu;
@property(nonatomic, strong) NSPopUpButton* canvasMenu;
@property(nonatomic, strong) NSPopUpButton* paletteMenu;
@property(nonatomic, strong) NSPopUpButton* emojiMenu;
@property(nonatomic, strong) NSPopUpButton* midiHistoryMenu;
@property(nonatomic, strong) NSPopUpButton* scopeTrailMenu;
@property(nonatomic, strong) NSPopUpButton* scopeColorMenu;
@property(nonatomic, strong) NSPopUpButton* midiColorMenu;
@property(nonatomic, strong) NSPopUpButton* scopeViewMenu;
@property(nonatomic, strong) NSPopUpButton* scopeZoomMenu;
@property(nonatomic, strong) NSPopUpButton* trackMenu;
@property(nonatomic, strong) NSButton* randomButton;
@property(nonatomic, strong) NSSlider* gainSlider;
@property(nonatomic, strong) NSSlider* hueSlider;
@property(nonatomic, strong) NSSlider* sensitivitySlider;
@property(nonatomic, strong) NSSlider* scaleSlider;
@property(nonatomic, strong) NSSlider* heightSlider;
@property(nonatomic, strong) NSSlider* rotationSlider;
@property(nonatomic, strong) NSSlider* positionXSlider;
@property(nonatomic, strong) NSSlider* positionYSlider;
@property(nonatomic, strong) NSSlider* pianoRollBeatsSlider;
@property(nonatomic, strong) NSSlider* scopeZoomSlider;
@property(nonatomic, strong) NSSlider* scopeLineWidthSlider;
@property(nonatomic, strong) NSSlider* trailSpacingSlider;
@property(nonatomic, strong) NSSlider* trailFadeSlider;
@property(nonatomic, strong) NSSlider* trailSpreadSlider;
@property(nonatomic, strong) NSSlider* midiHueSpreadSlider;
@property(nonatomic, strong) NSSlider* midiVelocityColorSlider;
@property(nonatomic, strong) NSColorWell* colorWell;
@property(nonatomic, strong) NSColorWell* secondaryColorWell;
@property(nonatomic, strong) NSButton* visibilityButton;
@property(nonatomic, strong) NSButton* resetTransformButton;
@property(nonatomic, strong) NSButton* refreshSourcesButton;
@property(nonatomic, strong) NSButton* transformSnapButton;
@property(nonatomic, strong) VIZRVisualizerResizeHandle* resizeHandle;
@property(nonatomic, strong) NSBox* inspectorPanel;
@property(nonatomic, strong) NSScrollView* sourceListScroll;
@property(nonatomic, strong) NSView* sourceListContent;
@property(nonatomic, strong) NSTextField* selectedSourceLabel;
@property(nonatomic, strong) NSTextField* colorLabel;
@property(nonatomic, strong) NSTextField* sensitivityLabel;
@property(nonatomic, strong) NSTextField* sizeLabel;
@property(nonatomic, strong) NSTextField* heightLabel;
@property(nonatomic, strong) NSTextField* rotationLabel;
@property(nonatomic, strong) NSTextField* positionLabel;
@property(nonatomic, strong) NSTextField* positionYLabel;
@property(nonatomic, strong) NSTextField* pianoRollBeatsLabel;
@property(nonatomic, strong) NSTextField* scopeZoomLabel;
@property(nonatomic, strong) NSTextField* scopeLineWidthLabel;
@property(nonatomic, strong) NSTextField* trailSpacingLabel;
@property(nonatomic, strong) NSTextField* trailFadeLabel;
@property(nonatomic, strong) NSTextField* trailSpreadLabel;
@property(nonatomic, strong) NSTextField* secondaryColorLabel;
@property(nonatomic, strong) NSTextField* midiHueSpreadLabel;
@property(nonatomic, strong) NSTextField* midiVelocityColorLabel;
@property(nonatomic, strong) NSTextField* emojiLabel;
@property(nonatomic, strong) NSTextField* midiHistoryLabel;
@property(nonatomic, strong) NSTextField* scopeViewLabel;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, NSNumber*>* sourceStyles;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, VIZRVisualizerSpectrogramBuffer*>* spectrograms;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, VIZRVisualizerSourceSettings*>* sourceSettings;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* trackMenuIDs;
@property(nonatomic) NSUInteger registryMaintenanceTick;
@property(nonatomic) std::uint64_t selectedSourceID;
// This records a deliberate clear separately from the startup value of zero.
// Otherwise the live source-list rebuild would select the first source again.
@property(nonatomic) BOOL selectionIsCleared;
@property(nonatomic) std::uint64_t draggingSourceID;
@property(nonatomic) NSPoint dragStartPoint;
@property(nonatomic) CGFloat dragStartOffsetX;
@property(nonatomic) CGFloat dragStartOffsetY;
@property(nonatomic) BOOL didDrag;
@end

@implementation VIZRVisualizerView

- (NSPopUpButton*)menuWithItems:(NSArray<NSString*>*)items selected:(NSInteger)selected
{
	NSPopUpButton* menu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	[menu addItemsWithTitles:items];
	[menu selectItemAtIndex:selected];
	menu.font = VIZRFont(10.0, NSFontWeightMedium);
	menu.controlSize = NSControlSizeSmall;
	menu.target = self;
	menu.action = @selector(changeControl:);
	[self addSubview:menu];
	return menu;
}

- (NSTextField*)inspectorLabel:(NSString*)title
{
	NSTextField* label = [NSTextField labelWithString:title];
	label.font = VIZRFont(9.0, NSFontWeightBold);
	label.textColor = [NSColor colorWithWhite:0.58 alpha:1.0];
	[_inspectorPanel addSubview:label];
	return label;
}

- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)audioUnit
{
	self = [super initWithFrame:frame];
	if (self == nil) { return nil; }
	// Logic owns the plug-in window and changes this view's frame while the user
	// drags its resize handle. Opt into both dimensions so the native controls,
	// preview canvas, and inspector are laid out again for every host size.
	self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
	self.postsFrameChangedNotifications = YES;
	_audioUnit = audioUnit;
	_sourceStyles = [NSMutableDictionary dictionary];
	_spectrograms = [NSMutableDictionary dictionary];
	_sourceSettings = [NSMutableDictionary dictionary];
	_trackMenuIDs = [NSMutableArray array];
	self.wantsLayer = YES;
	self.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
	self.layer.backgroundColor = [NSColor colorWithCalibratedWhite:0.055 alpha:1.0].CGColor;
	// This is a live scope, not a static layer: updates arrive from the display
	// timer and from inspector controls, so the layer must honour setNeedsDisplay.
	self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawOnSetNeedsDisplay;
	_sourceMenu = [self menuWithItems:@[ @"Sources: Tracks", @"Sources: All", @"Sources: Master", @"Sources: Audio", @"Sources: MIDI", @"Sources: MIDI combined" ] selected:VIZRFilterTracks];
	_viewMenu = [self menuWithItems:@[ @"View: Source-native", @"View: Oscilloscope", @"View: Piano roll" ] selected:0];
	_layoutMenu = [self menuWithItems:@[ @"Arrange: Grid", @"Arrange: Focus", @"Arrange: Split", @"Arrange: Mosaic", @"Arrange: Orbit", @"Arrange: Story" ] selected:VIZRLayoutGrid];
	_canvasMenu = [self menuWithItems:@[ @"Canvas: Wide", @"Canvas: Square", @"Canvas: Portrait", @"Canvas: Phone", @"Canvas: Circle" ] selected:VIZRCanvasWide];
	_paletteMenu = [self menuWithItems:@[ @"Neon", @"Ocean", @"Sunset", @"Mono" ] selected:0];
	_emojiMenu = [self menuWithItems:@[ @"Shape: Bars", @"Shape: Capsules", @"Shape: Diamonds", @"Shape: Orbs", @"Shape: Arrows", @"Shape: Random", @"Emoji: Track", @"Emoji: Random", @"Emoji: ✨", @"Emoji: 🌙", @"Emoji: 🪐", @"Emoji: 🔥", @"Emoji: 💎", @"Emoji: 🌈", @"Emoji: 🦋", @"Emoji: ⚡️" ] selected:VIZRNoteBar];
	_emojiMenu.action = @selector(changeNoteStyle:);
	_midiHistoryMenu = [self menuWithItems:@[ @"2 bars", @"1 bar", @"4 bars", @"8 bars", @"Latest note / chord", @"Last 4 notes", @"Last 8 notes", @"Last 16 notes", @"Last 32 notes", @"Last 64 notes", @"Last 96 notes" ] selected:0];
	_midiHistoryMenu.action = @selector(changeMIDIHistory:);
	_scopeTrailMenu = [self menuWithItems:@[ @"Trails: off", @"Trails: 2", @"Trails: 4", @"Trails: 8", @"Trails: 12", @"Trails: 18", @"Trails: 24" ] selected:0];
	_scopeTrailMenu.action = @selector(changeScopeTrails:);
	_scopeColorMenu = [self menuWithItems:@[ @"Color: track", @"Color: spectrum", @"Color: custom", @"Color: random" ] selected:0];
	_scopeColorMenu.action = @selector(changeScopeColor:);
	_midiColorMenu = [self menuWithItems:@[ @"Notes: track color", @"Notes: pitch spectrum", @"Notes: low/high gradient", @"Notes: custom pair", @"Notes: stable random" ] selected:0];
	_midiColorMenu.action = @selector(changeMIDIColor:);
	_scopeViewMenu = [self menuWithItems:@[ @"Overlay L / R", @"Mono sum", @"Split stereo", @"XY phase" ] selected:VIZRScopeOverlay];
	_scopeViewMenu.action = @selector(changeScopeView:);
	[_scopeViewMenu removeFromSuperview];
	_scopeZoomMenu = [self menuWithItems:@[ @"0.5x overview", @"1x accurate", @"2x detail", @"4x detail", @"8x detail" ] selected:1];
	_scopeZoomMenu.action = @selector(changeScopeZoom:);
	[_scopeZoomMenu removeFromSuperview];
	_trackMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	_trackMenu.target = self;
	_trackMenu.action = @selector(selectTrack:);
	[_trackMenu addItemWithTitle:@"Track: waiting…"];
	[self addSubview:_trackMenu];
	_gainSlider = [NSSlider sliderWithValue:1.0 minValue:0.4 maxValue:2.0 target:self action:@selector(changeControl:)];
	_gainSlider.continuous = YES;
	_gainSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_gainSlider];
	_hueSlider = [NSSlider sliderWithValue:0.0 minValue:0.0 maxValue:1.0 target:self action:@selector(changeControl:)];
	_hueSlider.continuous = YES;
	_hueSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_hueSlider];
	_sensitivitySlider = [NSSlider sliderWithValue:1.0 minValue:0.5 maxValue:3.0 target:self action:@selector(changeControl:)];
	_sensitivitySlider.continuous = YES;
	_sensitivitySlider.controlSize = NSControlSizeSmall;
	_sensitivitySlider.action = @selector(changeSensitivity:);
	[self addSubview:_sensitivitySlider];
	_scaleSlider = [NSSlider sliderWithValue:1.0 minValue:0.10 maxValue:12.0 target:self action:@selector(changeScale:)];
	_scaleSlider.continuous = YES;
	_scaleSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_scaleSlider];
	_rotationSlider = [NSSlider sliderWithValue:0.0 minValue:-180.0 maxValue:180.0 target:self action:@selector(changeRotation:)];
	_rotationSlider.continuous = YES;
	_rotationSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_rotationSlider];
	_positionXSlider = [NSSlider sliderWithValue:0.0 minValue:-600.0 maxValue:600.0 target:self action:@selector(changePosition:)];
	_positionXSlider.continuous = YES;
	_positionXSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_positionXSlider];
	_positionYSlider = [NSSlider sliderWithValue:0.0 minValue:-600.0 maxValue:600.0 target:self action:@selector(changePosition:)];
	_positionYSlider.continuous = YES;
	_positionYSlider.controlSize = NSControlSizeSmall;
	[self addSubview:_positionYSlider];
	_randomButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_randomButton.title = @"Smart arrange";
	_randomButton.bezelStyle = NSBezelStyleTexturedSquare;
	_randomButton.font = VIZRFont(10.0, NSFontWeightSemibold);
	_randomButton.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
	_randomButton.target = self;
	_randomButton.action = @selector(randomize:);
	[self addSubview:_randomButton];
	_inspectorPanel = [[NSBox alloc] initWithFrame:NSZeroRect];
	_inspectorPanel.title = @"TRACK SETTINGS";
	_inspectorPanel.titlePosition = NSAtTop;
	_inspectorPanel.boxType = NSBoxCustom;
	_inspectorPanel.borderColor = [NSColor colorWithCalibratedWhite:0.24 alpha:0.90];
	_inspectorPanel.fillColor = [NSColor colorWithCalibratedWhite:0.082 alpha:0.99];
	_inspectorPanel.cornerRadius = 4.0;
	[self addSubview:_inspectorPanel];
	_selectedSourceLabel = [NSTextField labelWithString:@"Select a preview"];
	_selectedSourceLabel.font = VIZRFont(12.0, NSFontWeightSemibold);
	_selectedSourceLabel.textColor = NSColor.whiteColor;
	[_inspectorPanel addSubview:_selectedSourceLabel];
	_visibilityButton = [NSButton checkboxWithTitle:@"Visible" target:self action:@selector(changeVisibility:)];
	_visibilityButton.font = VIZRFont(11.0, NSFontWeightMedium);
	_visibilityButton.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
	[_inspectorPanel addSubview:_visibilityButton];
	_colorLabel = [self inspectorLabel:@"COLOR"];
	_colorWell = [[NSColorWell alloc] initWithFrame:NSZeroRect];
	_colorWell.target = self;
	_colorWell.action = @selector(changeColor:);
	[_inspectorPanel addSubview:_colorWell];
	_secondaryColorWell = [[NSColorWell alloc] initWithFrame:NSZeroRect];
	_secondaryColorWell.target = self;
	_secondaryColorWell.action = @selector(changeSecondaryColor:);
	[_inspectorPanel addSubview:_secondaryColorWell];
	_sensitivityLabel = [self inspectorLabel:@"SENSITIVITY"];
	_sizeLabel = [self inspectorLabel:@"SIZE"];
	_rotationLabel = [self inspectorLabel:@"ROTATION"];
	_positionLabel = [self inspectorLabel:@"POSITION X / Y"];
	_midiHistoryLabel = [self inspectorLabel:@"MIDI HISTORY"];
	_scopeViewLabel = [self inspectorLabel:@"OSCILLOSCOPE VIEW"];
	_scopeZoomLabel = [self inspectorLabel:@"WAVEFORM ZOOM"];
	_secondaryColorLabel = [self inspectorLabel:@"SECONDARY COLOR"];
	_trailSpacingLabel = [self inspectorLabel:@"TRAIL TIME SPACING"];
	_trailFadeLabel = [self inspectorLabel:@"TRAIL OPACITY"];
	_trailSpreadLabel = [self inspectorLabel:@"TRAIL POSITION SPREAD"];
	_scopeLineWidthLabel = [self inspectorLabel:@"LINE WIDTH"];
	_midiHueSpreadLabel = [self inspectorLabel:@"MIDI COLOR RANGE"];
	_midiVelocityColorLabel = [self inspectorLabel:@"VELOCITY COLOR RESPONSE"];
	_emojiLabel = [self inspectorLabel:@""];
	[_inspectorPanel addSubview:_sensitivitySlider];
	[_inspectorPanel addSubview:_scaleSlider];
	[_inspectorPanel addSubview:_rotationSlider];
	[_inspectorPanel addSubview:_positionXSlider];
	[_inspectorPanel addSubview:_positionYSlider];
	[_inspectorPanel addSubview:_midiHistoryMenu];
	[_inspectorPanel addSubview:_scopeViewMenu];
	[_inspectorPanel addSubview:_scopeZoomMenu];
	[_inspectorPanel addSubview:_scopeTrailMenu];
	[_inspectorPanel addSubview:_scopeColorMenu];
	[_inspectorPanel addSubview:_midiColorMenu];
	_trailSpacingSlider = [NSSlider sliderWithValue:5.0 minValue:1.0 maxValue:22.0 target:self action:@selector(changeTrailDetail:)];
	_trailFadeSlider = [NSSlider sliderWithValue:0.28 minValue:0.04 maxValue:0.85 target:self action:@selector(changeTrailDetail:)];
	_trailSpreadSlider = [NSSlider sliderWithValue:0.65 minValue:0.0 maxValue:4.0 target:self action:@selector(changeTrailDetail:)];
	_scopeLineWidthSlider = [NSSlider sliderWithValue:1.45 minValue:0.4 maxValue:5.0 target:self action:@selector(changeTrailDetail:)];
	_midiHueSpreadSlider = [NSSlider sliderWithValue:0.42 minValue:0.0 maxValue:1.0 target:self action:@selector(changeMIDIColorDetail:)];
	_midiVelocityColorSlider = [NSSlider sliderWithValue:0.55 minValue:0.0 maxValue:1.0 target:self action:@selector(changeMIDIColorDetail:)];
	for (NSSlider* slider in @[ _trailSpacingSlider, _trailFadeSlider, _trailSpreadSlider, _scopeLineWidthSlider, _midiHueSpreadSlider, _midiVelocityColorSlider ]) {
		slider.continuous = YES;
		slider.controlSize = NSControlSizeSmall;
		[_inspectorPanel addSubview:slider];
	}
	_resetTransformButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_resetTransformButton.title = @"Reset transform";
	_resetTransformButton.bezelStyle = NSBezelStyleTexturedSquare;
	_resetTransformButton.font = VIZRFont(10.0, NSFontWeightMedium);
	_resetTransformButton.target = self;
	_resetTransformButton.action = @selector(resetTransform:);
	[_inspectorPanel addSubview:_resetTransformButton];
	_refreshSourcesButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_refreshSourcesButton.title = @"Refresh taps";
	_refreshSourcesButton.toolTip = @"Re-scan live Audio and MIDI taps and remove records from closed host processes";
	_refreshSourcesButton.bezelStyle = NSBezelStyleTexturedSquare;
	_refreshSourcesButton.font = VIZRFont(10.0, NSFontWeightMedium);
	_refreshSourcesButton.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
	_refreshSourcesButton.target = self;
	_refreshSourcesButton.action = @selector(refreshAvailableSources:);
	[_inspectorPanel addSubview:_refreshSourcesButton];
	_transformSnapButton = [NSButton checkboxWithTitle:@"Snap: 24 px / 15°" target:self action:@selector(changeTransformSnap:)];
	_transformSnapButton.font = VIZRFont(10.0, NSFontWeightMedium);
	_transformSnapButton.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
	[_inspectorPanel addSubview:_transformSnapButton];
	_sourceListContent = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 230, 1)];
	_sourceListScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
	_sourceListScroll.hasVerticalScroller = YES;
	_sourceListScroll.drawsBackground = NO;
	_sourceListScroll.borderType = NSNoBorder;
	_sourceListScroll.documentView = _sourceListContent;
	[_inspectorPanel addSubview:_sourceListScroll];
	_resizeHandle = [[VIZRVisualizerResizeHandle alloc] initWithFrame:NSZeroRect];
	_resizeHandle.resizeTarget = self;
	_resizeHandle.toolTip = @"Drag to resize Visualizer";
	[self addSubview:_resizeHandle];
	_trackMenu.hidden = YES;
	_layoutMenu.hidden = YES;
	_randomButton.hidden = YES;
	_paletteMenu.hidden = YES;
	_gainSlider.hidden = YES;
	_hueSlider.hidden = YES;
	_emojiMenu.hidden = YES;
	_emojiLabel.hidden = YES;
	_midiHistoryMenu.hidden = YES;
	_midiHistoryLabel.hidden = YES;
	_scopeTrailMenu.hidden = YES;
	_scopeColorMenu.hidden = YES;
	_midiColorMenu.hidden = YES;
	_scopeViewLabel.hidden = YES;
	_scopeViewMenu.hidden = YES;
	_scopeZoomLabel.hidden = YES;
	_scopeZoomMenu.hidden = YES;
	_secondaryColorWell.hidden = YES;
	_secondaryColorLabel.hidden = YES;
	_trailSpacingSlider.hidden = YES;
	_trailSpacingLabel.hidden = YES;
	_trailFadeSlider.hidden = YES;
	_trailFadeLabel.hidden = YES;
	_trailSpreadSlider.hidden = YES;
	_trailSpreadLabel.hidden = YES;
	_scopeLineWidthSlider.hidden = YES;
	_scopeLineWidthLabel.hidden = YES;
	_midiHueSpreadSlider.hidden = YES;
	_midiHueSpreadLabel.hidden = YES;
	_midiVelocityColorSlider.hidden = YES;
	_midiVelocityColorLabel.hidden = YES;
	visualizer::logic::gRegistry.refreshAvailableSources();
	__weak VIZRVisualizerView* weakSelf = self;
	_refreshTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0) repeats:YES block:^(NSTimer* _) { [weakSelf refreshSourcesAndDisplay]; }];
	[[NSRunLoop mainRunLoop] addTimer:_refreshTimer forMode:NSRunLoopCommonModes];
	[self refreshSourcesAndDisplay];
	return self;
}

- (void)dealloc { [_refreshTimer invalidate]; }

- (void)viewDidMoveToWindow
{
	[super viewDidMoveToWindow];
	if (self.window == nil) { return; }
	// Logic's AUv2 wrapper does not always infer resizability from an embedded
	// Cocoa view. Advertise it only after the host has attached the editor, so
	// constructing the view cannot interfere with window creation.
	self.window.styleMask |= NSWindowStyleMaskResizable;
	self.window.contentMinSize = NSMakeSize(820.0, 620.0);
	self.window.contentMaxSize = NSMakeSize(2560.0, 1800.0);
}

- (void)requestEditorSize:(NSSize)requestedSize
{
	const NSSize size = NSMakeSize(std::clamp(requestedSize.width, 820.0, 2560.0),
		std::clamp(requestedSize.height, 620.0, 1800.0));
	[CATransaction begin];
	[CATransaction setValue:(id)kCFBooleanTrue forKey:kCATransactionDisableActions];
	// AUv2 hosts observe their Cocoa view hierarchy, not direct NSWindow frame
	// mutations. This is the same contract used by resizable JUCE AU editors:
	// resize the host container and the custom view together during the gesture.
	if (NSView* hostContainer = self.superview) {
		NSRect hostFrame = hostContainer.frame;
		hostFrame.size = size;
		[hostContainer setFrame:hostFrame];
	}
	NSRect editorFrame = self.frame;
	editorFrame.size = size;
	[self setFrame:editorFrame];
	// Some Logic versions keep the AU wrapper at its old content size after the
	// child hierarchy changes. During this explicit user gesture it is safe to
	// resize the plug-in window itself as the final host-facing fallback.
	if (self.window != nil) { [self.window setContentSize:size]; }
	[CATransaction commit];
	[self setNeedsLayout:YES];
	[self layoutSubtreeIfNeeded];
	[self setNeedsDisplay:YES];
}

- (void)layout
{
	[super layout];
	const CGFloat width = NSWidth(self.bounds);
	const CGFloat top = NSHeight(self.bounds) - 43.0;
	_sourceMenu.frame = NSMakeRect(std::max(305.0, width - 895.0), top, 132.0, 26.0);
	_viewMenu.frame = NSMakeRect(std::max(443.0, width - 757.0), top, 138.0, 26.0);
	_canvasMenu.frame = NSMakeRect(std::max(587.0, width - 613.0), top, 122.0, 26.0);
	_paletteMenu.frame = NSMakeRect(std::max(692.0, width - 488.0), top, 78.0, 26.0);
	const CGFloat visualControlX = std::max(794.0, width - 406.0);
	_scopeTrailMenu.frame = NSMakeRect(visualControlX, top, 122.0, 26.0);
	_scopeColorMenu.frame = NSMakeRect(visualControlX + 128.0, top, 122.0, 26.0);
	_midiColorMenu.frame = NSMakeRect(visualControlX, top, 250.0, 26.0);
	_randomButton.frame = NSMakeRect(width - 132.0, top, 112.0, 27.0);
	_gainSlider.frame = NSMakeRect(76.0, 14.0, 150.0, 20.0);
	_hueSlider.frame = NSMakeRect(286.0, 14.0, 150.0, 20.0);
	_trackMenu.frame = NSMakeRect(710.0, 11.0, 178.0, 26.0);
	const CGFloat panelWidth = 270.0;
	const CGFloat panelHeight = std::max(470.0, NSHeight(self.bounds) - 112.0);
	_inspectorPanel.frame = NSMakeRect(width - panelWidth - 18.0, 55.0, panelWidth, panelHeight);
	const CGFloat inset = 16.0;
	const CGFloat panelInnerWidth = panelWidth - inset * 2.0;
	_selectedSourceLabel.frame = NSMakeRect(inset, panelHeight - 44.0, panelInnerWidth, 18.0);
	_visibilityButton.frame = NSMakeRect(inset, panelHeight - 72.0, 100.0, 20.0);
	_colorLabel.frame = NSMakeRect(inset, panelHeight - 98.0, 70.0, 14.0);
	_colorWell.frame = NSMakeRect(panelWidth - inset - 48.0, panelHeight - 106.0, 48.0, 24.0);
	_sensitivityLabel.frame = NSMakeRect(inset, panelHeight - 132.0, panelInnerWidth, 14.0);
	_sensitivitySlider.frame = NSMakeRect(inset, panelHeight - 154.0, panelInnerWidth, 20.0);
	_sizeLabel.frame = NSMakeRect(inset, panelHeight - 180.0, panelInnerWidth, 14.0);
	_scaleSlider.frame = NSMakeRect(inset, panelHeight - 202.0, panelInnerWidth, 20.0);
	_rotationLabel.frame = NSMakeRect(inset, panelHeight - 228.0, panelInnerWidth, 14.0);
	_rotationSlider.frame = NSMakeRect(inset, panelHeight - 250.0, panelInnerWidth, 20.0);
	_transformSnapButton.frame = NSMakeRect(inset, panelHeight - 276.0, panelInnerWidth, 20.0);
	_positionLabel.frame = NSMakeRect(inset, panelHeight - 302.0, panelInnerWidth, 14.0);
	_positionXSlider.frame = NSMakeRect(inset, panelHeight - 324.0, panelInnerWidth, 18.0);
	_positionYSlider.frame = NSMakeRect(inset, panelHeight - 344.0, panelInnerWidth, 18.0);
	_midiHistoryLabel.frame = NSMakeRect(inset, panelHeight - 370.0, panelInnerWidth, 14.0);
	_midiHistoryMenu.frame = NSMakeRect(inset, panelHeight - 396.0, panelInnerWidth, 25.0);
	_scopeTrailMenu.frame = NSMakeRect(inset, panelHeight - 396.0, 114.0, 25.0);
	_scopeColorMenu.frame = NSMakeRect(inset + 120.0, panelHeight - 396.0, panelInnerWidth - 120.0, 25.0);
	_midiColorMenu.frame = NSMakeRect(inset, panelHeight - 430.0, panelInnerWidth, 25.0);
	_scopeViewLabel.frame = NSMakeRect(inset, panelHeight - 426.0, panelInnerWidth, 14.0);
	_scopeViewMenu.frame = NSMakeRect(inset, panelHeight - 430.0, 114.0, 25.0);
	_scopeZoomLabel.frame = NSMakeRect(inset, panelHeight - 426.0, panelInnerWidth, 14.0);
	_scopeZoomMenu.frame = NSMakeRect(inset + 120.0, panelHeight - 430.0, panelInnerWidth - 120.0, 25.0);
	_secondaryColorLabel.frame = NSMakeRect(inset, panelHeight - 462.0, 140.0, 14.0);
	_secondaryColorWell.frame = NSMakeRect(panelWidth - inset - 48.0, panelHeight - 470.0, 48.0, 24.0);
	_trailSpacingLabel.frame = NSMakeRect(inset, panelHeight - 498.0, panelInnerWidth, 14.0);
	_trailSpacingSlider.frame = NSMakeRect(inset, panelHeight - 520.0, panelInnerWidth, 18.0);
	_trailFadeLabel.frame = NSMakeRect(inset, panelHeight - 544.0, panelInnerWidth, 14.0);
	_trailFadeSlider.frame = NSMakeRect(inset, panelHeight - 566.0, panelInnerWidth, 18.0);
	_trailSpreadLabel.frame = NSMakeRect(inset, panelHeight - 590.0, panelInnerWidth, 14.0);
	_trailSpreadSlider.frame = NSMakeRect(inset, panelHeight - 612.0, panelInnerWidth, 18.0);
	_scopeLineWidthLabel.frame = NSMakeRect(inset, panelHeight - 636.0, panelInnerWidth, 14.0);
	_scopeLineWidthSlider.frame = NSMakeRect(inset, panelHeight - 658.0, panelInnerWidth, 18.0);
	_midiHueSpreadLabel.frame = _trailSpacingLabel.frame;
	_midiHueSpreadSlider.frame = _trailSpacingSlider.frame;
	_midiVelocityColorLabel.frame = _trailFadeLabel.frame;
	_midiVelocityColorSlider.frame = _trailFadeSlider.frame;
	const CGFloat utilityWidth = (panelInnerWidth - 6.0) * 0.5;
	_resetTransformButton.frame = NSMakeRect(inset, 112.0, utilityWidth, 26.0);
	_refreshSourcesButton.frame = NSMakeRect(inset + utilityWidth + 6.0, 112.0, utilityWidth, 26.0);
	_sourceListScroll.frame = NSMakeRect(inset, 14.0, panelInnerWidth, 88.0);
	_resizeHandle.frame = NSMakeRect(width - 19.0, 1.0, 18.0, 18.0);
}

- (void)setFrameSize:(NSSize)newSize
{
	[super setFrameSize:newSize];
	[self setNeedsLayout:YES];
	[self setNeedsDisplay:YES];
}

- (void)changeControl:(id)sender
{
	if (sender == self.sourceMenu) {
		const NSInteger filter = self.sourceMenu.indexOfSelectedItem;
		const auto& sources = _cachedSources;
		bool currentMatches = false;
		for (const auto& source : sources) {
			if (source.id != self.selectedSourceID) { continue; }
			const bool midi = VIZRIsMIDI(source);
			const bool master = VIZRIsMaster(source);
			currentMatches = (filter == VIZRFilterMIDICombined || filter == VIZRFilterMIDI) ? midi :
				(filter == VIZRFilterAudio ? (!master && !midi) :
				(filter == VIZRFilterMaster ? master : true));
			break;
		}
		if (!self.selectionIsCleared && !currentMatches && (filter == VIZRFilterMIDICombined || filter == VIZRFilterMIDI || filter == VIZRFilterAudio || filter == VIZRFilterMaster)) {
			for (const auto& source : sources) {
				const bool midi = VIZRIsMIDI(source);
				const bool master = VIZRIsMaster(source);
				const bool matches = (filter == VIZRFilterMIDICombined || filter == VIZRFilterMIDI) ? midi :
					(filter == VIZRFilterAudio ? (!master && !midi) : master);
				if (matches) { self.selectedSourceID = source.id; break; }
			}
		}
		[self syncSelectedSourceControls];
	}
	[self setNeedsDisplay:YES];
}

- (VIZRVisualizerSourceSettings*)settingsForSourceID:(std::uint64_t)sourceID
{
	NSNumber* key = @(sourceID);
	VIZRVisualizerSourceSettings* settings = self.sourceSettings[key];
	if (settings == nil) { settings = [[VIZRVisualizerSourceSettings alloc] init]; self.sourceSettings[key] = settings; }
	return settings;
}

- (NSColor*)accentForSourceID:(std::uint64_t)sourceID fallbackIndex:(NSUInteger)index
{
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:sourceID];
	return settings.color ?: VIZRColor(index, self.hueSlider.doubleValue, self.paletteMenu.indexOfSelectedItem);
}

- (NSRect)previewAvailableRect
{
	const CGFloat width = std::max(150.0, NSWidth(self.bounds) - 330.0);
	return NSMakeRect(24.0, 55.0, width, std::max(90.0, NSHeight(self.bounds) - 131.0));
}

- (void)updateSourceListSelection
{
	for (NSView* view in self.sourceListContent.subviews) {
		if (![view isKindOfClass:[VIZRVisualizerSourceListButton class]]) { continue; }
		VIZRVisualizerSourceListButton* button = (VIZRVisualizerSourceListButton*)view;
		if (button.title.length == 0) { continue; }
		button.contentTintColor = button.visualizerSourceID == self.selectedSourceID
			? [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0]
			: nil;
	}
}

- (void)syncSelectedSourceControls
{
	[self updateSourceListSelection];
	if (self.selectedSourceID == 0) {
		self.selectedSourceLabel.stringValue = @"No preview selected";
		self.midiHistoryLabel.hidden = YES;
		self.midiHistoryMenu.hidden = YES;
		self.scopeTrailMenu.hidden = YES;
		self.scopeColorMenu.hidden = YES;
		self.midiColorMenu.hidden = YES;
		self.scopeViewLabel.hidden = YES;
		self.scopeViewMenu.hidden = YES;
		self.scopeZoomLabel.hidden = YES;
		self.scopeZoomMenu.hidden = YES;
		self.secondaryColorWell.hidden = YES;
		self.secondaryColorLabel.hidden = YES;
		self.trailSpacingSlider.hidden = YES;
		self.trailSpacingLabel.hidden = YES;
		self.trailFadeSlider.hidden = YES;
		self.trailFadeLabel.hidden = YES;
		self.trailSpreadSlider.hidden = YES;
		self.trailSpreadLabel.hidden = YES;
		self.scopeLineWidthSlider.hidden = YES;
		self.scopeLineWidthLabel.hidden = YES;
		self.midiHueSpreadSlider.hidden = YES;
		self.midiHueSpreadLabel.hidden = YES;
		self.midiVelocityColorSlider.hidden = YES;
		self.midiVelocityColorLabel.hidden = YES;
		return;
	}
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
	for (NSUInteger index = 0; index < self.trackMenuIDs.count; ++index) {
		if (self.trackMenuIDs[index].unsignedLongLongValue == self.selectedSourceID) { [self.trackMenu selectItemAtIndex:index]; break; }
	}
	self.sensitivitySlider.doubleValue = settings.sensitivity;
	self.scaleSlider.doubleValue = settings.widthScale;
	self.rotationSlider.doubleValue = settings.rotation;
	self.positionXSlider.doubleValue = settings.offsetX;
	self.positionYSlider.doubleValue = settings.offsetY;
	self.visibilityButton.state = settings.visible ? NSControlStateValueOn : NSControlStateValueOff;
	self.colorWell.color = settings.color ?: VIZRColor(static_cast<NSUInteger>(self.selectedSourceID), self.hueSlider.doubleValue, self.paletteMenu.indexOfSelectedItem);
	self.secondaryColorWell.color = settings.secondaryColor ?: VIZRShiftedColor(self.colorWell.color, 0.34, 1.0);
	self.trailSpacingSlider.doubleValue = settings.scopeTrailSpacing;
	self.trailFadeSlider.doubleValue = settings.scopeTrailFade;
	self.trailSpreadSlider.doubleValue = settings.scopeTrailSpread;
	self.scopeLineWidthSlider.doubleValue = settings.scopeLineWidth;
	self.midiHueSpreadSlider.doubleValue = settings.midiHueSpread;
	self.midiVelocityColorSlider.doubleValue = settings.midiVelocityColor;
	NSInteger historyIndex = settings.midiHistoryCount == 0 ? 0 :
		(settings.midiHistoryCount == 1 ? 4 : settings.midiHistoryCount == 4 ? 5 : settings.midiHistoryCount == 8 ? 6 :
		settings.midiHistoryCount == 16 ? 7 : settings.midiHistoryCount == 32 ? 8 : settings.midiHistoryCount == 64 ? 9 : 10);
	if (settings.midiHistoryCount == 0 && settings.pianoRollBeats == 4.0) { historyIndex = 1; }
	else if (settings.midiHistoryCount == 0 && settings.pianoRollBeats == 16.0) { historyIndex = 2; }
	else if (settings.midiHistoryCount == 0 && settings.pianoRollBeats >= 32.0) { historyIndex = 3; }
	[self.midiHistoryMenu selectItemAtIndex:historyIndex];
	self.selectedSourceLabel.stringValue = self.trackMenu.titleOfSelectedItem ?: @"Selected source";
	BOOL selectedMIDI = NO;
	for (const auto& source : _cachedSources) {
		if (source.id == self.selectedSourceID) { selectedMIDI = VIZRIsMIDI(source); break; }
	}
	self.midiHistoryLabel.hidden = NO;
	self.midiHistoryLabel.stringValue = selectedMIDI ? @"MIDI HISTORY / COLOR" : @"AUDIO TRAILS / VIEW";
	self.midiHistoryMenu.hidden = !selectedMIDI;
	self.scopeTrailMenu.hidden = selectedMIDI;
	self.scopeColorMenu.hidden = selectedMIDI;
	self.midiColorMenu.hidden = !selectedMIDI;
	self.scopeViewLabel.hidden = YES;
	self.scopeViewMenu.hidden = selectedMIDI;
	self.scopeZoomLabel.hidden = YES;
	self.scopeZoomMenu.hidden = selectedMIDI;
	self.secondaryColorWell.hidden = NO;
	self.secondaryColorLabel.hidden = NO;
	self.secondaryColorLabel.stringValue = selectedMIDI ? @"HIGH / SECONDARY COLOR" : @"TRAIL SECONDARY COLOR";
	self.trailSpacingSlider.hidden = selectedMIDI;
	self.trailSpacingLabel.hidden = selectedMIDI;
	self.trailFadeSlider.hidden = selectedMIDI;
	self.trailFadeLabel.hidden = selectedMIDI;
	self.trailSpreadSlider.hidden = selectedMIDI;
	self.trailSpreadLabel.hidden = selectedMIDI;
	self.scopeLineWidthSlider.hidden = selectedMIDI;
	self.scopeLineWidthLabel.hidden = selectedMIDI;
	self.midiHueSpreadSlider.hidden = !selectedMIDI;
	self.midiHueSpreadLabel.hidden = !selectedMIDI;
	self.midiVelocityColorSlider.hidden = !selectedMIDI;
	self.midiVelocityColorLabel.hidden = !selectedMIDI;
	if (selectedMIDI) {
		[self.midiColorMenu selectItemAtIndex:settings.midiColorMode];
	} else {
		const NSInteger trailCounts[] = { 0, 2, 4, 8, 12, 18, 24 };
		NSInteger closestTrail = 0;
		for (NSInteger index = 1; index < 7; ++index)
			if (std::abs(trailCounts[index] - settings.scopeTrailCount) < std::abs(trailCounts[closestTrail] - settings.scopeTrailCount)) { closestTrail = index; }
		[self.scopeTrailMenu selectItemAtIndex:closestTrail];
		[self.scopeColorMenu selectItemAtIndex:settings.scopeColorMode];
		[self.scopeViewMenu selectItemAtIndex:settings.scopeViewMode];
		const CGFloat zoomChoices[] = { 0.5, 1.0, 2.0, 4.0, 8.0 };
		NSInteger closestZoom = 0;
		for (NSInteger index = 1; index < 5; ++index)
			if (std::abs(zoomChoices[index] - settings.scopeZoom) < std::abs(zoomChoices[closestZoom] - settings.scopeZoom)) { closestZoom = index; }
		[self.scopeZoomMenu selectItemAtIndex:closestZoom];
	}
}

- (std::uint64_t)sourceIDForControl:(NSControl*)control
{
	if ([control isKindOfClass:[VIZRVisualizerSourceListButton class]]) {
		return [(VIZRVisualizerSourceListButton*)control visualizerSourceID];
	}
	return control.identifier.longLongValue;
}

- (void)refreshInspectorSourceList:(const std::vector<SourceSnapshot>&)sources
{
	for (NSView* row in self.sourceListContent.subviews.copy) { [row removeFromSuperview]; }
	NSUInteger count = 0;
	for (const auto& source : sources) { if (!VIZRIsMaster(source)) { ++count; } }
	const CGFloat rowHeight = 28.0;
	const CGFloat contentWidth = NSWidth(self.sourceListScroll.contentView.bounds);
	self.sourceListContent.frame = NSMakeRect(0, 0, std::max(218.0, contentWidth), std::max(1.0, count * rowHeight));
	NSUInteger rowIndex = 0;
	for (const auto& source : sources) {
		if (VIZRIsMaster(source)) { continue; }
		const std::uint64_t sourceID = source.id;
		const CGFloat y = NSHeight(self.sourceListContent.bounds) - (++rowIndex) * rowHeight;
		VIZRVisualizerSourceListButton* toggle = [[VIZRVisualizerSourceListButton alloc] initWithFrame:NSZeroRect];
		[toggle setButtonType:NSButtonTypeSwitch];
		toggle.title = @"";
		toggle.target = self;
		toggle.action = @selector(changeVisibility:);
		toggle.visualizerSourceID = sourceID;
		toggle.state = [self settingsForSourceID:sourceID].visible ? NSControlStateValueOn : NSControlStateValueOff;
		toggle.frame = NSMakeRect(0, y + 4.0, 20.0, 20.0);
		[self.sourceListContent addSubview:toggle];
		VIZRVisualizerSourceListButton* select = [[VIZRVisualizerSourceListButton alloc] initWithFrame:NSZeroRect];
		select.title = VIZRSourceName(source);
		select.target = self;
		select.action = @selector(selectInspectorSource:);
		select.visualizerSourceID = sourceID;
		select.bezelStyle = NSBezelStyleTexturedSquare;
		select.font = VIZRFont(10.0, NSFontWeightMedium);
		select.alignment = NSTextAlignmentLeft;
		if (sourceID == self.selectedSourceID) {
			select.contentTintColor = [NSColor colorWithCalibratedRed:0.20 green:0.47 blue:0.91 alpha:1.0];
		}
		select.frame = NSMakeRect(24.0, y + 2.0, NSWidth(self.sourceListContent.bounds) - 24.0, 24.0);
		[self.sourceListContent addSubview:select];
	}
}

- (void)refreshTrackMenuWithSources:(const std::vector<SourceSnapshot>&)sources
{
	NSUInteger trackCount = 0;
	for (const auto& source : sources) { if (!VIZRIsMaster(source)) { ++trackCount; } }
	bool unchanged = trackCount == self.trackMenuIDs.count;
	if (unchanged) {
		NSUInteger trackIndex = 0;
		for (const auto& source : sources) {
			if (VIZRIsMaster(source)) { continue; }
			NSMenuItem* currentItem = [self.trackMenu itemAtIndex:trackIndex];
			if (self.trackMenuIDs[trackIndex].unsignedLongLongValue != source.id ||
				![currentItem.title isEqualToString:VIZRSourceName(source)]) { unchanged = false; break; }
			++trackIndex;
		}
	}
	if (unchanged) { return; }
	const std::uint64_t previous = self.selectedSourceID;
	[self.trackMenu removeAllItems];
	[self.trackMenuIDs removeAllObjects];
	for (const auto& source : sources) {
		if (VIZRIsMaster(source)) { continue; }
		[self.trackMenu addItemWithTitle:VIZRSourceName(source)];
		[self.trackMenuIDs addObject:@(source.id)];
	}
	if (self.trackMenuIDs.count == 0) {
		[self.trackMenu addItemWithTitle:@"Track: waiting…"];
		self.selectedSourceID = 0;
		[self refreshInspectorSourceList:sources];
		[self syncSelectedSourceControls];
		return;
	}
	if (self.selectionIsCleared) {
		// Registry updates can rename or add sources every display tick. Keep an
		// intentional deselection intact instead of falling back to row zero.
		self.selectedSourceID = 0;
		[self.trackMenu selectItemAtIndex:0];
		[self refreshInspectorSourceList:sources];
		[self syncSelectedSourceControls];
		return;
	}
	NSUInteger selected = 0;
	for (NSUInteger index = 0; index < self.trackMenuIDs.count; ++index) {
		if (self.trackMenuIDs[index].unsignedLongLongValue == previous) { selected = index; break; }
	}
	self.selectedSourceID = self.trackMenuIDs[selected].unsignedLongLongValue;
	[self.trackMenu selectItemAtIndex:selected];
	[self refreshInspectorSourceList:sources];
	[self syncSelectedSourceControls];
}

- (void)refreshSourcesAndDisplay
{
	if (++self.registryMaintenanceTick >= 120) {
		self.registryMaintenanceTick = 0;
		visualizer::logic::gRegistry.refreshAvailableSources();
	}
	// Read the audio-thread registry once per display frame. Reusing this
	// immutable copy throughout the frame prevents UI reads from starving the
	// real-time publisher while it captures waveform/MIDI data.
	_cachedSources = visualizer::logic::gRegistry.snapshots();
	const NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
	static const double hostTicksToSeconds = [] {
		mach_timebase_info_data_t timebase{};
		mach_timebase_info(&timebase);
		return static_cast<double>(timebase.numer) / static_cast<double>(timebase.denom) / 1'000'000'000.0;
	}();
	const auto studioClock = visualizer::logic::gRegistry.transportClock(mach_continuous_time(), hostTicksToSeconds);
	for (auto& source : _cachedSources) {
		if (!VIZRIsMIDI(source)) { continue; }
		VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:source.id];
		if (studioClock.valid) {
			source.transportBeat = studioClock.beat;
			source.transportTempo = studioClock.tempo;
			source.transportPlaying = studioClock.playing;
			settings.displayedMIDITransportBeat = studioClock.beat;
			settings.rawMIDITransportBeat = source.transportBeat;
			settings.midiClockAnchorTime = now;
			settings.observedMIDIEventCount = source.midiEventCount;
			settings.hasMIDIClockAnchor = YES;
			continue;
		}
		const bool beatChanged = !settings.hasMIDIClockAnchor || std::abs(source.transportBeat - settings.rawMIDITransportBeat) > 0.000001;
		const bool eventChanged = !settings.hasMIDIClockAnchor || source.midiEventCount != settings.observedMIDIEventCount;
		if (beatChanged || eventChanged) {
			settings.displayedMIDITransportBeat = settings.hasMIDIClockAnchor
				? std::max(settings.displayedMIDITransportBeat, source.transportBeat)
				: source.transportBeat;
			settings.midiClockAnchorTime = now;
			settings.rawMIDITransportBeat = source.transportBeat;
			settings.observedMIDIEventCount = source.midiEventCount;
			settings.hasMIDIClockAnchor = YES;
			if (eventChanged && !source.transportPlaying) { settings.midiFallbackUntil = now + 8.0; }
		}
		if (settings.hasMIDIClockAnchor && (source.transportPlaying || now < settings.midiFallbackUntil)) {
			const double tempo = std::max(source.transportTempo, 1.0);
			source.transportBeat = settings.displayedMIDITransportBeat + std::max(0.0, now - settings.midiClockAnchorTime) * tempo / 60.0;
		} else {
			settings.displayedMIDITransportBeat = source.transportBeat;
			settings.midiClockAnchorTime = now;
		}
	}
	[self refreshTrackMenuWithSources:_cachedSources];
	[self setNeedsDisplay:YES];
}

- (void)refreshAvailableSources:(id)sender
{
	(void)sender;
	visualizer::logic::gRegistry.refreshAvailableSources();
	for (VIZRVisualizerSourceSettings* settings in self.sourceSettings.allValues) {
		settings.hasMIDIClockAnchor = NO;
		settings.midiFallbackUntil = 0.0;
		settings.observedMIDIEventCount = 0;
	}
	_cachedSources.clear();
	[self refreshSourcesAndDisplay];
}

- (void)selectTrack:(id)sender
{
	const NSInteger index = self.trackMenu.indexOfSelectedItem;
	if (index < 0 || static_cast<NSUInteger>(index) >= self.trackMenuIDs.count) { return; }
	self.selectionIsCleared = NO;
	self.selectedSourceID = self.trackMenuIDs[static_cast<NSUInteger>(index)].unsignedLongLongValue;
	[self syncSelectedSourceControls];
	[self setNeedsDisplay:YES];
}

- (void)selectInspectorSource:(NSControl*)sender
{
	const std::uint64_t sourceID = [self sourceIDForControl:sender];
	if (sourceID == 0) { return; }
	self.selectionIsCleared = NO;
	self.selectedSourceID = sourceID;
	[self syncSelectedSourceControls];
	[self setNeedsDisplay:YES];
}

- (void)changeSensitivity:(id)sender
{
	if (self.selectedSourceID != 0) { [self settingsForSourceID:self.selectedSourceID].sensitivity = self.sensitivitySlider.doubleValue; }
	[self setNeedsDisplay:YES];
}

- (void)changeScale:(id)sender
{
	if (self.selectedSourceID != 0) {
		VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
		settings.widthScale = self.scaleSlider.doubleValue;
		settings.heightScale = self.scaleSlider.doubleValue;
	}
	[self setNeedsDisplay:YES];
}

- (void)changeRotation:(id)sender
{
	if (self.selectedSourceID != 0) {
		const CGFloat rotation = self.transformSnapButton.state == NSControlStateValueOn ? VIZRSnap(self.rotationSlider.doubleValue, 15.0) : self.rotationSlider.doubleValue;
		self.rotationSlider.doubleValue = rotation;
		[self settingsForSourceID:self.selectedSourceID].rotation = rotation;
	}
	[self setNeedsDisplay:YES];
}

- (void)changePosition:(id)sender
{
	if (self.selectedSourceID != 0) {
		VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
		settings.offsetX = self.transformSnapButton.state == NSControlStateValueOn ? VIZRSnap(self.positionXSlider.doubleValue, 24.0) : self.positionXSlider.doubleValue;
		settings.offsetY = self.transformSnapButton.state == NSControlStateValueOn ? VIZRSnap(self.positionYSlider.doubleValue, 24.0) : self.positionYSlider.doubleValue;
		self.positionXSlider.doubleValue = settings.offsetX;
		self.positionYSlider.doubleValue = settings.offsetY;
	}
	[self setNeedsDisplay:YES];
}

- (void)changeTransformSnap:(id)sender
{
	if (self.transformSnapButton.state == NSControlStateValueOn) {
		[self changeRotation:self.rotationSlider];
		[self changePosition:self.positionXSlider];
	}
}

- (void)changeMIDIHistory:(id)sender
{
	if (self.selectedSourceID == 0) { return; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
	const NSInteger choice = self.midiHistoryMenu.indexOfSelectedItem;
	if (choice < 4) {
		settings.midiHistoryCount = 0;
		settings.pianoRollBeats = choice == 0 ? 8.0 : choice == 1 ? 4.0 : choice == 2 ? 16.0 : 32.0;
	} else {
		const NSInteger counts[] = { 1, 4, 8, 16, 32, 64, 96 };
		settings.midiHistoryCount = counts[choice - 4];
	}
	[self setNeedsDisplay:YES];
}

- (void)changeScopeTrails:(id)sender
{
	if (self.selectedSourceID != 0) {
		const NSInteger trailCounts[] = { 0, 2, 4, 8, 12, 18, 24 };
		const NSInteger index = std::clamp<NSInteger>(self.scopeTrailMenu.indexOfSelectedItem, 0, 6);
		[self settingsForSourceID:self.selectedSourceID].scopeTrailCount = trailCounts[index];
	}
	[self setNeedsDisplay:YES];
}

- (void)changeTrailDetail:(id)sender
{
	if (self.selectedSourceID == 0) { return; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
	settings.scopeTrailSpacing = self.trailSpacingSlider.doubleValue;
	settings.scopeTrailFade = self.trailFadeSlider.doubleValue;
	settings.scopeTrailSpread = self.trailSpreadSlider.doubleValue;
	settings.scopeLineWidth = self.scopeLineWidthSlider.doubleValue;
	[self setNeedsDisplay:YES];
}

- (void)changeScopeColor:(id)sender
{
	if (self.selectedSourceID != 0) { [self settingsForSourceID:self.selectedSourceID].scopeColorMode = self.scopeColorMenu.indexOfSelectedItem; }
	[self setNeedsDisplay:YES];
}

- (void)changeScopeView:(id)sender
{
	if (self.selectedSourceID != 0) { [self settingsForSourceID:self.selectedSourceID].scopeViewMode = self.scopeViewMenu.indexOfSelectedItem; }
	[self setNeedsDisplay:YES];
}

- (void)changeScopeZoom:(id)sender
{
	if (self.selectedSourceID != 0) {
		const CGFloat zoomChoices[] = { 0.5, 1.0, 2.0, 4.0, 8.0 };
		const NSInteger index = std::clamp<NSInteger>(self.scopeZoomMenu.indexOfSelectedItem, 0, 4);
		[self settingsForSourceID:self.selectedSourceID].scopeZoom = zoomChoices[index];
	}
	[self setNeedsDisplay:YES];
}

- (void)changeMIDIColor:(id)sender
{
	if (self.selectedSourceID != 0) { [self settingsForSourceID:self.selectedSourceID].midiColorMode = self.midiColorMenu.indexOfSelectedItem; }
	[self setNeedsDisplay:YES];
}

- (void)changeMIDIColorDetail:(id)sender
{
	if (self.selectedSourceID == 0) { return; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
	settings.midiHueSpread = self.midiHueSpreadSlider.doubleValue;
	settings.midiVelocityColor = self.midiVelocityColorSlider.doubleValue;
	[self setNeedsDisplay:YES];
}

- (void)changeColor:(id)sender
{
	if (self.selectedSourceID != 0) {
		[self settingsForSourceID:self.selectedSourceID].color = self.colorWell.color;
	}
	[self setNeedsDisplay:YES];
}

- (void)changeSecondaryColor:(id)sender
{
	if (self.selectedSourceID != 0) {
		[self settingsForSourceID:self.selectedSourceID].secondaryColor = self.secondaryColorWell.color;
	}
	[self setNeedsDisplay:YES];
}

- (void)changeVisibility:(NSButton*)sender
{
	const std::uint64_t sourceID = sender == self.visibilityButton ? self.selectedSourceID : [self sourceIDForControl:sender];
	if (sourceID == 0) { return; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:sourceID];
	// Do not rebuild and remove a row checkbox while AppKit is still finishing
	// that checkbox's click. Update its model directly and keep the control alive.
	settings.visible = sender.state == NSControlStateValueOn;
	sender.state = settings.visible ? NSControlStateValueOn : NSControlStateValueOff;
	self.selectionIsCleared = NO;
	self.selectedSourceID = sourceID;
	[self syncSelectedSourceControls];
	if (sender == self.visibilityButton) { [self refreshInspectorSourceList:_cachedSources]; }
	[self setNeedsDisplay:YES];
}

- (void)resetTransform:(id)sender
{
	if (self.selectedSourceID == 0) { return; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
	settings.widthScale = 1.0;
	settings.heightScale = 1.0;
	settings.offsetX = 0.0;
	settings.offsetY = 0.0;
	settings.rotation = 0.0;
	[self syncSelectedSourceControls];
	[self setNeedsDisplay:YES];
}

- (void)changeNoteStyle:(id)sender
{
	if (self.selectedSourceID != 0) {
		VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
		const NSInteger choice = self.emojiMenu.indexOfSelectedItem;
		if (choice < 8) {
			settings.noteShape = choice;
			if (choice == VIZRNoteRandomEmoji) { settings.emojiIndex = -1; }
		} else {
			settings.noteShape = VIZRNoteTrackEmoji;
			settings.emojiIndex = choice - 8;
		}
	}
	[self setNeedsDisplay:YES];
}

- (NSRect)transformedTile:(NSRect)tile sourceID:(std::uint64_t)sourceID
{
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:sourceID];
	const CGFloat width = tile.size.width * settings.widthScale;
	const CGFloat height = tile.size.height * settings.heightScale;
	return NSMakeRect(NSMidX(tile) - width * 0.5 + settings.offsetX, NSMidY(tile) - height * 0.5 + settings.offsetY, width, height);
}

- (BOOL)point:(NSPoint)point isInRotatedTile:(NSRect)tile rotation:(CGFloat)rotation
{
	return NSPointInRect([self unrotatedPoint:point around:NSMakePoint(NSMidX(tile), NSMidY(tile)) rotation:rotation], tile);
}

- (NSPoint)unrotatedPoint:(NSPoint)point around:(NSPoint)centre rotation:(CGFloat)rotation
{
	const CGFloat radians = -rotation * static_cast<CGFloat>(M_PI) / 180.0;
	const CGFloat dx = point.x - centre.x;
	const CGFloat dy = point.y - centre.y;
	return NSMakePoint(centre.x + dx * std::cos(radians) - dy * std::sin(radians),
		centre.y + dx * std::sin(radians) + dy * std::cos(radians));
}

- (std::uint64_t)visualSourceAtPoint:(NSPoint)point source:(const SourceSnapshot&)source tile:(NSRect)tile
{
	const CGFloat outerRotation = [self settingsForSourceID:source.id].rotation;
	const NSPoint localPoint = [self unrotatedPoint:point around:NSMakePoint(NSMidX(tile), NSMidY(tile)) rotation:outerRotation];
	const NSRect visual = NSInsetRect(NSMakeRect(tile.origin.x, tile.origin.y + 5, tile.size.width, tile.size.height - 30), 8, 5);
	if (!VIZRIsMIDI(source)) {
		if (localPoint.x < visual.origin.x - 12.0 || localPoint.x > NSMaxX(visual) + 12.0) { return 0; }
		const CGFloat normalizedX = std::clamp((localPoint.x - visual.origin.x) / std::max(visual.size.width, 1.0), 0.0, 1.0);
		const std::size_t sample = std::min<std::size_t>(source.waveformLeft.size() - 1,
			static_cast<std::size_t>(std::llround(normalizedX * static_cast<CGFloat>(source.waveformLeft.size() - 1))));
		const CGFloat sensitivity = [self settingsForSourceID:source.id].sensitivity;
		const CGFloat tolerance = std::clamp(visual.size.height * 0.10, 8.0, 22.0);
		const CGFloat leftY = NSMidY(visual) + std::clamp(source.waveformLeft[sample] * static_cast<float>(sensitivity), -1.0F, 1.0F) * visual.size.height * 0.40;
		const CGFloat rightY = NSMidY(visual) + std::clamp(source.waveformRight[sample] * static_cast<float>(sensitivity), -1.0F, 1.0F) * visual.size.height * 0.40;
		if (std::abs(localPoint.y - leftY) <= tolerance || std::abs(localPoint.y - rightY) <= tolerance) { return source.id; }
		return NSPointInRect(localPoint, visual) ? source.id : 0;
	}

	constexpr NSInteger firstNote = 36;
	constexpr NSInteger visibleNotes = 48;
	const std::uint64_t historySourceID = source.id == kVIZRCombinedMIDIID && self.selectedSourceID != 0 ? self.selectedSourceID : source.id;
	VIZRVisualizerSourceSettings* historySettings = [self settingsForSourceID:historySourceID];
	const auto spans = VIZRVisibleMIDISpans(source, historySettings.midiHistoryCount);
	if (spans.empty()) { return 0; }
	double beatsVisible = std::clamp(static_cast<double>(historySettings.pianoRollBeats), 4.0, 32.0);
	if (historySettings.midiHistoryCount > 0) {
		beatsVisible = std::max(2.0, source.transportBeat - spans.front()->startBeat + 0.25);
	}
	const double startBeat = source.transportBeat - beatsVisible;
	const CGFloat rowHeight = visual.size.height / visibleNotes;
	for (const auto* spanPointer : spans) {
		const auto& span = *spanPointer;
		if (span.note < firstNote || span.note >= firstNote + visibleNotes) { continue; }
		const double spanEnd = span.active ? std::max(source.transportBeat, span.startBeat + 0.035) : std::max(span.endBeat, span.startBeat + 0.035);
		if (spanEnd < startBeat || span.startBeat > source.transportBeat) { continue; }
		const CGFloat x = visual.origin.x + static_cast<CGFloat>((std::max(span.startBeat, startBeat) - startBeat) / beatsVisible) * visual.size.width;
		const CGFloat right = visual.origin.x + static_cast<CGFloat>((std::min(spanEnd, source.transportBeat) - startBeat) / beatsVisible) * visual.size.width;
		const NSRect noteRect = NSMakeRect(x, visual.origin.y + (span.note - firstNote) * rowHeight + 1.0,
			std::max(2.0, right - x), std::max(1.5, rowHeight - 2.0));
		const std::uint64_t spanSourceID = span.sourceID == 0 ? source.id : span.sourceID;
		VIZRVisualizerSourceSettings* spanSettings = [self settingsForSourceID:spanSourceID];
		NSPoint pointForNote = localPoint;
		if (source.id == kVIZRCombinedMIDIID) {
			pointForNote = [self unrotatedPoint:pointForNote around:NSMakePoint(NSMidX(visual), NSMidY(visual)) rotation:spanSettings.rotation];
			pointForNote = NSMakePoint(NSMidX(visual) + (pointForNote.x - NSMidX(visual) - spanSettings.offsetX) / std::max(spanSettings.widthScale, 0.01),
				NSMidY(visual) + (pointForNote.y - NSMidY(visual) - spanSettings.offsetY) / std::max(spanSettings.heightScale, 0.01));
		}
		if (NSPointInRect(pointForNote, NSInsetRect(noteRect, -5.0, -5.0))) { return spanSourceID; }
	}
	return NSPointInRect(localPoint, visual) ? source.id : 0;
}

- (std::vector<SourceSnapshot>)visibleSources
{
	const auto& all = _cachedSources;
	std::vector<SourceSnapshot> visible;
	const NSInteger filter = self.sourceMenu.indexOfSelectedItem;
	if (filter == VIZRFilterMIDICombined) {
		SourceSnapshot combined;
		combined.id = kVIZRCombinedMIDIID;
		combined.type = static_cast<std::uint32_t>(visualizer::logic::SignalType::MIDI);
		constexpr char label[] = "Combined MIDI";
		std::copy(label, label + sizeof(label) - 1, combined.label.begin());
		std::size_t spanCount = 0;
		for (const auto& source : all) {
			if (!VIZRIsMIDI(source) || ![self settingsForSourceID:source.id].visible) { continue; }
			combined.active = true;
			combined.peak = std::max(combined.peak, source.peak);
			combined.rms = std::max(combined.rms, source.rms);
			combined.transportBeat = std::max(combined.transportBeat, source.transportBeat);
			combined.transportTempo = std::max(combined.transportTempo, source.transportTempo);
			combined.transportPlaying = combined.transportPlaying || source.transportPlaying;
			for (std::size_t note = 0; note < combined.midiNotes.size(); ++note) { combined.midiNotes[note] = std::max(combined.midiNotes[note], source.midiNotes[note]); }
			for (const auto& originalSpan : source.midiNoteSpans) {
				if (originalSpan.sequence == 0 || spanCount >= combined.midiNoteSpans.size()) { continue; }
				auto span = originalSpan;
				if (span.sourceID == 0) { span.sourceID = source.id; }
				combined.midiNoteSpans[spanCount++] = span;
			}
		}
		combined.midiNoteSpanHead = static_cast<std::uint32_t>(spanCount);
		if (combined.active) { visible.push_back(combined); }
		return visible;
	}
	for (const auto& source : all) {
		const bool master = VIZRIsMaster(source);
		const bool midi = VIZRIsMIDI(source);
		const bool include = filter == VIZRFilterAll || (filter == VIZRFilterTracks && !master) ||
			(filter == VIZRFilterMaster && master) || (filter == VIZRFilterAudio && !master && !midi) || (filter == VIZRFilterMIDI && midi);
		if (include && [self settingsForSourceID:source.id].visible) { visible.push_back(source); }
	}
	return visible;
}

- (void)randomize:(id)sender
{
	const auto sources = [self visibleSources];
	[self.sourceStyles removeAllObjects];
	for (NSUInteger index = 0; index < sources.size(); ++index) {
		const auto& source = sources[index];
		const NSInteger audioViews[] = { VIZRVisualSpectrum, VIZRVisualOscilloscope, VIZRVisualSpectrogram, VIZRVisualVectorscope, VIZRVisualMeter, VIZRVisualShader, VIZRVisualMilkDrop };
		const NSInteger midiViews[] = { VIZRVisualPianoRoll, VIZRVisualKeyboard, VIZRVisualShader, VIZRVisualMilkDrop };
		const NSInteger style = VIZRIsMIDI(source) ? midiViews[arc4random_uniform(4)] :
			(VIZRIsMaster(source) ? VIZRVisualMilkDrop : audioViews[arc4random_uniform(7)]);
		self.sourceStyles[@(source.id)] = @(style);
	}
	if (sources.size() <= 1) { [self.layoutMenu selectItemAtIndex:VIZRLayoutFocus]; }
	else if (sources.size() <= 3) { [self.layoutMenu selectItemAtIndex:arc4random_uniform(2) ? VIZRLayoutFocus : VIZRLayoutSplit]; }
	else { const NSInteger choices[] = { VIZRLayoutMosaic, VIZRLayoutStory, VIZRLayoutGrid, VIZRLayoutOrbit }; [self.layoutMenu selectItemAtIndex:choices[arc4random_uniform(4)]]; }
	[self.viewMenu selectItemAtIndex:VIZRVisualAuto];
	[self.paletteMenu selectItemAtIndex:arc4random_uniform(4)];
	self.hueSlider.doubleValue = static_cast<double>(arc4random_uniform(10'000)) / 10'000.0;
	[self setNeedsDisplay:YES];
}

- (NSInteger)styleForSource:(const SourceSnapshot&)source index:(NSUInteger)index
{
	const NSInteger selected = self.viewMenu.indexOfSelectedItem;
	if (selected == 1) { return VIZRVisualOscilloscope; }
	if (selected == 2) { return VIZRVisualPianoRoll; }
	return VIZRIsMIDI(source) ? VIZRVisualPianoRoll : VIZRVisualOscilloscope;
}

- (VIZRVisualizerSpectrogramBuffer*)spectrogramFor:(const SourceSnapshot&)source spectrum:(const Spectrum&)spectrum
{
	NSNumber* key = @(source.id);
	VIZRVisualizerSpectrogramBuffer* buffer = self.spectrograms[key];
	if (buffer == nil) { buffer = [[VIZRVisualizerSpectrogramBuffer alloc] init]; self.spectrograms[key] = buffer; }
	// Advance only for a new non-silent audio buffer. A paused or silent track leaves
	// the image exactly where it was instead of scrolling decorative pixels.
	if (source.frames != buffer->lastFrames && source.peak > 0.0003F) {
		for (std::size_t row = kSpectrogramRows - 1; row > 0; --row) { buffer->rows[row] = buffer->rows[row - 1]; }
		buffer->rows[0] = spectrum;
		buffer->lastFrames = source.frames;
	}
	return buffer;
}

- (BOOL)isFlipped { return NO; }

- (void)mouseDown:(NSEvent*)event
{
	const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
	const NSRect available = [self previewAvailableRect];
	const NSRect canvas = VIZRFittedCanvas(available, self.canvasMenu.indexOfSelectedItem);
	const auto sources = [self visibleSources];
	const auto tiles = VIZRLayoutTiles(self.layoutMenu.indexOfSelectedItem, NSInsetRect(canvas, 12, 12), sources.size());
	for (NSUInteger index = 0; index < sources.size() && index < tiles.size(); ++index) {
		const NSRect tile = [self transformedTile:tiles[index] sourceID:sources[index].id];
		const std::uint64_t targetID = [self visualSourceAtPoint:point source:sources[index] tile:tile];
		if (targetID != 0) {
			self.selectionIsCleared = NO;
			self.selectedSourceID = targetID;
			[self syncSelectedSourceControls];
			VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:targetID];
			self.draggingSourceID = targetID;
			self.dragStartPoint = point;
			self.dragStartOffsetX = settings.offsetX;
			self.dragStartOffsetY = settings.offsetY;
			self.didDrag = NO;
			return;
		}
	}
	// Empty canvas is an intentional deselect, so no stale editing border remains.
	self.draggingSourceID = 0;
	self.selectionIsCleared = YES;
	self.selectedSourceID = 0;
	[self syncSelectedSourceControls];
	[self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent*)event
{
	if (self.draggingSourceID == 0) { [super mouseDragged:event]; return; }
	const NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
	const CGFloat deltaX = point.x - self.dragStartPoint.x;
	const CGFloat deltaY = point.y - self.dragStartPoint.y;
	if (std::abs(deltaX) > 1.0 || std::abs(deltaY) > 1.0) { self.didDrag = YES; }
	VIZRVisualizerSourceSettings* settings = [self settingsForSourceID:self.draggingSourceID];
	settings.offsetX = self.dragStartOffsetX + deltaX;
	settings.offsetY = self.dragStartOffsetY + deltaY;
	if (self.transformSnapButton.state == NSControlStateValueOn) {
		settings.offsetX = VIZRSnap(settings.offsetX, 24.0);
		settings.offsetY = VIZRSnap(settings.offsetY, 24.0);
	}
	self.positionXSlider.doubleValue = settings.offsetX;
	self.positionYSlider.doubleValue = settings.offsetY;
	[self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent*)event
{
	self.draggingSourceID = 0;
	self.didDrag = NO;
	[self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect
{
	const NSRect bounds = self.bounds;
	[[NSColor colorWithCalibratedWhite:0.055 alpha:1.0] setFill];
	NSRectFill(bounds);
	const auto& allSources = _cachedSources;
	const auto sources = [self visibleSources];
	const NSInteger palette = self.paletteMenu.indexOfSelectedItem;
	VIZRDrawText(@"Visualizer", NSMakeRect(24, NSHeight(bounds) - 40, 282, 22), VIZRFont(17, NSFontWeightMedium), [NSColor colorWithWhite:0.90 alpha:1.0]);

	const NSRect available = [self previewAvailableRect];
	const NSRect canvas = VIZRFittedCanvas(available, self.canvasMenu.indexOfSelectedItem);
	NSBezierPath* canvasPath = VIZRCanvasPath(canvas, self.canvasMenu.indexOfSelectedItem);
	[[NSColor colorWithCalibratedWhite:0.008 alpha:1.0] setFill];
	[canvasPath fill];
	[[VIZRColor(0, self.hueSlider.doubleValue, palette, 0.36) colorWithAlphaComponent:0.36] setStroke];
	canvasPath.lineWidth = 1.2;
	[canvasPath stroke];
	if (sources.empty()) {
		NSString* message = allSources.size() == 1 && VIZRIsMaster(allSources.front()) ? @"Master Mix is hidden. Choose “Master only” or “All sources” in the Sources menu." : @"No sources match this filter.";
		VIZRDrawText(message, NSMakeRect(24, NSMidY(canvas), NSWidth(bounds) - 48, 24), VIZRFont(14, NSFontWeightMedium), [NSColor colorWithWhite:0.68 alpha:1.0], NSTextAlignmentCenter);
		return;
	}
	[NSGraphicsContext saveGraphicsState];
	// One clip for the whole canvas—not one per stage—so transformed stages may
	// intentionally overlap and their waveform/note artwork remains visible.
	[canvasPath addClip];
	const auto tiles = VIZRLayoutTiles(self.layoutMenu.indexOfSelectedItem, NSInsetRect(canvas, 12, 12), sources.size());
	auto drawTile = [&](NSUInteger index) {
		const NSRect tile = [self transformedTile:tiles[index] sourceID:sources[index].id];
		[NSGraphicsContext saveGraphicsState];
		NSAffineTransform* transform = [NSAffineTransform transform];
		[transform translateXBy:NSMidX(tile) yBy:NSMidY(tile)];
		[transform rotateByDegrees:[self settingsForSourceID:sources[index].id].rotation];
		[transform translateXBy:-NSMidX(tile) yBy:-NSMidY(tile)];
		[transform concat];
		[self drawSource:sources[index] index:index rect:tile];
		[NSGraphicsContext restoreGraphicsState];
	};
	// Keep a selected stage above the other transparent layers while editing it.
	for (NSUInteger index = 0; index < sources.size() && index < tiles.size(); ++index) {
		const bool selected = sources[index].id == self.selectedSourceID ||
			(sources[index].id == kVIZRCombinedMIDIID && self.sourceMenu.indexOfSelectedItem == VIZRFilterMIDICombined);
		if (!selected) { drawTile(index); }
	}
	for (NSUInteger index = 0; index < sources.size() && index < tiles.size(); ++index) {
		const bool selected = sources[index].id == self.selectedSourceID ||
			(sources[index].id == kVIZRCombinedMIDIID && self.sourceMenu.indexOfSelectedItem == VIZRFilterMIDICombined);
		if (selected) { drawTile(index); }
	}
	[NSGraphicsContext restoreGraphicsState];
}

- (void)drawSource:(const SourceSnapshot&)source index:(NSUInteger)index rect:(NSRect)tile
{
	const NSInteger style = [self styleForSource:source index:index];
	NSColor* accent = [self accentForSourceID:source.id fallbackIndex:index];
	// Stages are transparent visual layers. There is deliberately no per-stage
	// black fill or opaque card, so overlapping artwork is never covered up.
	const NSRect visual = NSInsetRect(NSMakeRect(tile.origin.x, tile.origin.y + 5, tile.size.width, tile.size.height - 30), 8, 5);
	[self drawVisual:style source:source rect:visual accent:accent];
	if (source.id == self.selectedSourceID || (source.id == kVIZRCombinedMIDIID && self.sourceMenu.indexOfSelectedItem == VIZRFilterMIDICombined)) {
		[[accent colorWithAlphaComponent:0.72] setStroke];
		NSBezierPath* selected = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:16.0 yRadius:16.0];
		selected.lineWidth = 1.2;
		[selected stroke];
	}
}

- (void)drawVisual:(NSInteger)style source:(const SourceSnapshot&)source rect:(NSRect)visual accent:(NSColor*)accent
{
	if (VIZRIsMIDI(source) && style != VIZRVisualPianoRoll) { style = VIZRVisualPianoRoll; }
	if (!VIZRIsMIDI(source) && style != VIZRVisualOscilloscope) { style = VIZRVisualOscilloscope; }
	const CGFloat sourceSensitivity = [self settingsForSourceID:source.id].sensitivity;
	const CGFloat audioSensitivity = VIZRIsMIDI(source) ? 1.0 : [self settingsForSourceID:source.id].sensitivity;
	Spectrum spectrum = VIZRSpectrumFor(source);
	if (!VIZRIsMIDI(source)) {
		for (float& value : spectrum) { value = std::clamp(value * static_cast<float>(audioSensitivity), 0.0F, 1.0F); }
	}
	if (style == VIZRVisualOscilloscope) {
		VIZRVisualizerSourceSettings* scopeSettings = [self settingsForSourceID:source.id];
		const NSInteger trailCount = std::clamp<NSInteger>(scopeSettings.scopeTrailCount, 0, 24);
		const NSInteger scopeView = std::clamp<NSInteger>(scopeSettings.scopeViewMode, VIZRScopeOverlay, VIZRScopeXY);
		const CGFloat zoom = std::clamp(scopeSettings.scopeZoom, 0.5, 8.0);
		const std::size_t availablePoints = source.waveformLeft.size();
		const std::size_t visiblePoints = std::clamp<std::size_t>(static_cast<std::size_t>(availablePoints / zoom), 24, availablePoints);
		const std::size_t startPoint = (availablePoints - visiblePoints) / 2;
		NSColor* secondaryScopeColor = scopeSettings.secondaryColor ?: VIZRShiftedColor(accent, 0.34, 1.0);
		auto scopeColor = [&] (NSUInteger channel, NSInteger trail, CGFloat alpha) -> NSColor*
		{
			const CGFloat progress = trailCount == 0 ? 0.0 : static_cast<CGFloat>(trail) / trailCount;
			switch (scopeSettings.scopeColorMode) {
				case VIZRScopeColorSpectrum:
					return VIZRShiftedColor(accent, (progress - 0.5) * 0.72 + channel * 0.06, alpha);
				case VIZRScopeColorRandom:
					return VIZRRandomColor(source.id ^ (channel << 32U) ^ static_cast<std::uint64_t>(trail + 17), alpha);
				case VIZRScopeColorCustom:
					return [[accent blendedColorWithFraction:progress ofColor:secondaryScopeColor] colorWithAlphaComponent:alpha];
				case VIZRScopeColorTrack:
				default:
					return [accent colorWithAlphaComponent:alpha];
			}
		};
		auto drawAxis = [&] (CGFloat y)
		{
			[[NSColor colorWithWhite:0.20 alpha:0.52] setStroke];
			NSBezierPath* axis = [NSBezierPath bezierPath];
			[axis moveToPoint:NSMakePoint(visual.origin.x, y)];
			[axis lineToPoint:NSMakePoint(NSMaxX(visual), y)];
			axis.lineWidth = 0.6;
			[axis stroke];
		};
		auto sampleForLane = [&] (NSInteger lane, std::size_t point, std::size_t offset) -> float
		{
			const auto index = startPoint + (point + offset) % visiblePoints;
			const float left = source.waveformLeft[index];
			const float right = source.waveformRight[index];
			return lane == 0 ? left : (lane == 1 ? right : (left + right) * 0.5F);
		};
		auto drawWaveLine = [&] (NSInteger lane, CGFloat centreY, CGFloat amplitude, CGFloat mainAlpha)
		{
			const NSUInteger colourChannel = lane == 1 ? 1U : 0U;
			for (NSInteger trail = trailCount; trail >= 0; --trail) {
				NSBezierPath* path = [NSBezierPath bezierPath];
				const std::size_t sampleOffset = static_cast<std::size_t>(trail * scopeSettings.scopeTrailSpacing + lane * 2) % visiblePoints;
				for (std::size_t point = 0; point < visiblePoints; ++point) {
					const CGFloat x = visual.origin.x + visual.size.width * point / static_cast<CGFloat>(visiblePoints - 1) - trail * scopeSettings.scopeTrailSpread;
					const auto sample = sampleForLane(lane, point, sampleOffset);
					const CGFloat y = centreY + std::clamp(sample * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * amplitude + trail * scopeSettings.scopeTrailSpread * 0.65;
					point == 0 ? [path moveToPoint:NSMakePoint(x, y)] : [path lineToPoint:NSMakePoint(x, y)];
				}
				const CGFloat fade = trail == 0 ? mainAlpha : scopeSettings.scopeTrailFade *
					(1.0 - 0.86 * static_cast<CGFloat>(trail - 1) / std::max<NSInteger>(1, trailCount));
				[scopeColor(colourChannel, trail, fade) setStroke];
				path.lineWidth = trail == 0 ? scopeSettings.scopeLineWidth : std::max<CGFloat>(0.35, scopeSettings.scopeLineWidth * 0.52);
				[path stroke];
			}
		};
		if (scopeView == VIZRScopeXY) {
			[[NSColor colorWithWhite:0.20 alpha:0.52] setStroke];
			NSBezierPath* horizontal = [NSBezierPath bezierPath]; [horizontal moveToPoint:NSMakePoint(visual.origin.x, NSMidY(visual))]; [horizontal lineToPoint:NSMakePoint(NSMaxX(visual), NSMidY(visual))]; horizontal.lineWidth = 0.6; [horizontal stroke];
			NSBezierPath* vertical = [NSBezierPath bezierPath]; [vertical moveToPoint:NSMakePoint(NSMidX(visual), visual.origin.y)]; [vertical lineToPoint:NSMakePoint(NSMidX(visual), NSMaxY(visual))]; vertical.lineWidth = 0.6; [vertical stroke];
			for (NSInteger trail = trailCount; trail >= 0; --trail) {
				NSBezierPath* path = [NSBezierPath bezierPath];
				const std::size_t sampleOffset = static_cast<std::size_t>(trail * scopeSettings.scopeTrailSpacing) % visiblePoints;
				for (std::size_t point = 0; point < visiblePoints; ++point) {
					const CGFloat x = NSMidX(visual) + std::clamp(sampleForLane(0, point, sampleOffset) * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.width * 0.44 - trail * scopeSettings.scopeTrailSpread;
					const CGFloat y = NSMidY(visual) + std::clamp(sampleForLane(1, point, sampleOffset) * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.height * 0.44 + trail * scopeSettings.scopeTrailSpread * 0.65;
					point == 0 ? [path moveToPoint:NSMakePoint(x, y)] : [path lineToPoint:NSMakePoint(x, y)];
				}
				const CGFloat fade = trail == 0 ? 0.96 : scopeSettings.scopeTrailFade *
					(1.0 - 0.86 * static_cast<CGFloat>(trail - 1) / std::max<NSInteger>(1, trailCount));
				[scopeColor(0, trail, fade) setStroke];
				path.lineWidth = trail == 0 ? scopeSettings.scopeLineWidth : std::max<CGFloat>(0.35, scopeSettings.scopeLineWidth * 0.52);
				[path stroke];
			}
		} else if (scopeView == VIZRScopeMono) {
			drawAxis(NSMidY(visual));
			drawWaveLine(2, NSMidY(visual), visual.size.height * 0.40, 0.96);
		} else if (scopeView == VIZRScopeSplit) {
			drawAxis(visual.origin.y + visual.size.height * 0.25);
			drawAxis(visual.origin.y + visual.size.height * 0.75);
			drawWaveLine(0, visual.origin.y + visual.size.height * 0.25, visual.size.height * 0.19, 0.96);
			drawWaveLine(1, visual.origin.y + visual.size.height * 0.75, visual.size.height * 0.19, 0.72);
		} else {
			drawAxis(NSMidY(visual));
			drawWaveLine(0, NSMidY(visual), visual.size.height * 0.40, 0.96);
			drawWaveLine(1, NSMidY(visual), visual.size.height * 0.40, 0.42);
		}
		return;
	}
	if (style == VIZRVisualSpectrum) {
		const CGFloat width = visual.size.width / kSpectrumBins;
		for (std::size_t bin = 0; bin < kSpectrumBins; ++bin) {
			const CGFloat height = visual.size.height * spectrum[bin];
			[[accent colorWithAlphaComponent:0.20 + spectrum[bin] * 0.80] setFill];
			[[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(visual.origin.x + bin * width + 1.0, visual.origin.y, std::max(1.0, width - 2.0), height) xRadius:1.5 yRadius:1.5] fill];
		}
		return;
	}
	if (style == VIZRVisualSpectrogram) {
		VIZRVisualizerSpectrogramBuffer* buffer = [self spectrogramFor:source spectrum:spectrum];
		const CGFloat cellWidth = visual.size.width / kSpectrumBins;
		const CGFloat cellHeight = visual.size.height / kSpectrogramRows;
		for (std::size_t row = 0; row < kSpectrogramRows; ++row) {
			for (std::size_t bin = 0; bin < kSpectrumBins; ++bin) {
				[VIZRHeat(buffer->rows[row][bin], accent) setFill];
				NSRectFill(NSMakeRect(visual.origin.x + bin * cellWidth, NSMaxY(visual) - (row + 1) * cellHeight, cellWidth + 0.5, cellHeight + 0.5));
			}
		}
		return;
	}
	if (style == VIZRVisualVectorscope) {
		[[NSColor colorWithWhite:0.18 alpha:0.5] setStroke];
		NSBezierPath* horizontal = [NSBezierPath bezierPath]; [horizontal moveToPoint:NSMakePoint(visual.origin.x, NSMidY(visual))]; [horizontal lineToPoint:NSMakePoint(NSMaxX(visual), NSMidY(visual))]; [horizontal stroke];
		NSBezierPath* vertical = [NSBezierPath bezierPath]; [vertical moveToPoint:NSMakePoint(NSMidX(visual), visual.origin.y)]; [vertical lineToPoint:NSMakePoint(NSMidX(visual), NSMaxY(visual))]; [vertical stroke];
		[[accent colorWithAlphaComponent:0.56] setFill];
		for (std::size_t point = 0; point < source.waveformLeft.size(); ++point) {
			const CGFloat x = NSMidX(visual) + std::clamp(source.waveformLeft[point] * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.width * 0.42;
			const CGFloat y = NSMidY(visual) + std::clamp(source.waveformRight[point] * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.height * 0.42;
			NSRectFill(NSMakeRect(x, y, 1.6, 1.6));
		}
		return;
	}
	if (style == VIZRVisualMeter) {
		const CGFloat peakHeight = visual.size.height * source.peak;
		const CGFloat rmsHeight = visual.size.height * source.rms;
		[[accent colorWithAlphaComponent:0.94] setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(visual) - 32, visual.origin.y, 26, peakHeight) xRadius:5 yRadius:5] fill];
		[[accent colorWithAlphaComponent:0.35] setFill]; [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMidX(visual) + 6, visual.origin.y, 26, rmsHeight) xRadius:5 yRadius:5] fill];
		VIZRDrawText([NSString stringWithFormat:@"PEAK %.1f dB", 20.0 * log10(std::max(source.peak, 0.000001F))], NSMakeRect(visual.origin.x, NSMaxY(visual) - 24, visual.size.width, 16), [NSFont monospacedSystemFontOfSize:10 weight:NSFontWeightMedium], [NSColor colorWithWhite:0.70 alpha:1.0], NSTextAlignmentCenter);
		return;
	}
	if (style == VIZRVisualKeyboard) {
		const NSUInteger firstNote = 36;
		const NSUInteger notes = 48;
		const CGFloat width = visual.size.width / notes;
		for (NSUInteger offset = 0; offset < notes; ++offset) {
			const NSUInteger note = firstNote + offset;
			const float velocity = source.midiNotes[note];
			NSRect key = NSMakeRect(visual.origin.x + offset * width + 0.5, visual.origin.y + visual.size.height * 0.13, std::max(1.0, width - 1.0), visual.size.height * 0.67);
			[[accent colorWithAlphaComponent:velocity > 0 ? 0.30 + velocity * 0.70 : 0.08] setFill];
			[[NSBezierPath bezierPathWithRoundedRect:key xRadius:2 yRadius:2] fill];
		}
		return;
	}
	if (style == VIZRVisualShader) {
		// CPU-rendered procedural shader mode. Every control point comes from the
		// latest PCM spectrum/waveform or active MIDI velocities; there is no clock
		// phase, so a silent/idle source produces no autonomous motion.
		float midiEnergy = 0.0F;
		for (const float velocity : source.midiNotes) { midiEnergy = std::max(midiEnergy, velocity * static_cast<float>(sourceSensitivity)); }
		if (std::max(VIZREnergy(source, self.gainSlider.doubleValue), midiEnergy) <= 0.0003F) { return; }
		if (VIZRIsMIDI(source)) {
			for (NSUInteger note = 0; note < source.midiNotes.size(); ++note) {
				const CGFloat amount = std::clamp(source.midiNotes[note] * static_cast<float>(sourceSensitivity), 0.0F, 1.0F);
				if (amount <= 0.001) { continue; }
				const CGFloat centreX = visual.origin.x + visual.size.width * note / static_cast<CGFloat>(source.midiNotes.size() - 1);
				const CGFloat centreY = NSMidY(visual) + (static_cast<CGFloat>((note % 12) - 6) / 6.0) * visual.size.height * 0.14;
				const CGFloat width = 10.0 + amount * 34.0;
				const CGFloat height = 24.0 + amount * visual.size.height * 0.48;
				NSBezierPath* shard = [NSBezierPath bezierPath];
				[shard moveToPoint:NSMakePoint(centreX - width * 0.5, centreY)];
				[shard lineToPoint:NSMakePoint(centreX, centreY + height * 0.5)];
				[shard lineToPoint:NSMakePoint(centreX + width * 0.5, centreY)];
				[shard lineToPoint:NSMakePoint(centreX, centreY - height * 0.5)];
				[shard closePath];
				[[accent colorWithAlphaComponent:0.12 + amount * 0.58] setFill]; [shard fill];
				[[accent colorWithAlphaComponent:0.28 + amount * 0.64] setStroke]; shard.lineWidth = 0.8; [shard stroke];
			}
			return;
		}
		constexpr NSUInteger columns = 24;
		for (NSUInteger column = 0; column < columns; ++column) {
			const std::size_t bin = column * kSpectrumBins / columns;
			const std::size_t sample = column * source.waveformLeft.size() / columns;
			const float midi = source.midiNotes[(column * 5) % source.midiNotes.size()];
			const CGFloat amount = std::max({ static_cast<CGFloat>(spectrum[bin]), static_cast<CGFloat>(std::abs(source.waveformLeft[sample] * static_cast<float>(audioSensitivity))), static_cast<CGFloat>(midi) });
			if (amount <= 0.001) { continue; }
			const CGFloat x0 = visual.origin.x + visual.size.width * column / columns;
			const CGFloat x1 = visual.origin.x + visual.size.width * (column + 1) / columns;
			const CGFloat ridge = NSMidY(visual) + std::clamp(source.waveformLeft[sample] * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.height * 0.32;
			const CGFloat height = amount * visual.size.height * 0.46;
			NSBezierPath* shard = [NSBezierPath bezierPath];
			[shard moveToPoint:NSMakePoint(x0, ridge - height * 0.26)];
			[shard lineToPoint:NSMakePoint((x0 + x1) * 0.5, ridge + height)];
			[shard lineToPoint:NSMakePoint(x1, ridge - height * 0.38)];
			[shard lineToPoint:NSMakePoint((x0 + x1) * 0.5, ridge - height)];
			[shard closePath];
			[[accent colorWithAlphaComponent:0.05 + amount * 0.50] setFill];
			[shard fill];
			[[accent colorWithAlphaComponent:0.18 + amount * 0.55] setStroke]; shard.lineWidth = 0.55; [shard stroke];
		}
		return;
	}
	if (style == VIZRVisualMilkDrop) {
		// Native MilkDrop-style radial preset. It is signal-derived rather than a
		// time animation: PCM controls the rings and waveform, MIDI controls spokes.
		float midiEnergy = 0.0F;
		for (const float velocity : source.midiNotes) { midiEnergy = std::max(midiEnergy, velocity * static_cast<float>(sourceSensitivity)); }
		if (std::max(VIZREnergy(source, self.gainSlider.doubleValue), midiEnergy) <= 0.0003F) { return; }
		const NSPoint centre = NSMakePoint(NSMidX(visual), NSMidY(visual));
		const CGFloat radius = std::min(visual.size.width, visual.size.height) * 0.19;
		if (VIZRIsMIDI(source)) {
			for (NSUInteger note = 0; note < source.midiNotes.size(); ++note) {
				const CGFloat amount = std::clamp(source.midiNotes[note] * static_cast<float>(sourceSensitivity), 0.0F, 1.0F);
				if (amount <= 0.001) { continue; }
				const CGFloat angle = static_cast<CGFloat>(2.0 * M_PI * note / source.midiNotes.size() - M_PI_2);
				const CGFloat outer = radius + amount * std::min(visual.size.width, visual.size.height) * 0.42;
				const NSPoint start = NSMakePoint(centre.x + std::cos(angle) * radius, centre.y + std::sin(angle) * radius);
				const NSPoint end = NSMakePoint(centre.x + std::cos(angle) * outer, centre.y + std::sin(angle) * outer);
				[[accent colorWithAlphaComponent:0.22 + amount * 0.74] setStroke];
				NSBezierPath* ray = [NSBezierPath bezierPath]; [ray moveToPoint:start]; [ray lineToPoint:end]; ray.lineWidth = 1.0 + amount * 3.0; [ray stroke];
			}
			[[accent colorWithAlphaComponent:0.18 + midiEnergy * 0.28] setFill];
			[[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(centre.x - radius, centre.y - radius, radius * 2.0, radius * 2.0)] fill];
			return;
		}
		for (std::size_t bin = 0; bin < kSpectrumBins; ++bin) {
			const CGFloat angle = static_cast<CGFloat>(2.0 * M_PI * bin / kSpectrumBins - M_PI_2);
			const CGFloat midi = source.midiNotes[(bin * 2) % source.midiNotes.size()];
			const CGFloat amount = std::max(static_cast<CGFloat>(spectrum[bin]), midi);
			if (amount <= 0.001) { continue; }
			const CGFloat inner = radius;
			const CGFloat outer = radius + amount * std::min(visual.size.width, visual.size.height) * 0.38;
			const NSPoint start = NSMakePoint(centre.x + std::cos(angle) * inner, centre.y + std::sin(angle) * inner);
			const NSPoint end = NSMakePoint(centre.x + std::cos(angle) * outer, centre.y + std::sin(angle) * outer);
			[[accent colorWithAlphaComponent:0.18 + amount * 0.76] setStroke];
			NSBezierPath* ray = [NSBezierPath bezierPath]; [ray moveToPoint:start]; [ray lineToPoint:end]; ray.lineWidth = 1.0 + amount * 2.8; [ray stroke];
		}
		NSBezierPath* wave = [NSBezierPath bezierPath];
		for (std::size_t point = 0; point < source.waveformLeft.size(); ++point) {
			const CGFloat angle = static_cast<CGFloat>(2.0 * M_PI * point / source.waveformLeft.size() - M_PI_2);
			const CGFloat radial = radius + std::clamp(source.waveformLeft[point] * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * std::min(visual.size.width, visual.size.height) * 0.20;
			const NSPoint position = NSMakePoint(centre.x + std::cos(angle) * radial, centre.y + std::sin(angle) * radial);
			point == 0 ? [wave moveToPoint:position] : [wave lineToPoint:position];
		}
		[wave closePath]; [[accent colorWithAlphaComponent:0.96] setStroke]; wave.lineWidth = 1.3; [wave stroke];
		return;
	}

	// Transport piano roll: notes are the only drawn element. Their horizontal
	// position scrolls with Logic transport and their width is real note duration.
	constexpr NSInteger firstNote = 36;
	constexpr NSInteger visibleNotes = 48;
	const double currentBeat = source.transportBeat;
	const std::uint64_t historySourceID = source.id == kVIZRCombinedMIDIID && self.selectedSourceID != 0 ? self.selectedSourceID : source.id;
	VIZRVisualizerSourceSettings* historySettings = [self settingsForSourceID:historySourceID];
	const auto spans = VIZRVisibleMIDISpans(source, historySettings.midiHistoryCount);
	double beatsVisible = std::clamp(static_cast<double>(historySettings.pianoRollBeats), 4.0, 32.0);
	if (historySettings.midiHistoryCount > 0 && !spans.empty()) {
		const double earliestBeat = spans.front()->startBeat;
		beatsVisible = std::max(2.0, currentBeat - earliestBeat + 0.25);
	}
	// The right edge is the transport playhead. Notes arrive there and travel
	// left, without an additional playhead line or grid drawn over the roll.
	const double startBeat = currentBeat - beatsVisible;
	const double endBeat = startBeat + beatsVisible;
	const CGFloat rowHeight = visual.size.height / visibleNotes;
	for (const auto* spanPointer : spans) {
		const auto& span = *spanPointer;
		if (span.sequence == 0 || span.note < firstNote || span.note >= firstNote + visibleNotes) { continue; }
		const double spanEnd = span.active ? std::max(currentBeat, span.startBeat + 0.035) : std::max(span.endBeat, span.startBeat + 0.035);
		if (spanEnd < startBeat || span.startBeat > endBeat) { continue; }
		const CGFloat x = visual.origin.x + static_cast<CGFloat>((std::max(span.startBeat, startBeat) - startBeat) / beatsVisible) * visual.size.width;
		const CGFloat right = visual.origin.x + static_cast<CGFloat>((std::min(spanEnd, endBeat) - startBeat) / beatsVisible) * visual.size.width;
		const CGFloat y = visual.origin.y + (span.note - firstNote) * rowHeight + 1.0;
		const std::uint64_t spanSourceID = span.sourceID == 0 ? source.id : span.sourceID;
		VIZRVisualizerSourceSettings* sourceSettings = [self settingsForSourceID:spanSourceID];
		NSColor* noteAccent = source.id == kVIZRCombinedMIDIID ? [self accentForSourceID:spanSourceID fallbackIndex:static_cast<NSUInteger>(spanSourceID % 13U)] : accent;
		NSColor* lowNoteColor = sourceSettings.color ?: noteAccent;
		NSColor* highNoteColor = sourceSettings.secondaryColor ?: VIZRShiftedColor(lowNoteColor, 0.34, 1.0);
		switch (sourceSettings.midiColorMode) {
			case VIZRMIDIColorSpectrum:
				noteAccent = VIZRShiftedColor(lowNoteColor,
					(static_cast<CGFloat>(span.note % 12U) / 11.0 - 0.5) * sourceSettings.midiHueSpread, 1.0);
				break;
			case VIZRMIDIColorGradient:
				noteAccent = [lowNoteColor blendedColorWithFraction:std::clamp<CGFloat>(
					static_cast<CGFloat>(span.note - firstNote) / (visibleNotes - 1), 0.0, 1.0) ofColor:highNoteColor];
				break;
			case VIZRMIDIColorRandom:
				noteAccent = VIZRRandomColor(span.sequence ^ spanSourceID ^ (static_cast<std::uint64_t>(span.note) << 24U), 1.0);
				break;
			case VIZRMIDIColorCustom:
				noteAccent = [lowNoteColor blendedColorWithFraction:static_cast<CGFloat>(span.note % 12U) / 11.0 ofColor:highNoteColor];
				break;
			case VIZRMIDIColorTrack:
			default:
				break;
		}
		NSRect noteRect = NSMakeRect(x, y, std::max(2.0, right - x), std::max(1.5, rowHeight - 2.0));
		if (source.id == kVIZRCombinedMIDIID) {
			noteRect = NSMakeRect(NSMidX(visual) + (noteRect.origin.x - NSMidX(visual)) * sourceSettings.widthScale + sourceSettings.offsetX,
				NSMidY(visual) + (noteRect.origin.y - NSMidY(visual)) * sourceSettings.heightScale + sourceSettings.offsetY,
				noteRect.size.width * sourceSettings.widthScale, noteRect.size.height * sourceSettings.heightScale);
		}
		const CGFloat noteEnergy = std::clamp(static_cast<CGFloat>(span.velocity) / 127.0 * sourceSettings.sensitivity, 0.0, 1.0);
		noteAccent = [noteAccent blendedColorWithFraction:(1.0 - noteEnergy) * sourceSettings.midiVelocityColor * 0.72
			ofColor:NSColor.blackColor];
		const CGFloat alpha = 0.25 + noteEnergy * 0.72;
		const BOOL rotateCombinedTrack = source.id == kVIZRCombinedMIDIID && std::abs(sourceSettings.rotation) > 0.001;
		if (rotateCombinedTrack) {
			[NSGraphicsContext saveGraphicsState];
			NSAffineTransform* noteTransform = [NSAffineTransform transform];
			[noteTransform translateXBy:NSMidX(visual) yBy:NSMidY(visual)];
			[noteTransform rotateByDegrees:sourceSettings.rotation];
			[noteTransform translateXBy:-NSMidX(visual) yBy:-NSMidY(visual)];
			[noteTransform concat];
		}
		[[noteAccent colorWithAlphaComponent:alpha] setFill];
		NSRectFill(noteRect);
		if (rotateCombinedTrack) { [NSGraphicsContext restoreGraphicsState]; }
	}
}

@end

@interface VIZRVisualizerViewFactory : NSObject <AUCocoaUIBase>
@end
@implementation VIZRVisualizerViewFactory
- (unsigned)interfaceVersion { return 0; }
- (NSView*)uiViewForAudioUnit:(AudioUnit)audioUnit withSize:(NSSize)preferredSize
{
	const CGFloat requestedWidth = preferredSize.width > 0.0 ? preferredSize.width : 1200.0;
	const CGFloat requestedHeight = preferredSize.height > 0.0 ? preferredSize.height : 920.0;
	const NSSize size = NSMakeSize(std::clamp(requestedWidth, 820.0, 2560.0),
		std::clamp(requestedHeight, 620.0, 1800.0));
	return [[VIZRVisualizerView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) audioUnit:audioUnit];
}
- (NSString*)description { return @"Visualizer View"; }
@end
