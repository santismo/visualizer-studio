// Visualizer Audio Tap — a transparent Audio Unit v2 effect for Logic Pro.
// It never changes samples; it measures peak/RMS while the host renders the track.

#include <AudioUnitSDK/AUBase.h>
#include <AudioUnitSDK/AUEffectBase.h>
#include "TelemetryBridge.h"

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>

class VisualizerAudioTap final : public ausdk::AUEffectBase {
public:
	explicit VisualizerAudioTap(AudioComponentInstance instance) : AUEffectBase(instance, true) {}

	UInt32 SupportedNumChannels(const AUChannelInfo** outInfo) override
	{
		if (outInfo != nullptr) {
			*outInfo = kChannelLayouts.data();
		}
		return static_cast<UInt32>(kChannelLayouts.size());
	}

	OSStatus ProcessBufferLists(AudioUnitRenderActionFlags& actionFlags, const AudioBufferList& input,
		AudioBufferList& output, UInt32 frames) AUSDK_RTSAFE override
	{
		float peak = 0.0F;
		double sumOfSquares = 0.0;
		UInt32 samples = 0;

		const UInt32 bufferCount = std::min(input.mNumberBuffers, output.mNumberBuffers);
		for (UInt32 bufferIndex = 0; bufferIndex < bufferCount; ++bufferIndex) {
			const AudioBuffer& inputBuffer = input.mBuffers[bufferIndex];
			AudioBuffer& outputBuffer = output.mBuffers[bufferIndex];

			if (inputBuffer.mData != nullptr) {
				const auto* values = static_cast<const Float32*>(inputBuffer.mData);
				const UInt32 valueCount = inputBuffer.mDataByteSize / sizeof(Float32);
				for (UInt32 sampleIndex = 0; sampleIndex < valueCount; ++sampleIndex) {
					const float value = values[sampleIndex];
					peak = std::max(peak, std::abs(value));
					sumOfSquares += static_cast<double>(value) * static_cast<double>(value);
				}
				samples += valueCount;
			}

			// AUEffectBase normally aliases buffers for in-place effects. This copy only executes
			// when a host chooses separate input/output buffers.
			if (inputBuffer.mData != outputBuffer.mData && inputBuffer.mData != nullptr && outputBuffer.mData != nullptr) {
				const UInt32 bytes = std::min(inputBuffer.mDataByteSize, outputBuffer.mDataByteSize);
				std::memcpy(outputBuffer.mData, inputBuffer.mData, bytes);
			}
		}

		lastPeak.store(peak, std::memory_order_relaxed);
		const float rms = samples == 0 ? 0.0F : static_cast<float>(std::sqrt(sumOfSquares / samples));
		lastRMS.store(rms, std::memory_order_relaxed);
		const UInt64 totalFrames = framesRendered.fetch_add(frames, std::memory_order_relaxed) + frames;
		telemetry.Publish(peak, rms, input.mNumberBuffers, totalFrames);
		if (peak > 0.0F) {
			actionFlags &= ~kAudioUnitRenderAction_OutputIsSilence;
		}
		return noErr;
	}

	OSStatus SetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		const void* data, UInt32 dataSize) override
	{
		const OSStatus result = AUEffectBase::SetProperty(propertyID, scope, element, data, dataSize);
		if (result != noErr || scope != kAudioUnitScope_Global || element != 0 ||
			dataSize != sizeof(CFStringRef)) {
			return result;
		}

		const auto name = *static_cast<CFStringRef const*>(data);
		if (propertyID == kAudioUnitProperty_ContextName) {
			hasContextName_ = name != nullptr;
			if (name != nullptr) {
				UpdateTapLabel(name);
			}
		} else if (propertyID == kAudioUnitProperty_NickName && !hasContextName_ && name != nullptr) {
			UpdateTapLabel(name);
		}
		return result;
	}

private:
	void UpdateTapLabel(CFStringRef name)
	{
		std::array<char, visualizer::telemetry::kLabelCapacity> utf8{};
		if (CFStringGetCString(name, utf8.data(), static_cast<CFIndex>(utf8.size()), kCFStringEncodingUTF8)) {
			telemetry.SetLabel(utf8.data());
		}
	}

	static constexpr std::array<AUChannelInfo, 8> kChannelLayouts{ {
		{ 1, 1 }, { 2, 2 }, { 3, 3 }, { 4, 4 }, { 5, 5 }, { 6, 6 }, { 7, 7 }, { 8, 8 }
	} };
	std::atomic<float> lastPeak{ 0.0F };
	std::atomic<float> lastRMS{ 0.0F };
	std::atomic<UInt64> framesRendered{ 0 };
	bool hasContextName_{ false };
	visualizer::telemetry::Writer telemetry;
};

AUSDK_COMPONENT_ENTRY(ausdk::AUBaseFactory, VisualizerAudioTap)
