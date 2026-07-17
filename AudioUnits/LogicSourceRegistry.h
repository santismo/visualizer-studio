#pragma once

// Shared-memory analysis transport used by the Logic master and source taps.
// Logic is free to host an AU renderer and its Cocoa view in separate execution
// contexts, so a C++ static alone is not a reliable bridge between them.

#include <algorithm>
#include <array>
#include <atomic>
#include <cerrno>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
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
	std::uint64_t session{};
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

struct alignas(8) SourceSlot {
	// Atomic references are used because this plain-data struct is mapped into
	// multiple Logic execution contexts. No component-local C++ atomics live in
	// the shared page.
	std::uint32_t sequence{};
	std::uint32_t writeInProgress{};
	std::uint32_t active{};
	std::uint64_t id{};
	float peak{};
	float rms{};
	std::uint32_t channels{};
	std::uint32_t type{};
	std::uint64_t frames{};
	std::uint64_t session{};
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

struct alignas(8) SharedRegistryHeader {
	std::uint32_t magic{};
	std::uint32_t version{};
	std::uint32_t slotCount{};
	std::uint32_t initializationState{}; // 0/2 ready, 1 initializing
	std::uint32_t nextSlot{};
	std::uint32_t reserved{};
	std::uint64_t nextID{ 1 };
	std::uint64_t activeSession{ 1 };
};

struct alignas(8) SharedRegistryPage {
	SharedRegistryHeader header{};
	std::array<SourceSlot, kMaxSources> slots{};
};

constexpr char kSharedRegistryPathFormat[] = "/tmp/vizr-logic-%u-v5.bin";
constexpr std::uint32_t kSharedRegistryMagic = 0x565A4C52; // VZLR
constexpr std::uint32_t kSharedRegistryVersion = 5;

inline bool VIZRTryLockSlot(SourceSlot& slot) noexcept
{
	std::atomic_ref<std::uint32_t> lock(slot.writeInProgress);
	std::uint32_t expected = 0;
	return lock.compare_exchange_strong(expected, 1, std::memory_order_acquire, std::memory_order_relaxed);
}

inline void VIZRUnlockSlot(SourceSlot& slot) noexcept
{
	std::atomic_ref<std::uint32_t>(slot.writeInProgress).store(0, std::memory_order_release);
}

inline std::atomic_ref<std::uint32_t> VIZRSlotSequence(SourceSlot& slot) noexcept
{
	return std::atomic_ref<std::uint32_t>(slot.sequence);
}

class Registry {
public:
	Registry() { attach(); }
	~Registry()
	{
		if (mappedPage_ != nullptr) { munmap(mappedPage_, sizeof(SharedRegistryPage)); }
		if (fd_ >= 0) { close(fd_); }
	}
	Registry(const Registry&) = delete;
	Registry& operator=(const Registry&) = delete;

	std::uint32_t acquireSlot()
	{
		std::atomic_ref<std::uint32_t> nextSlot(page_->header.nextSlot);
		return nextSlot.fetch_add(1, std::memory_order_relaxed) % kMaxSources;
	}

	std::uint64_t acquireID(SignalType type)
	{
		std::atomic_ref<std::uint64_t> nextID(page_->header.nextID);
		const auto sequence = nextID.fetch_add(1, std::memory_order_relaxed);
		return (static_cast<std::uint64_t>(type) << 60U) | sequence;
	}

	std::uint64_t beginMasterSession()
	{
		std::atomic_ref<std::uint64_t> activeSession(page_->header.activeSession);
		return activeSession.fetch_add(1, std::memory_order_acq_rel) + 1;
	}

	std::uint64_t activeSession() const
	{
		return std::atomic_ref<std::uint64_t>(page_->header.activeSession).load(std::memory_order_acquire);
	}

	SourceSlot& slot(std::uint32_t index) { return page_->slots[index % kMaxSources]; }
	bool usesSharedMemory() const noexcept { return mappedPage_ != nullptr; }

	std::vector<SourceSnapshot> snapshots() const
	{
		std::vector<SourceSnapshot> results;
		results.reserve(kMaxSources);
		const std::uint64_t activeSession = this->activeSession();
		for (const auto& readOnlySlot : page_->slots) {
			auto& slot = const_cast<SourceSlot&>(readOnlySlot);
			// UI reads take this short lock only once per display frame. A source
			// writer simply skips that one telemetry buffer rather than blocking audio.
			if (!VIZRTryLockSlot(slot)) { continue; }
			const auto before = VIZRSlotSequence(slot).load(std::memory_order_acquire);
			if (before == 0 || (before & 1U) != 0U) {
				VIZRUnlockSlot(slot);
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
			snapshot.session = slot.session;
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
			const auto after = VIZRSlotSequence(slot).load(std::memory_order_acquire);
			VIZRUnlockSlot(slot);
			if (before == after && snapshot.active && snapshot.id != 0 && snapshot.session == activeSession) { results.push_back(snapshot); }
		}
		return results;
	}

private:
	static void initializePage(SharedRegistryPage& page) noexcept
	{
		// Keep initializationState at 1 while clearing the remainder: other
		// mappers use it as the cross-process initialization lock.
		std::memset(page.slots.data(), 0, sizeof(page.slots));
		page.header.magic = 0;
		page.header.version = 0;
		page.header.slotCount = 0;
		page.header.nextSlot = 0;
		page.header.reserved = 0;
		page.header.slotCount = kMaxSources;
		page.header.version = kSharedRegistryVersion;
		page.header.nextID = 1;
		page.header.activeSession = 1;
		std::atomic_ref<std::uint32_t>(page.header.magic).store(kSharedRegistryMagic, std::memory_order_release);
	}

	bool ensureInitialized(SharedRegistryPage& page) noexcept
	{
		for (std::uint32_t attempt = 0; attempt < 10'000; ++attempt) {
			const std::uint32_t magic = std::atomic_ref<std::uint32_t>(page.header.magic).load(std::memory_order_acquire);
			const std::uint32_t state = std::atomic_ref<std::uint32_t>(page.header.initializationState).load(std::memory_order_acquire);
			if (magic == kSharedRegistryMagic && page.header.version == kSharedRegistryVersion &&
				page.header.slotCount == kMaxSources && state == 2) {
				return true;
			}
			if (state != 1) {
				std::uint32_t expected = state;
				if (std::atomic_ref<std::uint32_t>(page.header.initializationState).compare_exchange_strong(
					expected, 1, std::memory_order_acq_rel, std::memory_order_acquire)) {
					initializePage(page);
					std::atomic_ref<std::uint32_t>(page.header.initializationState).store(2, std::memory_order_release);
					return true;
				}
			}
			std::this_thread::yield();
		}
		return false;
	}

	void attach() noexcept
	{
		char path[64]{};
		std::snprintf(path, sizeof(path), kSharedRegistryPathFormat, static_cast<unsigned>(getuid()));
		// A user-private file-backed map works in both Logic's UI and render
		// contexts; unlike POSIX shm it is also available to sandboxed hosts.
		fd_ = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR);
		if (fd_ >= 0 && ftruncate(fd_, static_cast<off_t>(sizeof(SharedRegistryPage))) == 0) {
			void* mapped = mmap(nullptr, sizeof(SharedRegistryPage), PROT_READ | PROT_WRITE, MAP_SHARED, fd_, 0);
			if (mapped != MAP_FAILED) {
				mappedPage_ = static_cast<SharedRegistryPage*>(mapped);
				if (ensureInitialized(*mappedPage_)) {
					page_ = mappedPage_;
					return;
				}
				munmap(mappedPage_, sizeof(SharedRegistryPage));
				mappedPage_ = nullptr;
			}
		}
		if (fd_ >= 0) { close(fd_); fd_ = -1; }
		std::atomic_ref<std::uint32_t>(fallbackPage_.header.initializationState).store(1, std::memory_order_relaxed);
		initializePage(fallbackPage_);
		std::atomic_ref<std::uint32_t>(fallbackPage_.header.initializationState).store(2, std::memory_order_release);
		page_ = &fallbackPage_;
	}

	int fd_{ -1 };
	SharedRegistryPage* mappedPage_{ nullptr };
	SharedRegistryPage fallbackPage_{};
	SharedRegistryPage* page_{ &fallbackPage_ };
};

inline Registry gRegistry;

class SourceWriter {
public:
	explicit SourceWriter(SignalType type, const char* initialLabel)
		: type_(type)
	{
		if (type_ == SignalType::Master) { gRegistry.beginMasterSession(); }
		slotIndex_ = gRegistry.acquireSlot();
		id_ = gRegistry.acquireID(type_);
		activeSpanIndices_.fill(-1);
		pendingSustainRelease_.fill(false);
		sustainPedals_.fill(false);
		setLabel(initialLabel);
		publish(0.0F, 0.0F, 0, 0);
	}

	~SourceWriter()
	{
		auto& slot = gRegistry.slot(slotIndex_);
		if (!VIZRTryLockSlot(slot)) { return; }
		if (slot.id != id_) { VIZRUnlockSlot(slot); return; }
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		slot.active = 0;
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		VIZRUnlockSlot(slot);
	}

	SourceWriter(const SourceWriter&) = delete;
	SourceWriter& operator=(const SourceWriter&) = delete;
	std::uint64_t id() const noexcept { return id_; }

	void setLabel(const char* value) noexcept
	{
		for (std::size_t index = 0; index < label_.size(); ++index) {
			const char character = value != nullptr && index + 1 < label_.size() ? value[index] : '\0';
			label_[index].store(character, std::memory_order_relaxed);
			if (character == '\0') {
				for (std::size_t remainder = index + 1; remainder < label_.size(); ++remainder) {
					label_[remainder].store('\0', std::memory_order_relaxed);
				}
				break;
			}
		}
		publishLabelOnly();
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
		if (!VIZRTryLockSlot(slot)) { return; }
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		slot.active = 1;
		slot.id = id_;
		slot.peak = lastPeak_.load(std::memory_order_relaxed);
		slot.rms = lastRMS_.load(std::memory_order_relaxed);
		slot.channels = lastChannels_.load(std::memory_order_relaxed);
		slot.type = static_cast<std::uint32_t>(type_);
		slot.frames = lastFrames_.load(std::memory_order_relaxed);
		slot.session = gRegistry.activeSession();
		for (std::size_t index = 0; index < slot.label.size(); ++index) {
			slot.label[index] = label_[index].load(std::memory_order_relaxed);
		}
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
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		VIZRUnlockSlot(slot);
	}

	void publishLabelOnly() noexcept
	{
		auto& slot = gRegistry.slot(slotIndex_);
		if (!VIZRTryLockSlot(slot)) { return; }
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		slot.active = 1;
		slot.id = id_;
		slot.type = static_cast<std::uint32_t>(type_);
		slot.session = gRegistry.activeSession();
		for (std::size_t index = 0; index < slot.label.size(); ++index) {
			slot.label[index] = label_[index].load(std::memory_order_relaxed);
		}
		VIZRSlotSequence(slot).fetch_add(1, std::memory_order_release);
		VIZRUnlockSlot(slot);
	}

	std::uint32_t slotIndex_{};
	std::uint64_t id_{};
	SignalType type_{};
	std::array<std::atomic<char>, kLabelCapacity> label_{};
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
