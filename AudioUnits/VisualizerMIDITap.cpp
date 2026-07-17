// Visualizer MIDI Tap — a pass-through MIDI processor for Logic Pro.
// It records note/control activity for Visualizer Studio and forwards short MIDI messages.

#include <AudioUnitSDK/AUBase.h>
#include <AudioUnitSDK/AUPlugInDispatch.h>
#include "TelemetryBridge.h"

#include <CoreMIDI/MIDIServices.h>

#include <array>
#include <atomic>
#include <cstddef>
#include <cstring>

class VisualizerMIDITap final : public ausdk::AUBase {
public:
	// MIDI leaves through kAudioUnitProperty_MIDIOutputCallback. The output bus is a silent
	// render clock: Logic drives it every cycle so queued MIDI can be emitted downstream.
	explicit VisualizerMIDITap(AudioComponentInstance instance) : AUBase(instance, 0, 1) {}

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
		telemetry_.Publish(static_cast<float>(firstDataByte) / 127.0F,
			static_cast<float>(secondDataByte) / 127.0F, 1, eventNumber);

		const UInt32 write = writeIndex_.load(std::memory_order_relaxed);
		const UInt32 read = readIndex_.load(std::memory_order_acquire);
		if (write - read >= kQueueCapacity) {
			return noErr; // Maintain the musical path: drop telemetry before blocking audio.
		}
		events_[write % kQueueCapacity] = { statusByte, firstDataByte, secondDataByte, length, offset };
		writeIndex_.store(write + 1, std::memory_order_release);
		return noErr;
	}

	OSStatus GetPropertyInfo(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		UInt32& dataSize, bool& writable) override
	{
		if (scope == kAudioUnitScope_Global && element == 0) {
			if (propertyID == kAudioUnitProperty_MIDIOutputCallbackInfo) {
				dataSize = sizeof(CFArrayRef);
				writable = false;
				return noErr;
			}
			if (propertyID == kAudioUnitProperty_MIDIOutputCallback) {
				dataSize = sizeof(AUMIDIOutputCallbackStruct);
				writable = true;
				return noErr;
			}
		}
		return AUBase::GetPropertyInfo(propertyID, scope, element, dataSize, writable);
	}

	OSStatus GetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		void* data) override
	{
		if (propertyID == kAudioUnitProperty_MIDIOutputCallbackInfo && scope == kAudioUnitScope_Global && element == 0) {
			const void* values[] = { CFSTR("Visualizer MIDI Output") };
			*static_cast<CFArrayRef*>(data) = CFArrayCreate(kCFAllocatorDefault, values, 1, &kCFTypeArrayCallBacks);
			return noErr;
		}
		return AUBase::GetProperty(propertyID, scope, element, data);
	}

	OSStatus SetProperty(AudioUnitPropertyID propertyID, AudioUnitScope scope, AudioUnitElement element,
		const void* data, UInt32 dataSize) override
	{
		if (propertyID == kAudioUnitProperty_MIDIOutputCallback && scope == kAudioUnitScope_Global && element == 0) {
			if (dataSize != sizeof(AUMIDIOutputCallbackStruct)) {
				return kAudioUnitErr_InvalidPropertyValue;
			}
			std::memcpy(&outputCallback_, data, sizeof(outputCallback_));
			return noErr;
		}
		const OSStatus result = AUBase::SetProperty(propertyID, scope, element, data, dataSize);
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

	OSStatus Render(AudioUnitRenderActionFlags&, const AudioTimeStamp& timeStamp, UInt32) AUSDK_RTSAFE override
	{
		const UInt32 write = writeIndex_.load(std::memory_order_acquire);
		UInt32 read = readIndex_.load(std::memory_order_relaxed);
		if (read == write) {
			return noErr;
		}
		if (outputCallback_.midiOutputCallback == nullptr) {
			readIndex_.store(write, std::memory_order_release);
			return noErr;
		}

		alignas(8) std::array<std::byte, 4096> packetStorage{};
		auto* packetList = reinterpret_cast<MIDIPacketList*>(packetStorage.data());
		MIDIPacket* packet = MIDIPacketListInit(packetList);
		while (read != write) {
			const Event& event = events_[read % kQueueCapacity];
			const UInt8 bytes[] = { event.status, event.data1, event.data2 };
			MIDIPacket* added = MIDIPacketListAdd(packetList, packetStorage.size(), packet,
				static_cast<MIDITimeStamp>(event.offset), event.length, bytes);
			if (added == nullptr) {
				break;
			}
			packet = added;
			++read;
		}
		if (read != readIndex_.load(std::memory_order_relaxed)) {
			const OSStatus status = outputCallback_.midiOutputCallback(outputCallback_.userData, &timeStamp, 0, packetList);
			if (status != noErr) {
				return status;
			}
			readIndex_.store(read, std::memory_order_release);
		}
		return noErr;
	}

private:
	void UpdateTapLabel(CFStringRef name)
	{
		std::array<char, visualizer::telemetry::kLabelCapacity> utf8{};
		if (CFStringGetCString(name, utf8.data(), static_cast<CFIndex>(utf8.size()), kCFStringEncodingUTF8)) {
			telemetry_.SetLabel(utf8.data());
		}
	}

	struct Event {
		UInt8 status;
		UInt8 data1;
		UInt8 data2;
		UInt8 length;
		UInt32 offset;
	};

	static constexpr UInt32 kQueueCapacity = 512;
	std::array<Event, kQueueCapacity> events_{};
	std::atomic<UInt32> writeIndex_{ 0 };
	std::atomic<UInt32> readIndex_{ 0 };
	std::atomic<UInt64> eventCount_{ 0 };
	AUMIDIOutputCallbackStruct outputCallback_{};
	bool hasContextName_{ false };
	visualizer::telemetry::Writer telemetry_{ visualizer::telemetry::SignalType::MIDI };
};

AUSDK_COMPONENT_ENTRY(ausdk::AUMIDIEffectFactory, VisualizerMIDITap)
