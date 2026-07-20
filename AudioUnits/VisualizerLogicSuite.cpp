// Visualizer Studio for Logic Pro.
// All components in this file are exported by one .component bundle, which lets the
// Master Visualizer read source taps directly inside Logic's process.

#include <AudioToolbox/AUCocoaUIView.h>
#include <AudioUnitSDK/AUBase.h>
#include <AudioUnitSDK/AUEffectBase.h>
#include <AudioUnitSDK/AUPlugInDispatch.h>

#include "LogicSourceRegistry.h"

#include <CoreMIDI/MIDIServices.h>
#include <mach/mach_time.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>

namespace {

using visualizer::logic::SignalType;
using visualizer::logic::SourceWriter;

constexpr std::array<AUChannelInfo, 8> kChannelLayouts{ {
	{ 1, 1 }, { 2, 2 }, { 3, 3 }, { 4, 4 }, { 5, 5 }, { 6, 6 }, { 7, 7 }, { 8, 8 }
} };

// Read-only diagnostic used by the automated host smoke test. Logic does not need
// this property; the plugin UI reads the same registry directly.
constexpr AudioUnitPropertyID kVIZRSourceCountProperty = 7001;

struct Level {
	float peak{};
	float rms{};
	UInt32 samples{};
	std::array<float, visualizer::logic::kWaveformSize> left{};
	std::array<float, visualizer::logic::kWaveformSize> right{};
};

Level copyAndMeasure(const AudioBufferList& input, AudioBufferList& output)
{
	Level level;
	const UInt32 bufferCount = std::min(input.mNumberBuffers, output.mNumberBuffers);
	bool capturedLeft = false;
	bool capturedRight = false;
	for (UInt32 bufferIndex = 0; bufferIndex < bufferCount; ++bufferIndex) {
		const AudioBuffer& inputBuffer = input.mBuffers[bufferIndex];
		AudioBuffer& outputBuffer = output.mBuffers[bufferIndex];
		if (inputBuffer.mData != nullptr) {
			const auto* values = static_cast<const Float32*>(inputBuffer.mData);
			const UInt32 valueCount = inputBuffer.mDataByteSize / sizeof(Float32);
			const UInt32 channels = std::max<UInt32>(1, inputBuffer.mNumberChannels);
			const UInt32 frameCount = valueCount / channels;
			for (UInt32 sampleIndex = 0; sampleIndex < valueCount; ++sampleIndex) {
				const float value = values[sampleIndex];
				level.peak = std::max(level.peak, std::abs(value));
				level.rms += value * value;
			}
			level.samples += valueCount;
			if (frameCount > 0 && bufferIndex == 0) {
				for (std::size_t point = 0; point < visualizer::logic::kWaveformSize; ++point) {
					const UInt32 frame = std::min<UInt32>(frameCount - 1,
						static_cast<UInt32>(point * static_cast<std::uint64_t>(frameCount) / visualizer::logic::kWaveformSize));
					level.left[point] = values[frame * channels];
					if (channels >= 2) { level.right[point] = values[frame * channels + 1]; }
				}
				capturedLeft = true;
				capturedRight = channels >= 2;
			} else if (frameCount > 0 && bufferIndex == 1 && !capturedRight) {
				for (std::size_t point = 0; point < visualizer::logic::kWaveformSize; ++point) {
					const UInt32 frame = std::min<UInt32>(frameCount - 1,
						static_cast<UInt32>(point * static_cast<std::uint64_t>(frameCount) / visualizer::logic::kWaveformSize));
					level.right[point] = values[frame * channels];
				}
				capturedRight = true;
			}
		}
		if (inputBuffer.mData != outputBuffer.mData && inputBuffer.mData != nullptr && outputBuffer.mData != nullptr) {
			const UInt32 bytes = std::min(inputBuffer.mDataByteSize, outputBuffer.mDataByteSize);
			std::memcpy(outputBuffer.mData, inputBuffer.mData, bytes);
		}
	}
	if (capturedLeft && !capturedRight) { level.right = level.left; }
	level.rms = level.samples == 0 ? 0.0F : std::sqrt(level.rms / static_cast<float>(level.samples));
	return level;
}

void updateLabel(SourceWriter& telemetry, CFStringRef name)
{
	if (name == nullptr) {
		return;
	}
	std::array<char, visualizer::logic::kLabelCapacity> utf8{};
	if (CFStringGetCString(name, utf8.data(), static_cast<CFIndex>(utf8.size()), kCFStringEncodingUTF8)) {
		telemetry.setLabel(utf8.data());
	}
}

CFBundleRef suiteBundle()
{
	return CFBundleGetBundleWithIdentifier(CFSTR("com.vizr.visualizer.logic-suite"));
}

} // namespace

class VisualizerAudioSource final : public ausdk::AUEffectBase {
public:
	explicit VisualizerAudioSource(AudioComponentInstance instance) : AUEffectBase(instance, true) {}

	UInt32 SupportedNumChannels(const AUChannelInfo** outInfo) override
	{
		if (outInfo != nullptr) { *outInfo = kChannelLayouts.data(); }
		return static_cast<UInt32>(kChannelLayouts.size());
	}

	OSStatus ProcessBufferLists(AudioUnitRenderActionFlags& actionFlags, const AudioBufferList& input,
		AudioBufferList& output, UInt32 frames) AUSDK_RTSAFE override
	{
		const Level level = copyAndMeasure(input, output);
		const UInt64 totalFrames = framesRendered_.fetch_add(frames, std::memory_order_relaxed) + frames;
		telemetry_.publishAudio(level.peak, level.rms, input.mNumberBuffers, totalFrames, level.left, level.right);
		if (level.peak > 0.0F) { actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence; }
		return noErr;
	}

	OSStatus SetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		const void* data, UInt32 dataSize) override
	{
		if (scope == kAudioUnitScope_Global && element == 0 && data != nullptr && dataSize == sizeof(CFStringRef) &&
			(propertyID == kAudioUnitProperty_ContextName || propertyID == kAudioUnitProperty_NickName)) {
			const auto name = *static_cast<CFStringRef const*>(data);
			if (propertyID == kAudioUnitProperty_ContextName) {
				hasContextName_ = name != nullptr;
				updateLabel(telemetry_, name);
			} else if (!hasContextName_) {
				updateLabel(telemetry_, name);
			}
			return noErr;
		}
		return AUEffectBase::SetProperty(propertyID, scope, element, data, dataSize);
	}

private:
	std::atomic<UInt64> framesRendered_{ 0 };
	bool hasContextName_{ false };
	SourceWriter telemetry_{ SignalType::Audio, "Audio Source" };
};

class VisualizerMIDISource final : public ausdk::AUBase {
public:
	// One silent output bus gives Logic a render clock while MIDI travels via the output callback.
	explicit VisualizerMIDISource(AudioComponentInstance instance) : AUBase(instance, 0, 1)
	{
		mach_timebase_info_data_t timebase{};
		mach_timebase_info(&timebase);
		hostTicksToSeconds_ = static_cast<double>(timebase.numer) / static_cast<double>(timebase.denom) / 1'000'000'000.0;
		beatAnchorHostTime_.store(mach_continuous_time(), std::memory_order_relaxed);
	}

	bool StreamFormatWritable(AudioUnitScope, AudioUnitElement) override { return false; }
	bool CanScheduleParameters() const noexcept AUSDK_RTSAFE override { return false; }

	OSStatus MIDIEvent(UInt32 status, UInt32 data1, UInt32 data2, UInt32 offset) AUSDK_RTSAFE override
	{
		const UInt8 statusByte = static_cast<UInt8>(status & 0xFFU);
		const UInt8 firstDataByte = static_cast<UInt8>(data1 & 0x7FU);
		const UInt8 secondDataByte = static_cast<UInt8>(data2 & 0x7FU);
		const UInt8 messageType = statusByte & 0xF0U;
		const UInt8 length = (messageType == 0xC0U || messageType == 0xD0U) ? 2 : 3;
		const UInt64 eventNumber = eventCount_.fetch_add(1, std::memory_order_relaxed) + 1;
		double tempo = currentTempo_.load(std::memory_order_relaxed);
		const double sampleRate = sampleRate_.load(std::memory_order_relaxed);
		const std::uint64_t now = mach_continuous_time();
		auto studioClock = visualizer::logic::gRegistry.transportClock(now, hostTicksToSeconds_);
		if (!studioClock.valid) {
			const std::uint64_t anchor = beatAnchorHostTime_.load(std::memory_order_relaxed);
			const double elapsed = now >= anchor ? static_cast<double>(now - anchor) * hostTicksToSeconds_ : 0.0;
			const double initialVisualBeat = currentBeat_.load(std::memory_order_relaxed) + elapsed * tempo / 60.0;
			// A MIDI-only graph may receive events before Logic renders either Studio
			// or the silent MIDI output bus. Let that first event establish the shared
			// timeline so all taps and the UI agree without an Audio Source wake-up.
			visualizer::logic::gRegistry.publishTransportClock(initialVisualBeat, tempo, false, now,
				hostTicksToSeconds_, false);
			studioClock = visualizer::logic::gRegistry.transportClock(now, hostTicksToSeconds_);
		}
		double eventBeat = 0.0;
		if (studioClock.valid) {
			tempo = studioClock.tempo;
			eventBeat = studioClock.beat;
		} else {
			const std::uint64_t anchor = beatAnchorHostTime_.load(std::memory_order_relaxed);
			const double elapsed = now >= anchor ? static_cast<double>(now - anchor) * hostTicksToSeconds_ : 0.0;
			eventBeat = currentBeat_.load(std::memory_order_relaxed) + elapsed * tempo / 60.0;
		}
		eventBeat += static_cast<double>(offset) * tempo / (60.0 * std::max(sampleRate, 1.0));
		telemetry_.publishMIDI(statusByte, firstDataByte, secondDataByte, eventNumber, eventBeat);

		const UInt32 write = writeIndex_.load(std::memory_order_relaxed);
		const UInt32 read = readIndex_.load(std::memory_order_acquire);
		if (write - read >= kQueueCapacity) { return noErr; }
		events_[write % kQueueCapacity] = { statusByte, firstDataByte, secondDataByte, length, offset, eventNumber };
		writeIndex_.store(write + 1, std::memory_order_release);
		return noErr;
	}

	OSStatus GetPropertyInfo(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		UInt32& dataSize, bool& writable) override
	{
		if (scope == kAudioUnitScope_Global && element == 0) {
			if (propertyID == kAudioUnitProperty_MIDIOutputCallbackInfo) {
				dataSize = sizeof(CFArrayRef); writable = false; return noErr;
			}
			if (propertyID == kAudioUnitProperty_MIDIOutputCallback) {
				dataSize = sizeof(AUMIDIOutputCallbackStruct); writable = true; return noErr;
			}
		}
		return AUBase::GetPropertyInfo(propertyID, scope, element, dataSize, writable);
	}

	OSStatus GetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element, void* data) override
	{
		if (propertyID == kAudioUnitProperty_MIDIOutputCallbackInfo && scope == kAudioUnitScope_Global && element == 0) {
			const void* values[] = { CFSTR("Visualizer MIDI Source Output") };
			*static_cast<CFArrayRef*>(data) = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
			return noErr;
		}
		return AUBase::GetProperty(propertyID, scope, element, data);
	}

	OSStatus SetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		const void* data, UInt32 dataSize) override
	{
		if (propertyID == kAudioUnitProperty_MIDIOutputCallback && scope == kAudioUnitScope_Global && element == 0) {
			if (dataSize != sizeof(AUMIDIOutputCallbackStruct)) { return kAudioUnitErr_InvalidPropertyValue; }
			std::memcpy(&outputCallback_, data, sizeof(outputCallback_));
			return noErr;
		}
		if (scope == kAudioUnitScope_Global && element == 0 && data != nullptr && dataSize == sizeof(CFStringRef) &&
			(propertyID == kAudioUnitProperty_ContextName || propertyID == kAudioUnitProperty_NickName)) {
			const auto name = *static_cast<CFStringRef const*>(data);
			if (propertyID == kAudioUnitProperty_ContextName) {
				hasContextName_ = name != nullptr;
				updateLabel(telemetry_, name);
			} else if (!hasContextName_) {
				updateLabel(telemetry_, name);
			}
			return noErr;
		}
		return AUBase::SetProperty(propertyID, scope, element, data, dataSize);
	}

	OSStatus Render(AudioUnitRenderActionFlags&, const AudioTimeStamp& timeStamp, UInt32) AUSDK_RTSAFE override
	{
		const AudioStreamBasicDescription streamFormat = GetStreamFormat(kAudioUnitScope_Output, 0);
		const double sampleRate = streamFormat.mSampleRate > 1.0 ? streamFormat.mSampleRate : 44100.0;
		double beat = currentBeat_.load(std::memory_order_relaxed);
		double tempo = currentTempo_.load(std::memory_order_relaxed);
		Boolean playing = false;
		Boolean transportChanged = false;
		Boolean cycling = false;
		double timelineSample = 0.0;
		double cycleStart = 0.0;
		double cycleEnd = 0.0;
		const bool hasBeat = CallHostBeatAndTempo(&beat, &tempo) == noErr;
		const bool hasTransport = CallHostTransportState(&playing, &transportChanged, &timelineSample,
			&cycling, &cycleStart, &cycleEnd) == noErr;
		if (!hasBeat) {
			const double samplePosition = (timeStamp.mFlags & kAudioTimeStampSampleTimeValid) != 0U ? timeStamp.mSampleTime : timelineSample;
			beat = samplePosition * tempo / (60.0 * sampleRate);
		}
		if (!hasTransport) { playing = (timeStamp.mFlags & kAudioTimeStampSampleTimeValid) != 0U; }
		const auto studioClock = visualizer::logic::gRegistry.transportClock(mach_continuous_time(), hostTicksToSeconds_);
		if (studioClock.valid) {
			beat = studioClock.beat;
			tempo = studioClock.tempo;
			playing = studioClock.playing;
		}
		currentBeat_.store(beat, std::memory_order_relaxed);
		currentTempo_.store(tempo > 1.0 ? tempo : 120.0, std::memory_order_relaxed);
		sampleRate_.store(sampleRate, std::memory_order_relaxed);
		beatAnchorHostTime_.store(mach_continuous_time(), std::memory_order_relaxed);
		const bool isPlaying = playing != false;
		// MIDIEvent already records each note against the shared monotonic visual
		// clock. Never clear or republish the queue at a transport boundary: Logic
		// may deliver the first events before its Play callback, which previously
		// moved those notes onto two incompatible timelines or erased them entirely.
		telemetry_.publishMIDITransport(beat, tempo, isPlaying);

		const UInt32 write = writeIndex_.load(std::memory_order_acquire);
		UInt32 read = readIndex_.load(std::memory_order_relaxed);
		if (read == write) { return noErr; }
		alignas(8) std::array<std::byte, 4096> packetStorage{};
		auto* packetList = reinterpret_cast<MIDIPacketList*>(packetStorage.data());
		MIDIPacket* packet = MIDIPacketListInit(packetList);
		while (read != write) {
			const Event& event = events_[read % kQueueCapacity];
			const UInt8 bytes[] = { event.status, event.data1, event.data2 };
			if (outputCallback_.midiOutputCallback != nullptr) {
				MIDIPacket* added = MIDIPacketListAdd(packetList, packetStorage.size(), packet,
					static_cast<MIDITimeStamp>(event.offset), event.length, bytes);
				if (added == nullptr) { break; }
				packet = added;
			}
			++read;
		}
		if (read != readIndex_.load(std::memory_order_relaxed) && outputCallback_.midiOutputCallback != nullptr) {
			const OSStatus status = outputCallback_.midiOutputCallback(outputCallback_.userData, &timeStamp, 0, packetList);
			if (status != noErr) { return status; }
		}
		readIndex_.store(read, std::memory_order_release);
		return noErr;
	}

private:
	struct Event { UInt8 status; UInt8 data1; UInt8 data2; UInt8 length; UInt32 offset; UInt64 sequence; };
	static constexpr UInt32 kQueueCapacity = 512;
	std::array<Event, kQueueCapacity> events_{};
	std::atomic<UInt32> writeIndex_{ 0 };
	std::atomic<UInt32> readIndex_{ 0 };
	std::atomic<UInt64> eventCount_{ 0 };
	std::atomic<double> currentBeat_{ 0.0 };
	std::atomic<double> currentTempo_{ 120.0 };
	std::atomic<double> sampleRate_{ 44100.0 };
	std::atomic<std::uint64_t> beatAnchorHostTime_{ 0 };
	double hostTicksToSeconds_{ 1.0e-9 };
	AUMIDIOutputCallbackStruct outputCallback_{};
	bool hasContextName_{ false };
	SourceWriter telemetry_{ SignalType::MIDI, "MIDI Source" };
};

class VisualizerStudioMaster final : public ausdk::AUEffectBase {
public:
	explicit VisualizerStudioMaster(AudioComponentInstance instance) : AUEffectBase(instance, true)
	{
		mach_timebase_info_data_t timebase{};
		mach_timebase_info(&timebase);
		hostTicksToSeconds_ = static_cast<double>(timebase.numer) / static_cast<double>(timebase.denom) / 1'000'000'000.0;
	}

	UInt32 SupportedNumChannels(const AUChannelInfo** outInfo) override
	{
		if (outInfo != nullptr) { *outInfo = kChannelLayouts.data(); }
		return static_cast<UInt32>(kChannelLayouts.size());
	}

	OSStatus ProcessBufferLists(AudioUnitRenderActionFlags& actionFlags, const AudioBufferList& input,
		AudioBufferList& output, UInt32 frames) AUSDK_RTSAFE override
	{
		double beat = lastClockBeat_;
		double tempo = lastClockTempo_;
		Boolean playing = false;
		Boolean transportChanged = false;
		Boolean cycling = false;
		double timelineSample = 0.0;
		double cycleStart = 0.0;
		double cycleEnd = 0.0;
		const bool hasBeat = CallHostBeatAndTempo(&beat, &tempo) == noErr;
		const bool hasTransport = CallHostTransportState(&playing, &transportChanged, &timelineSample,
			&cycling, &cycleStart, &cycleEnd) == noErr;
		const AudioStreamBasicDescription format = GetStreamFormat(kAudioUnitScope_Output, 0);
		const double sampleRate = format.mSampleRate > 1.0 ? format.mSampleRate : 44100.0;
		if (!hasBeat) {
			beat = clockInitialized_ && lastClockPlaying_
				? lastClockBeat_ + static_cast<double>(frames) * lastClockTempo_ / (60.0 * sampleRate)
				: timelineSample * tempo / (60.0 * sampleRate);
		}
		if (!hasTransport) { playing = lastClockPlaying_; }
		const bool isPlaying = playing != false;
		const double expectedBeat = lastClockBeat_ + (lastClockPlaying_
			? static_cast<double>(frames) * lastClockTempo_ / (60.0 * sampleRate) : 0.0);
		const bool discontinuity = !clockInitialized_ || transportChanged != false || isPlaying != lastClockPlaying_ ||
			(isPlaying && std::abs(beat - expectedBeat) > 0.5);
		visualizer::logic::gRegistry.publishTransportClock(beat, tempo, isPlaying, mach_continuous_time(),
			hostTicksToSeconds_, discontinuity);
		lastClockBeat_ = beat;
		lastClockTempo_ = tempo > 1.0 ? tempo : 120.0;
		lastClockPlaying_ = isPlaying;
		clockInitialized_ = true;
		const Level level = copyAndMeasure(input, output);
		const UInt64 totalFrames = framesRendered_.fetch_add(frames, std::memory_order_relaxed) + frames;
		telemetry_.publishAudio(level.peak, level.rms, input.mNumberBuffers, totalFrames, level.left, level.right);
		if (level.peak > 0.0F) { actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence; }
		return noErr;
	}

	OSStatus GetPropertyInfo(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		UInt32& dataSize, bool& writable) override
	{
		if (propertyID == kVIZRSourceCountProperty && scope == kAudioUnitScope_Global && element == 0) {
			dataSize = sizeof(UInt32);
			writable = false;
			return noErr;
		}
		if (propertyID == kAudioUnitProperty_CocoaUI && scope == kAudioUnitScope_Global && element == 0) {
			dataSize = sizeof(AudioUnitCocoaViewInfo);
			writable = false;
			return noErr;
		}
		return AUEffectBase::GetPropertyInfo(propertyID, scope, element, dataSize, writable);
	}

	OSStatus GetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element, void* data) override
	{
		if (propertyID == kVIZRSourceCountProperty && scope == kAudioUnitScope_Global && element == 0) {
			*static_cast<UInt32*>(data) = static_cast<UInt32>(visualizer::logic::gRegistry.snapshots().size());
			return noErr;
		}
		if (propertyID == kAudioUnitProperty_CocoaUI && scope == kAudioUnitScope_Global && element == 0) {
			auto* viewInfo = static_cast<AudioUnitCocoaViewInfo*>(data);
			CFBundleRef bundle = suiteBundle();
			if (bundle == nullptr) { return kAudioUnitErr_InvalidProperty; }
			viewInfo->mCocoaAUViewBundleLocation = CFBundleCopyBundleURL(bundle);
			viewInfo->mCocoaAUViewClass[0] = reinterpret_cast<CFStringRef>(CFRetain(CFSTR("VIZRVisualizerViewFactory")));
			return noErr;
		}
		return AUEffectBase::GetProperty(propertyID, scope, element, data);
	}

private:
	std::atomic<UInt64> framesRendered_{ 0 };
	double lastClockBeat_{};
	double lastClockTempo_{ 120.0 };
	double hostTicksToSeconds_{ 1.0e-9 };
	bool lastClockPlaying_{};
	bool clockInitialized_{};
	SourceWriter telemetry_{ SignalType::Master, "Master Mix" };
};

AUSDK_COMPONENT_ENTRY(ausdk::AUBaseFactory, VisualizerAudioSource)
AUSDK_COMPONENT_ENTRY(ausdk::AUMIDIEffectFactory, VisualizerMIDISource)
AUSDK_COMPONENT_ENTRY(ausdk::AUBaseFactory, VisualizerStudioMaster)
