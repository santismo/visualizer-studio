#include "../AudioUnits/LogicSourceRegistry.h"

#include <mach/mach_time.h>

#include <chrono>
#include <iostream>
#include <thread>

namespace
{
double hostTicksToSeconds()
{
    mach_timebase_info_data_t timebase {};
    mach_timebase_info (&timebase);
    return static_cast<double> (timebase.numer) / static_cast<double> (timebase.denom) / 1'000'000'000.0;
}

void printSnapshot (const char* label)
{
    const auto clock = visualizer::logic::gRegistry.transportClock (mach_continuous_time(), hostTicksToSeconds());
    const auto sources = visualizer::logic::gRegistry.snapshots();
    char path[64] {};
    std::snprintf (path, sizeof (path), visualizer::logic::kSharedRegistryPathFormat,
                   static_cast<unsigned> (getuid()));
    visualizer::logic::SharedRegistryPage page {};
    if (const int fd = open (path, O_RDONLY | O_CLOEXEC); fd >= 0)
    {
        (void) pread (fd, &page, sizeof (page), 0);
        close (fd);
    }
    std::cout << label << " clock=" << clock.beat << " tempo=" << clock.tempo
              << " playing=" << clock.playing << " valid=" << clock.valid
              << " generation=" << clock.generation << " sources=" << sources.size()
              << " session=" << page.header.activeSession
              << " lock=" << page.header.transportWriteInProgress
              << " owner=" << page.header.transportOwnerPID
              << " hostTime=" << page.header.transportHostTime << '\n';
    for (const auto& source : sources)
    {
        std::cout << "  id=" << source.id << " pid=" << source.ownerPID
                  << " type=" << source.type << " frames=" << source.frames
                  << " midiEvents=" << source.midiEventCount << " beat=" << source.transportBeat
                  << " playing=" << source.transportPlaying << " label=" << source.label.data() << '\n';
    }
    for (std::size_t index = 0; index < page.slots.size(); ++index)
    {
        const auto& slot = page.slots[index];
        if (slot.active == 0) { continue; }
        std::cout << "  raw[" << index << "] id=" << slot.id << " pid=" << slot.ownerPID
                  << " type=" << slot.type << " session=" << slot.session
                  << " lock=" << slot.writeInProgress << " seq=" << slot.sequence
                  << " frames=" << slot.frames << " events=" << slot.midiEventCount
                  << " label=" << slot.label.data() << '\n';
    }
}
}

int main()
{
    printSnapshot ("first");
    std::this_thread::sleep_for (std::chrono::milliseconds (500));
    printSnapshot ("second");
    return 0;
}
