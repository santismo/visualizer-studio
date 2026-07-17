#pragma once

#include <array>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

namespace visualizer::telemetry {

// Keep the transport separate from the retired v1 tap bridge. Logic can retain an
// old Audio Unit in memory, and it must not overwrite the current listener channel.
constexpr char kSharedMemoryName[] = "/visualizer-tap-telemetry-v2";
constexpr std::uint32_t kMagic = 0x565A5450; // VZTP
constexpr std::uint32_t kVersion = 2;
constexpr std::uint32_t kSlotCount = 64;
constexpr std::size_t kLabelCapacity = 96;

enum class SignalType : std::uint32_t {
	Audio = 1,
	MIDI = 2,
};

struct alignas(8) Header {
	std::uint32_t magic;
	std::uint32_t version;
	std::uint32_t slotCount;
	std::uint32_t nextSlot;
};

struct alignas(8) Slot {
	std::uint32_t sequence;
	std::uint32_t active;
	std::uint64_t instanceID;
	float peak;
	float rms;
	std::uint32_t channelCount;
	std::uint32_t reserved;
	std::uint64_t renderedFrames;
	char label[kLabelCapacity];
};

struct alignas(8) Page {
	Header header;
	std::array<Slot, kSlotCount> slots;
};

static_assert(sizeof(Header) == 16);
static_assert(sizeof(Slot) == 136);

class Writer {
public:
	explicit Writer(SignalType signalType = SignalType::Audio) : signalType_(signalType)
	{
		fd_ = shm_open(kSharedMemoryName, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR);
		if (fd_ < 0) {
			return;
		}
		if (ftruncate(fd_, static_cast<off_t>(sizeof(Page))) != 0) {
			close(fd_);
			fd_ = -1;
			return;
		}
		void* mapped = mmap(nullptr, sizeof(Page), PROT_READ | PROT_WRITE, MAP_SHARED, fd_, 0);
		if (mapped == MAP_FAILED) {
			close(fd_);
			fd_ = -1;
			return;
		}
		page_ = static_cast<Page*>(mapped);

		std::atomic_ref<std::uint32_t> magic(page_->header.magic);
		if (magic.load(std::memory_order_acquire) != kMagic || page_->header.version != kVersion) {
			std::memset(page_, 0, sizeof(Page));
			page_->header.slotCount = kSlotCount;
			page_->header.version = kVersion;
			magic.store(kMagic, std::memory_order_release);
		}
		std::atomic_ref<std::uint32_t> nextSlot(page_->header.nextSlot);
		slotIndex_ = nextSlot.fetch_add(1, std::memory_order_relaxed) % kSlotCount;
		static std::atomic<std::uint32_t> localCounter{ 1 };
		const std::uint32_t typeTag = signalType_ == SignalType::MIDI ? 0x80000000U : 0U;
		const std::uint32_t localID = localCounter.fetch_add(1, std::memory_order_relaxed) & 0x7FFFFFFFU;
		instanceID_ = (static_cast<std::uint64_t>(getpid()) << 32U) |
			static_cast<std::uint64_t>(typeTag | localID);
		SetLabel(signalType_ == SignalType::MIDI ? "MIDI Tap" : "Audio Tap");
	}

	~Writer()
	{
		if (page_ != nullptr) {
			Slot& slot = page_->slots[slotIndex_];
			std::atomic_ref<std::uint32_t> sequence(slot.sequence);
			sequence.fetch_add(1, std::memory_order_release);
			slot.active = 0;
			sequence.fetch_add(1, std::memory_order_release);
			munmap(page_, sizeof(Page));
		}
		if (fd_ >= 0) {
			close(fd_);
		}
	}

	Writer(const Writer&) = delete;
	Writer& operator=(const Writer&) = delete;

	void SetLabel(const char* value) noexcept
	{
		for (std::size_t index = 0; index < kLabelCapacity; ++index) {
			const char character = value == nullptr ? '\0' : value[index];
			label_[index].store(character, std::memory_order_relaxed);
			if (character == '\0') {
				for (std::size_t remainder = index + 1; remainder < kLabelCapacity; ++remainder) {
					label_[remainder].store('\0', std::memory_order_relaxed);
				}
				break;
			}
		}
		labelRevision_.fetch_add(1, std::memory_order_release);
		PublishLabelIfPossible();
	}

	void Publish(float peak, float rms, std::uint32_t channels, std::uint64_t frames) noexcept
	{
		if (page_ == nullptr) {
			return;
		}
		if (slotWriteInProgress_.test_and_set(std::memory_order_acquire)) {
			return; // Metadata updates never block the audio thread.
		}
		Slot& slot = page_->slots[slotIndex_];
		std::atomic_ref<std::uint32_t> sequence(slot.sequence);
		sequence.fetch_add(1, std::memory_order_release); // odd: writer owns slot
		slot.active = 1;
		slot.instanceID = instanceID_;
		slot.peak = peak;
		slot.rms = rms;
		slot.channelCount = channels;
		slot.reserved = static_cast<std::uint32_t>(signalType_);
		slot.renderedFrames = frames;
		const std::uint32_t revision = labelRevision_.load(std::memory_order_acquire);
		if (revision != publishedLabelRevision_.load(std::memory_order_acquire)) {
			for (std::size_t index = 0; index < kLabelCapacity; ++index) {
				slot.label[index] = label_[index].load(std::memory_order_relaxed);
			}
			publishedLabelRevision_.store(revision, std::memory_order_release);
		}
		sequence.fetch_add(1, std::memory_order_release); // even: consistent snapshot
		slotWriteInProgress_.clear(std::memory_order_release);
	}

private:
	void PublishLabelIfPossible() noexcept
	{
		if (page_ == nullptr || slotWriteInProgress_.test_and_set(std::memory_order_acquire)) {
			return;
		}
		Slot& slot = page_->slots[slotIndex_];
		std::atomic_ref<std::uint32_t> sequence(slot.sequence);
		sequence.fetch_add(1, std::memory_order_release);
		slot.active = 1;
		slot.instanceID = instanceID_;
		slot.reserved = static_cast<std::uint32_t>(signalType_);
		for (std::size_t index = 0; index < kLabelCapacity; ++index) {
			slot.label[index] = label_[index].load(std::memory_order_relaxed);
		}
		publishedLabelRevision_.store(labelRevision_.load(std::memory_order_acquire), std::memory_order_release);
		sequence.fetch_add(1, std::memory_order_release);
		slotWriteInProgress_.clear(std::memory_order_release);
	}

	int fd_{ -1 };
	Page* page_{ nullptr };
	std::uint32_t slotIndex_{ 0 };
	std::uint64_t instanceID_{ 0 };
	SignalType signalType_{ SignalType::Audio };
	std::array<std::atomic<char>, kLabelCapacity> label_{};
	std::atomic<std::uint32_t> labelRevision_{ 0 };
	std::atomic<std::uint32_t> publishedLabelRevision_{ 0 };
	std::atomic_flag slotWriteInProgress_ = ATOMIC_FLAG_INIT;
};

} // namespace visualizer::telemetry
