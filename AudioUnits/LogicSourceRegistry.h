#pragma once

// In-process analysis transport shared by every component in Visualizer Studio.component.
// It intentionally carries real audio and MIDI observations, not synthesized animation data.

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

namespace visualizer::logic {

constexpr std::size_t kMaxSources = 64;
constexpr std::size_t kLabelCapacity = 96;
constexpr std::size_t kWaveformSize = 256;
constexpr std::size_t kMIDINoteCount = 128;
constexpr std::size_t kMIDIHistoryLength = 96;
constexpr std::size_t kMIDINoteSpanLength = 96;

enum class SignalType : std::uint32_t {
	Master = 0,
	Audio = 1,
	MIDI = 2,
};

struct MIDIEventSnapshot {
	std::uint64_t sequence{};
	std::uint8_t status{};
	std::uint8_t note{};
	std::uint8_t velocity{};
	std::uint8_t channel{};
};

// A real note duration expressed in host beats. An active span deliberately has
// no finished end point: the UI extends it to the current transport playhead.
struct MIDINoteSpan {
	std::uint64_t sequence{};
	std::uint64_t sourceID{};
	double startBeat{};
	double endBeat{};
	std::uint8_t note{};
	std::uint8_t velocity{};
	std::uint8_t channel{};
	bool active{};
};

struct SourceSnapshot {
	std::uint64_t id{};
	float peak{};
	float rms{};
	std::uint32_t channels{};
	std::uint32_t type{};
	std::uint64_t frames{};
	bool active{};
	std::array<char, kLabelCapacity> label{};
	std::array<float, kWaveformSize> waveformLeft{};
	std::array<float, kWaveformSize> waveformRight{};
	std::array<float, kMIDINoteCount> midiNotes{};
	std::array<float, kMIDINoteCount> midiControllers{};
	std::array<MIDIEventSnapshot, kMIDIHistoryLength> midiHistory{};
	std::uint32_t midiHistoryHead{};
	std::array<MIDINoteSpan, kMIDINoteSpanLength> midiNoteSpans{};
	std::uint32_t midiNoteSpanHead{};
	double transportBeat{};
	double transportTempo{ 120.0 };
	bool transportPlaying{};
	float pitchBend{};
	float aftertouch{};
	std::uint64_t midiEventCount{};
};

struct SourceSlot {
	std::atomic<std::uint32_t> sequence{ 0 };
	mutable std::atomic_flag writeInProgress = ATOMIC_FLAG_INIT;
	std::uint32_t active{};
	std::uint64_t id{};
	float peak{};
	float rms{};
	std::uint32_t channels{};
	std::uint32_t type{};
	std::uint64_t frames{};
	std::array<char, kLabelCapacity> label{};
	std::array<float, kWaveformSize> waveformLeft{};
	std::array<float, kWaveformSize> waveformRight{};
	std::array<float, kMIDINoteCount> midiNotes{};
	std::array<float, kMIDINoteCount> midiControllers{};
	std::array<MIDIEventSnapshot, kMIDIHistoryLength> midiHistory{};
	std::uint32_t midiHistoryHead{};
	std::array<MIDINoteSpan, kMIDINoteSpanLength> midiNoteSpans{};
	std::uint32_t midiNoteSpanHead{};
	double transportBeat{};
	double transportTempo{ 120.0 };
	std::uint32_t transportPlaying{};
	float pitchBend{};
	float aftertouch{};
	std::uint64_t midiEventCount{};
};

class Registry {
public:
	std::uint32_t acquireSlot()
	{
		return nextSlot_.fetch_add(1, std::memory_order_relaxed) % kMaxSources;
	}

	std::uint64_t acquireID(SignalType type)
	{
		const auto sequence = nextID_.fetch_add(1, std::memory_order_relaxed);
		return (static_cast<std::uint64_t>(type) << 60U) | sequence;
	}

	SourceSlot& slot(std::uint32_t index) { return slots_[index % kMaxSources]; }

	std::vector<SourceSnapshot> snapshots() const
	{
		std::vector<SourceSnapshot> results;
		results.reserve(kMaxSources);
		for (const auto& slot : slots_) {
			// A failed try-lock simply skips this refresh. That is preferable to a
			// non-atomic bulk copy racing the render thread, and never blocks audio.
			if (slot.writeInProgress.test_and_set(std::memory_order_acquire)) { continue; }
			const auto before = slot.sequence.load(std::memory_order_acquire);
			if (before == 0 || (before & 1U) != 0U) {
				slot.writeInProgress.clear(std::memory_order_release);
				continue;
			}
			SourceSnapshot snapshot;
			snapshot.active = slot.active == 1;
			snapshot.id = slot.id;
			snapshot.peak = slot.peak;
			snapshot.rms = slot.rms;
			snapshot.channels = slot.channels;
			snapshot.type = slot.type;
			snapshot.frames = slot.frames;
			snapshot.label = slot.label;
			snapshot.waveformLeft = slot.waveformLeft;
			snapshot.waveformRight = slot.waveformRight;
			snapshot.midiNotes = slot.midiNotes;
			snapshot.midiControllers = slot.midiControllers;
			snapshot.midiHistory = slot.midiHistory;
			snapshot.midiHistoryHead = slot.midiHistoryHead;
			snapshot.midiNoteSpans = slot.midiNoteSpans;
			snapshot.midiNoteSpanHead = slot.midiNoteSpanHead;
			snapshot.transportBeat = slot.transportBeat;
			snapshot.transportTempo = slot.transportTempo;
			snapshot.transportPlaying = slot.transportPlaying == 1;
			snapshot.pitchBend = slot.pitchBend;
			snapshot.aftertouch = slot.aftertouch;
			snapshot.midiEventCount = slot.midiEventCount;
			const auto after = slot.sequence.load(std::memory_order_acquire);
			slot.writeInProgress.clear(std::memory_order_release);
			if (before == after && snapshot.active && snapshot.id != 0) { results.push_back(snapshot); }
		}
		return results;
	}

private:
	std::array<SourceSlot, kMaxSources> slots_{};
	std::atomic<std::uint32_t> nextSlot_{ 0 };
	std::atomic<std::uint64_t> nextID_{ 1 };
};

inline Registry gRegistry;

class SourceWriter {
public:
	explicit SourceWriter(SignalType type, const char* initialLabel)
		: slotIndex_(gRegistry.acquireSlot()), id_(gRegistry.acquireID(type)), type_(type)
	{
		activeSpanIndices_.fill(-1);
		pendingSustainRelease_.fill(false);
		sustainPedals_.fill(false);
		setLabel(initialLabel);
		publish(0.0F, 0.0F, 0, 0);
	}

	~SourceWriter()
	{
		auto& slot = gRegistry.slot(slotIndex_);
		if (slot.writeInProgress.test_and_set(std::memory_order_acquire)) { return; }
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.active = 0;
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.writeInProgress.clear(std::memory_order_release);
	}

	SourceWriter(const SourceWriter&) = delete;
	SourceWriter& operator=(const SourceWriter&) = delete;

	void setLabel(const char* value) noexcept
	{
		label_.fill('\0');
		if (value != nullptr) { std::strncpy(label_.data(), value, label_.size() - 1); }
		publish(lastPeak_.load(std::memory_order_relaxed), lastRMS_.load(std::memory_order_relaxed),
			lastChannels_.load(std::memory_order_relaxed), lastFrames_.load(std::memory_order_relaxed));
	}

	void publish(float peak, float rms, std::uint32_t channels, std::uint64_t frames) noexcept
	{
		updateLast(peak, rms, channels, frames);
		writeSnapshot();
	}

	void publishAudio(float peak, float rms, std::uint32_t channels, std::uint64_t frames,
		const std::array<float, kWaveformSize>& left, const std::array<float, kWaveformSize>& right) noexcept
	{
		waveformLeft_ = left;
		waveformRight_ = right;
		updateLast(peak, rms, channels, frames);
		writeSnapshot();
	}

	void publishMIDI(std::uint8_t status, std::uint8_t data1, std::uint8_t data2,
		std::uint64_t eventCount, double eventBeat) noexcept
	{
		const std::uint8_t message = status & 0xF0U;
		const std::uint8_t channel = status & 0x0FU;
		const std::size_t noteKey = static_cast<std::size_t>(channel) * kMIDINoteCount + data1;
		if (message == 0x90U && data2 > 0U) {
			closeNoteSpan(channel, data1, eventBeat);
			const std::size_t spanIndex = midiNoteSpanHead_ % kMIDINoteSpanLength;
			midiNoteSpans_[spanIndex] = { eventCount, id_, eventBeat, eventBeat, data1, data2, channel, true };
			activeSpanIndices_[noteKey] = static_cast<std::int16_t>(spanIndex);
			pendingSustainRelease_[noteKey] = false;
			++midiNoteSpanHead_;
			midiNotes_[data1] = static_cast<float>(data2) / 127.0F;
		} else if (message == 0x80U || (message == 0x90U && data2 == 0U)) {
			if (sustainPedals_[channel]) {
				pendingSustainRelease_[noteKey] = true;
			} else {
				closeNoteSpan(channel, data1, eventBeat);
			}
		} else if (message == 0xB0U) {
			midiControllers_[data1] = static_cast<float>(data2) / 127.0F;
			if (data1 == 64U) {
				sustainPedals_[channel] = data2 >= 64U;
			}
			if (data1 == 64U && data2 < 64U) {
				for (std::size_t note = 0; note < kMIDINoteCount; ++note) {
					const std::size_t sustainedKey = static_cast<std::size_t>(channel) * kMIDINoteCount + note;
					if (pendingSustainRelease_[sustainedKey]) {
						closeNoteSpan(channel, static_cast<std::uint8_t>(note), eventBeat);
						pendingSustainRelease_[sustainedKey] = false;
					}
				}
			}
		} else if (message == 0xE0U) {
			const std::uint16_t raw = static_cast<std::uint16_t>(data1) | (static_cast<std::uint16_t>(data2) << 7U);
			pitchBend_ = (static_cast<float>(raw) - 8192.0F) / 8192.0F;
		} else if (message == 0xD0U) {
			aftertouch_ = static_cast<float>(data1) / 127.0F;
		}
		midiHistory_[midiHistoryHead_ % kMIDIHistoryLength] = { eventCount, status, data1, data2, channel };
		++midiHistoryHead_;
		midiEventCount_ = eventCount;
		publish(static_cast<float>(data1) / 127.0F, static_cast<float>(data2) / 127.0F, 1, eventCount);
	}

	void publishMIDITransport(double beat, double tempo, bool playing) noexcept
	{
		transportBeat_ = beat;
		transportTempo_ = tempo > 1.0 ? tempo : 120.0;
		transportPlaying_ = playing;
		writeSnapshot();
	}

	void resetMIDIForTransport(double beat, double tempo, bool playing) noexcept
	{
		midiNotes_.fill(0.0F);
		midiControllers_.fill(0.0F);
		midiHistory_.fill({});
		midiHistoryHead_ = 0;
		midiNoteSpans_.fill({});
		midiNoteSpanHead_ = 0;
		activeSpanIndices_.fill(-1);
		pendingSustainRelease_.fill(false);
		sustainPedals_.fill(false);
		pitchBend_ = 0.0F;
		aftertouch_ = 0.0F;
		transportBeat_ = beat;
		transportTempo_ = tempo > 1.0 ? tempo : 120.0;
		transportPlaying_ = playing;
		writeSnapshot();
	}

private:
	void closeNoteSpan(std::uint8_t channel, std::uint8_t note, double endBeat) noexcept
	{
		const std::size_t key = static_cast<std::size_t>(channel) * kMIDINoteCount + note;
		const std::int16_t activeIndex = activeSpanIndices_[key];
		if (activeIndex >= 0 && static_cast<std::size_t>(activeIndex) < midiNoteSpans_.size()) {
			auto& span = midiNoteSpans_[static_cast<std::size_t>(activeIndex)];
			if (span.active && span.channel == channel && span.note == note) {
				span.endBeat = std::max(endBeat, span.startBeat + 0.001);
				span.active = false;
			}
		}
		activeSpanIndices_[key] = -1;
		midiNotes_[note] = 0.0F;
	}

	void updateLast(float peak, float rms, std::uint32_t channels, std::uint64_t frames) noexcept
	{
		lastPeak_.store(peak, std::memory_order_relaxed);
		lastRMS_.store(rms, std::memory_order_relaxed);
		lastChannels_.store(channels, std::memory_order_relaxed);
		lastFrames_.store(frames, std::memory_order_relaxed);
	}

	void writeSnapshot() noexcept
	{
		auto& slot = gRegistry.slot(slotIndex_);
		if (slot.writeInProgress.test_and_set(std::memory_order_acquire)) { return; }
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.active = 1;
		slot.id = id_;
		slot.peak = lastPeak_.load(std::memory_order_relaxed);
		slot.rms = lastRMS_.load(std::memory_order_relaxed);
		slot.channels = lastChannels_.load(std::memory_order_relaxed);
		slot.type = static_cast<std::uint32_t>(type_);
		slot.frames = lastFrames_.load(std::memory_order_relaxed);
		slot.label = label_;
		slot.waveformLeft = waveformLeft_;
		slot.waveformRight = waveformRight_;
		slot.midiNotes = midiNotes_;
		slot.midiControllers = midiControllers_;
		slot.midiHistory = midiHistory_;
		slot.midiHistoryHead = midiHistoryHead_;
		slot.midiNoteSpans = midiNoteSpans_;
		slot.midiNoteSpanHead = midiNoteSpanHead_;
		slot.transportBeat = transportBeat_;
		slot.transportTempo = transportTempo_;
		slot.transportPlaying = transportPlaying_ ? 1U : 0U;
		slot.pitchBend = pitchBend_;
		slot.aftertouch = aftertouch_;
		slot.midiEventCount = midiEventCount_;
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.writeInProgress.clear(std::memory_order_release);
	}

	std::uint32_t slotIndex_{};
	std::uint64_t id_{};
	SignalType type_{};
	std::array<char, kLabelCapacity> label_{};
	std::array<float, kWaveformSize> waveformLeft_{};
	std::array<float, kWaveformSize> waveformRight_{};
	std::array<float, kMIDINoteCount> midiNotes_{};
	std::array<float, kMIDINoteCount> midiControllers_{};
	std::array<MIDIEventSnapshot, kMIDIHistoryLength> midiHistory_{};
	std::uint32_t midiHistoryHead_{};
	std::array<MIDINoteSpan, kMIDINoteSpanLength> midiNoteSpans_{};
	std::uint32_t midiNoteSpanHead_{};
	std::array<std::int16_t, 16 * kMIDINoteCount> activeSpanIndices_{};
	std::array<bool, 16 * kMIDINoteCount> pendingSustainRelease_{};
	std::array<bool, 16> sustainPedals_{};
	double transportBeat_{};
	double transportTempo_{ 120.0 };
	bool transportPlaying_{};
	float pitchBend_{};
	float aftertouch_{};
	std::uint64_t midiEventCount_{};
	std::atomic<float> lastPeak_{ 0.0F };
	std::atomic<float> lastRMS_{ 0.0F };
	std::atomic<std::uint32_t> lastChannels_{ 0 };
	std::atomic<std::uint64_t> lastFrames_{ 0 };
};

} // namespace visualizer::logic
