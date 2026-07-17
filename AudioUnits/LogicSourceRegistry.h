#pragma once

// In-process source registry shared by every component in Visualizer Studio.component.
// Unlike the retired standalone-app bridge, no IPC is involved: Logic loads the master
// visualizer and all source taps from this one binary, so their state is shared directly.

#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <vector>

namespace visualizer::logic {

constexpr std::size_t kMaxSources = 64;
constexpr std::size_t kLabelCapacity = 96;

enum class SignalType : std::uint32_t {
	Master = 0,
	Audio = 1,
	MIDI = 2,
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
};

struct SourceSlot {
	std::atomic<std::uint32_t> sequence{ 0 };
	std::atomic_flag writeInProgress = ATOMIC_FLAG_INIT;
	std::uint32_t active{};
	std::uint64_t id{};
	float peak{};
	float rms{};
	std::uint32_t channels{};
	std::uint32_t type{};
	std::uint64_t frames{};
	std::array<char, kLabelCapacity> label{};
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
			const auto before = slot.sequence.load(std::memory_order_acquire);
			if (before == 0 || !((before & 1U) == 0U)) {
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
			const auto after = slot.sequence.load(std::memory_order_acquire);
			if (before == after && snapshot.active && snapshot.id != 0) {
				results.push_back(snapshot);
			}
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
		setLabel(initialLabel);
		publish(0.0F, 0.0F, 0, 0);
	}

	~SourceWriter()
	{
		auto& slot = gRegistry.slot(slotIndex_);
		if (slot.writeInProgress.test_and_set(std::memory_order_acquire)) {
			return;
		}
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.active = 0;
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.writeInProgress.clear(std::memory_order_release);
	}

	SourceWriter(const SourceWriter&) = delete;
	SourceWriter& operator=(const SourceWriter&) = delete;

	void setLabel(const char* value) noexcept
	{
		std::array<char, kLabelCapacity> next{};
		if (value != nullptr) {
			std::strncpy(next.data(), value, next.size() - 1);
		}
		label_ = next;
		publish(lastPeak_.load(std::memory_order_relaxed), lastRMS_.load(std::memory_order_relaxed),
			lastChannels_.load(std::memory_order_relaxed), lastFrames_.load(std::memory_order_relaxed));
	}

	void publish(float peak, float rms, std::uint32_t channels, std::uint64_t frames) noexcept
	{
		lastPeak_.store(peak, std::memory_order_relaxed);
		lastRMS_.store(rms, std::memory_order_relaxed);
		lastChannels_.store(channels, std::memory_order_relaxed);
		lastFrames_.store(frames, std::memory_order_relaxed);
		auto& slot = gRegistry.slot(slotIndex_);
		if (slot.writeInProgress.test_and_set(std::memory_order_acquire)) {
			return;
		}
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.active = 1;
		slot.id = id_;
		slot.peak = peak;
		slot.rms = rms;
		slot.channels = channels;
		slot.type = static_cast<std::uint32_t>(type_);
		slot.frames = frames;
		slot.label = label_;
		slot.sequence.fetch_add(1, std::memory_order_release);
		slot.writeInProgress.clear(std::memory_order_release);
	}

private:
	std::uint32_t slotIndex_{};
	std::uint64_t id_{};
	SignalType type_{};
	std::array<char, kLabelCapacity> label_{};
	std::atomic<float> lastPeak_{ 0.0F };
	std::atomic<float> lastRMS_{ 0.0F };
	std::atomic<std::uint32_t> lastChannels_{ 0 };
	std::atomic<std::uint64_t> lastFrames_{ 0 };
};

} // namespace visualizer::logic
