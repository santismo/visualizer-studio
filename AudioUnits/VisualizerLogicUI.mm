#import <Cocoa/Cocoa.h>
#import <AudioToolbox/AUCocoaUIView.h>

#include "LogicSourceRegistry.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <vector>

namespace {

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

@interface VIZRSpectrogramBuffer : NSObject {
@public
	std::array<Spectrum, kSpectrogramRows> rows;
	std::uint64_t lastFrames;
}
@end
@implementation VIZRSpectrogramBuffer @end

// Source IDs encode the source type in their high bits, so they do not fit in
// NSControl's NSInteger tag. Keep the full identifier directly on controls.
@interface VIZRSourceListButton : NSButton
@property(nonatomic) std::uint64_t visualizerSourceID;
@end
@implementation VIZRSourceListButton @end

@interface VIZRSourceSettings : NSObject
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
@property(nonatomic) NSInteger noteShape;
@property(nonatomic) NSInteger emojiIndex;
@property(nonatomic) BOOL visible;
@property(nonatomic, copy) NSColor* color;
@end
@implementation VIZRSourceSettings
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
		_noteShape = VIZRNoteBar;
		_emojiIndex = -1;
		_visible = YES;
	}
	return self;
}
@end

@interface VIZRVisualizerView : NSView {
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
@property(nonatomic, strong) NSColorWell* colorWell;
@property(nonatomic, strong) NSButton* visibilityButton;
@property(nonatomic, strong) NSButton* resetTransformButton;
@property(nonatomic, strong) NSButton* transformSnapButton;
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
@property(nonatomic, strong) NSTextField* emojiLabel;
@property(nonatomic, strong) NSTextField* midiHistoryLabel;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, NSNumber*>* sourceStyles;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, VIZRSpectrogramBuffer*>* spectrograms;
@property(nonatomic, strong) NSMutableDictionary<NSNumber*, VIZRSourceSettings*>* sourceSettings;
@property(nonatomic, strong) NSMutableArray<NSNumber*>* trackMenuIDs;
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
	menu.target = self;
	menu.action = @selector(changeControl:);
	[self addSubview:menu];
	return menu;
}

- (NSTextField*)inspectorLabel:(NSString*)title
{
	NSTextField* label = [NSTextField labelWithString:title];
	label.font = [NSFont monospacedSystemFontOfSize:9 weight:NSFontWeightBold];
	label.textColor = [NSColor colorWithWhite:0.58 alpha:1.0];
	[_inspectorPanel addSubview:label];
	return label;
}

- (instancetype)initWithFrame:(NSRect)frame audioUnit:(AudioUnit)audioUnit
{
	self = [super initWithFrame:frame];
	if (self == nil) { return nil; }
	_audioUnit = audioUnit;
	_sourceStyles = [NSMutableDictionary dictionary];
	_spectrograms = [NSMutableDictionary dictionary];
	_sourceSettings = [NSMutableDictionary dictionary];
	_trackMenuIDs = [NSMutableArray array];
	self.wantsLayer = YES;
	self.layer.backgroundColor = NSColor.blackColor.CGColor;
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
	_trackMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
	_trackMenu.target = self;
	_trackMenu.action = @selector(selectTrack:);
	[_trackMenu addItemWithTitle:@"Track: waiting…"];
	[self addSubview:_trackMenu];
	_gainSlider = [NSSlider sliderWithValue:1.0 minValue:0.4 maxValue:2.0 target:self action:@selector(changeControl:)];
	_gainSlider.continuous = YES;
	[self addSubview:_gainSlider];
	_hueSlider = [NSSlider sliderWithValue:0.0 minValue:0.0 maxValue:1.0 target:self action:@selector(changeControl:)];
	_hueSlider.continuous = YES;
	[self addSubview:_hueSlider];
	_sensitivitySlider = [NSSlider sliderWithValue:1.0 minValue:0.5 maxValue:3.0 target:self action:@selector(changeControl:)];
	_sensitivitySlider.continuous = YES;
	_sensitivitySlider.action = @selector(changeSensitivity:);
	[self addSubview:_sensitivitySlider];
	_scaleSlider = [NSSlider sliderWithValue:1.0 minValue:0.10 maxValue:12.0 target:self action:@selector(changeScale:)];
	_scaleSlider.continuous = YES;
	[self addSubview:_scaleSlider];
	_rotationSlider = [NSSlider sliderWithValue:0.0 minValue:-180.0 maxValue:180.0 target:self action:@selector(changeRotation:)];
	_rotationSlider.continuous = YES;
	[self addSubview:_rotationSlider];
	_positionXSlider = [NSSlider sliderWithValue:0.0 minValue:-600.0 maxValue:600.0 target:self action:@selector(changePosition:)];
	_positionXSlider.continuous = YES;
	[self addSubview:_positionXSlider];
	_positionYSlider = [NSSlider sliderWithValue:0.0 minValue:-600.0 maxValue:600.0 target:self action:@selector(changePosition:)];
	_positionYSlider.continuous = YES;
	[self addSubview:_positionYSlider];
	_randomButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_randomButton.title = @"Smart arrange";
	_randomButton.bezelStyle = NSBezelStyleTexturedRounded;
	_randomButton.target = self;
	_randomButton.action = @selector(randomize:);
	[self addSubview:_randomButton];
	_inspectorPanel = [[NSBox alloc] initWithFrame:NSZeroRect];
	_inspectorPanel.title = @"TRACK SETTINGS";
	_inspectorPanel.titlePosition = NSAtTop;
	_inspectorPanel.boxType = NSBoxCustom;
	_inspectorPanel.borderColor = [NSColor colorWithCalibratedWhite:0.20 alpha:0.75];
	_inspectorPanel.fillColor = [NSColor colorWithCalibratedWhite:0.026 alpha:0.96];
	_inspectorPanel.cornerRadius = 12.0;
	[self addSubview:_inspectorPanel];
	_selectedSourceLabel = [NSTextField labelWithString:@"Select a preview"];
	_selectedSourceLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
	_selectedSourceLabel.textColor = NSColor.whiteColor;
	[_inspectorPanel addSubview:_selectedSourceLabel];
	_visibilityButton = [NSButton checkboxWithTitle:@"Visible" target:self action:@selector(changeVisibility:)];
	_visibilityButton.font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
	[_inspectorPanel addSubview:_visibilityButton];
	_colorLabel = [self inspectorLabel:@"COLOR"];
	_colorWell = [[NSColorWell alloc] initWithFrame:NSZeroRect];
	_colorWell.target = self;
	_colorWell.action = @selector(changeColor:);
	[_inspectorPanel addSubview:_colorWell];
	_sensitivityLabel = [self inspectorLabel:@"SENSITIVITY"];
	_sizeLabel = [self inspectorLabel:@"SIZE"];
	_rotationLabel = [self inspectorLabel:@"ROTATION"];
	_positionLabel = [self inspectorLabel:@"POSITION X / Y"];
	_midiHistoryLabel = [self inspectorLabel:@"MIDI HISTORY"];
	_emojiLabel = [self inspectorLabel:@""];
	[_inspectorPanel addSubview:_sensitivitySlider];
	[_inspectorPanel addSubview:_scaleSlider];
	[_inspectorPanel addSubview:_rotationSlider];
	[_inspectorPanel addSubview:_positionXSlider];
	[_inspectorPanel addSubview:_positionYSlider];
	[_inspectorPanel addSubview:_midiHistoryMenu];
	_resetTransformButton = [[NSButton alloc] initWithFrame:NSZeroRect];
	_resetTransformButton.title = @"Reset transform";
	_resetTransformButton.bezelStyle = NSBezelStyleTexturedRounded;
	_resetTransformButton.target = self;
	_resetTransformButton.action = @selector(resetTransform:);
	[_inspectorPanel addSubview:_resetTransformButton];
	_transformSnapButton = [NSButton checkboxWithTitle:@"Snap: 24 px / 15°" target:self action:@selector(changeTransformSnap:)];
	_transformSnapButton.font = [NSFont systemFontOfSize:10 weight:NSFontWeightMedium];
	[_inspectorPanel addSubview:_transformSnapButton];
	_sourceListContent = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 230, 1)];
	_sourceListScroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
	_sourceListScroll.hasVerticalScroller = YES;
	_sourceListScroll.drawsBackground = NO;
	_sourceListScroll.borderType = NSNoBorder;
	_sourceListScroll.documentView = _sourceListContent;
	[_inspectorPanel addSubview:_sourceListScroll];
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
	__weak VIZRVisualizerView* weakSelf = self;
	_refreshTimer = [NSTimer timerWithTimeInterval:(1.0 / 60.0) repeats:YES block:^(NSTimer* _) { [weakSelf refreshSourcesAndDisplay]; }];
	[[NSRunLoop mainRunLoop] addTimer:_refreshTimer forMode:NSRunLoopCommonModes];
	[self refreshSourcesAndDisplay];
	return self;
}

- (void)dealloc { [_refreshTimer invalidate]; }

- (void)layout
{
	[super layout];
	const CGFloat width = NSWidth(self.bounds);
	const CGFloat top = NSHeight(self.bounds) - 43.0;
	_sourceMenu.frame = NSMakeRect(std::max(305.0, width - 895.0), top, 132.0, 26.0);
	_viewMenu.frame = NSMakeRect(std::max(443.0, width - 757.0), top, 138.0, 26.0);
	_canvasMenu.frame = NSMakeRect(std::max(587.0, width - 613.0), top, 122.0, 26.0);
	_paletteMenu.frame = NSMakeRect(std::max(692.0, width - 488.0), top, 78.0, 26.0);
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
	_resetTransformButton.frame = NSMakeRect(inset, panelHeight - 430.0, panelInnerWidth, 26.0);
	_sourceListScroll.frame = NSMakeRect(inset, 14.0, panelInnerWidth, std::max(92.0, panelHeight - 456.0));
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

- (VIZRSourceSettings*)settingsForSourceID:(std::uint64_t)sourceID
{
	NSNumber* key = @(sourceID);
	VIZRSourceSettings* settings = self.sourceSettings[key];
	if (settings == nil) { settings = [[VIZRSourceSettings alloc] init]; self.sourceSettings[key] = settings; }
	return settings;
}

- (NSColor*)accentForSourceID:(std::uint64_t)sourceID fallbackIndex:(NSUInteger)index
{
	VIZRSourceSettings* settings = [self settingsForSourceID:sourceID];
	return settings.color ?: VIZRColor(index, self.hueSlider.doubleValue, self.paletteMenu.indexOfSelectedItem);
}

- (NSRect)previewAvailableRect
{
	const CGFloat width = std::max(150.0, NSWidth(self.bounds) - 330.0);
	return NSMakeRect(24.0, 55.0, width, std::max(90.0, NSHeight(self.bounds) - 131.0));
}

- (void)syncSelectedSourceControls
{
	if (self.selectedSourceID == 0) {
		self.selectedSourceLabel.stringValue = @"No preview selected";
		self.midiHistoryLabel.hidden = YES;
		self.midiHistoryMenu.hidden = YES;
		return;
	}
	VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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
	self.midiHistoryLabel.hidden = !selectedMIDI;
	self.midiHistoryMenu.hidden = !selectedMIDI;
}

- (std::uint64_t)sourceIDForControl:(NSControl*)control
{
	if ([control isKindOfClass:[VIZRSourceListButton class]]) {
		return [(VIZRSourceListButton*)control visualizerSourceID];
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
		VIZRSourceListButton* toggle = [[VIZRSourceListButton alloc] initWithFrame:NSZeroRect];
		[toggle setButtonType:NSButtonTypeSwitch];
		toggle.title = @"";
		toggle.target = self;
		toggle.action = @selector(changeVisibility:);
		toggle.visualizerSourceID = sourceID;
		toggle.state = [self settingsForSourceID:sourceID].visible ? NSControlStateValueOn : NSControlStateValueOff;
		toggle.frame = NSMakeRect(0, y + 4.0, 20.0, 20.0);
		[self.sourceListContent addSubview:toggle];
		VIZRSourceListButton* select = [[VIZRSourceListButton alloc] initWithFrame:NSZeroRect];
		select.title = VIZRSourceName(source);
		select.target = self;
		select.action = @selector(selectInspectorSource:);
		select.visualizerSourceID = sourceID;
		select.bezelStyle = NSBezelStyleTexturedRounded;
		select.alignment = NSTextAlignmentLeft;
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
	// Read the audio-thread registry once per display frame. Reusing this
	// immutable copy throughout the frame prevents UI reads from starving the
	// real-time publisher while it captures waveform/MIDI data.
	_cachedSources = visualizer::logic::gRegistry.snapshots();
	[self refreshTrackMenuWithSources:_cachedSources];
	[self setNeedsDisplay:YES];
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
		VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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
		VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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
	VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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

- (void)changeColor:(id)sender
{
	if (self.selectedSourceID != 0) { [self settingsForSourceID:self.selectedSourceID].color = self.colorWell.color; }
	[self setNeedsDisplay:YES];
}

- (void)changeVisibility:(NSButton*)sender
{
	const std::uint64_t sourceID = sender == self.visibilityButton ? self.selectedSourceID : [self sourceIDForControl:sender];
	if (sourceID == 0) { return; }
	VIZRSourceSettings* settings = [self settingsForSourceID:sourceID];
	settings.visible = sender.state == NSControlStateValueOn;
	self.selectionIsCleared = NO;
	self.selectedSourceID = sourceID;
	[self syncSelectedSourceControls];
	[self refreshInspectorSourceList:_cachedSources];
	[self setNeedsDisplay:YES];
}

- (void)resetTransform:(id)sender
{
	if (self.selectedSourceID == 0) { return; }
	VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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
		VIZRSourceSettings* settings = [self settingsForSourceID:self.selectedSourceID];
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
	VIZRSourceSettings* settings = [self settingsForSourceID:sourceID];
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
		return (std::abs(localPoint.y - leftY) <= tolerance || std::abs(localPoint.y - rightY) <= tolerance) ? source.id : 0;
	}

	constexpr NSInteger firstNote = 36;
	constexpr NSInteger visibleNotes = 48;
	const std::uint64_t historySourceID = source.id == kVIZRCombinedMIDIID && self.selectedSourceID != 0 ? self.selectedSourceID : source.id;
	VIZRSourceSettings* historySettings = [self settingsForSourceID:historySourceID];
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
		VIZRSourceSettings* spanSettings = [self settingsForSourceID:spanSourceID];
		NSPoint pointForNote = localPoint;
		if (source.id == kVIZRCombinedMIDIID) {
			pointForNote = [self unrotatedPoint:pointForNote around:NSMakePoint(NSMidX(visual), NSMidY(visual)) rotation:spanSettings.rotation];
			pointForNote = NSMakePoint(NSMidX(visual) + (pointForNote.x - NSMidX(visual) - spanSettings.offsetX) / std::max(spanSettings.widthScale, 0.01),
				NSMidY(visual) + (pointForNote.y - NSMidY(visual) - spanSettings.offsetY) / std::max(spanSettings.heightScale, 0.01));
		}
		if (NSPointInRect(pointForNote, NSInsetRect(noteRect, -5.0, -5.0))) { return spanSourceID; }
	}
	return 0;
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

- (VIZRSpectrogramBuffer*)spectrogramFor:(const SourceSnapshot&)source spectrum:(const Spectrum&)spectrum
{
	NSNumber* key = @(source.id);
	VIZRSpectrogramBuffer* buffer = self.spectrograms[key];
	if (buffer == nil) { buffer = [[VIZRSpectrogramBuffer alloc] init]; self.spectrograms[key] = buffer; }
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
			// The selected visual is a toggle: a second click removes the editing
			// border without needing an empty area of canvas to be available.
			if (targetID == self.selectedSourceID) {
				self.draggingSourceID = 0;
				self.selectionIsCleared = YES;
				self.selectedSourceID = 0;
				[self syncSelectedSourceControls];
				[self setNeedsDisplay:YES];
				return;
			}
			self.selectionIsCleared = NO;
			self.selectedSourceID = targetID;
			[self syncSelectedSourceControls];
			VIZRSourceSettings* settings = [self settingsForSourceID:targetID];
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
	VIZRSourceSettings* settings = [self settingsForSourceID:self.draggingSourceID];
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
	[[NSColor colorWithCalibratedRed:0.006 green:0.010 blue:0.024 alpha:1.0] setFill];
	NSRectFill(bounds);
	const auto& allSources = _cachedSources;
	const auto sources = [self visibleSources];
	const NSInteger palette = self.paletteMenu.indexOfSelectedItem;
	VIZRDrawText(@"V I S U A L I Z E R   S T U D I O", NSMakeRect(24, NSHeight(bounds) - 40, 282, 22), [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightBold], VIZRColor(0, self.hueSlider.doubleValue, palette, 0.94));

	const NSRect available = [self previewAvailableRect];
	const NSRect canvas = VIZRFittedCanvas(available, self.canvasMenu.indexOfSelectedItem);
	NSBezierPath* canvasPath = VIZRCanvasPath(canvas, self.canvasMenu.indexOfSelectedItem);
	[[NSColor colorWithCalibratedWhite:0.018 alpha:1.0] setFill];
	[canvasPath fill];
	[[VIZRColor(0, self.hueSlider.doubleValue, palette, 0.36) colorWithAlphaComponent:0.36] setStroke];
	canvasPath.lineWidth = 1.2;
	[canvasPath stroke];
	if (sources.empty()) {
		NSString* message = allSources.size() == 1 && VIZRIsMaster(allSources.front()) ? @"Master Mix is hidden. Choose “Master only” or “All sources” in the Sources menu." : @"No sources match this filter.";
		VIZRDrawText(message, NSMakeRect(24, NSMidY(canvas), NSWidth(bounds) - 48, 24), [NSFont systemFontOfSize:14 weight:NSFontWeightMedium], [NSColor colorWithWhite:0.68 alpha:1.0], NSTextAlignmentCenter);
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
		[[NSColor colorWithWhite:0.20 alpha:0.52] setStroke];
		NSBezierPath* axis = [NSBezierPath bezierPath]; [axis moveToPoint:NSMakePoint(visual.origin.x, NSMidY(visual))]; [axis lineToPoint:NSMakePoint(NSMaxX(visual), NSMidY(visual))]; axis.lineWidth = 0.6; [axis stroke];
		for (NSUInteger channel = 0; channel < 2; ++channel) {
			const auto& values = channel == 0 ? source.waveformLeft : source.waveformRight;
			NSBezierPath* path = [NSBezierPath bezierPath];
			for (std::size_t point = 0; point < values.size(); ++point) {
				const CGFloat x = visual.origin.x + visual.size.width * point / static_cast<CGFloat>(values.size() - 1);
				const CGFloat y = NSMidY(visual) + std::clamp(values[point] * static_cast<float>(audioSensitivity), -1.0F, 1.0F) * visual.size.height * 0.40;
				point == 0 ? [path moveToPoint:NSMakePoint(x, y)] : [path lineToPoint:NSMakePoint(x, y)];
			}
			[[accent colorWithAlphaComponent:channel == 0 ? 0.96 : 0.42] setStroke]; path.lineWidth = channel == 0 ? 1.45 : 0.9; [path stroke];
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
		VIZRSpectrogramBuffer* buffer = [self spectrogramFor:source spectrum:spectrum];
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
	VIZRSourceSettings* historySettings = [self settingsForSourceID:historySourceID];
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
		VIZRSourceSettings* sourceSettings = [self settingsForSourceID:spanSourceID];
		NSColor* noteAccent = source.id == kVIZRCombinedMIDIID ? [self accentForSourceID:spanSourceID fallbackIndex:static_cast<NSUInteger>(spanSourceID % 13U)] : accent;
		NSRect noteRect = NSMakeRect(x, y, std::max(2.0, right - x), std::max(1.5, rowHeight - 2.0));
		if (source.id == kVIZRCombinedMIDIID) {
			noteRect = NSMakeRect(NSMidX(visual) + (noteRect.origin.x - NSMidX(visual)) * sourceSettings.widthScale + sourceSettings.offsetX,
				NSMidY(visual) + (noteRect.origin.y - NSMidY(visual)) * sourceSettings.heightScale + sourceSettings.offsetY,
				noteRect.size.width * sourceSettings.widthScale, noteRect.size.height * sourceSettings.heightScale);
		}
		const CGFloat noteEnergy = std::clamp(static_cast<CGFloat>(span.velocity) / 127.0 * sourceSettings.sensitivity, 0.0, 1.0);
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
	const NSSize size = NSMakeSize(std::max<CGFloat>(preferredSize.width, 1200.0), std::max<CGFloat>(preferredSize.height, 740.0));
	return [[VIZRVisualizerView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height) audioUnit:audioUnit];
}
- (NSString*)description { return @"Visualizer Studio View"; }
@end
