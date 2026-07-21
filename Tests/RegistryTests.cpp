#include "../AudioUnits/LogicSourceRegistry.h"

#include <mach/mach_time.h>

#include <algorithm>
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

int fail (const char* message)
{
    std::cerr << "FAIL: " << message << '\n';
    return 1;
}
}

int main()
{
    using visualizer::logic::SignalType;
    using visualizer::logic::SourceWriter;

    visualizer::logic::gRegistry.refreshAvailableSources();
    visualizer::logic::gRegistry.resetTransportClock();
    const auto session = visualizer::logic::gRegistry.activeSession();

    SourceWriter audio (SignalType::Audio, "Registry Test Audio");
    audio.publish (0.8f, 0.4f, 2, 512);
    SourceWriter midi (SignalType::MIDI, "Registry Test MIDI");
    midi.publishMIDITransport (8.0, 120.0, true);
    midi.publishMIDI (0x90, 60, 100, 1, 8.0);

    const auto now = mach_continuous_time();
    visualizer::logic::gRegistry.publishTransportClock (
        8.0, 120.0, true, now, hostTicksToSeconds(), true);
    auto clock = visualizer::logic::gRegistry.transportClock (mach_continuous_time(), hostTicksToSeconds());
    if (! clock.valid || ! clock.playing || clock.beat < 8.0)
        return fail ("A freshly published transport clock was not readable.");

    {
        SourceWriter liveMaster (SignalType::Master, "Live Master");
        const auto beforeValidation = visualizer::logic::gRegistry.transportClock (
            mach_continuous_time(), hostTicksToSeconds());
        SourceWriter validationMaster (SignalType::Master, "Validation Master");
        const auto afterValidation = visualizer::logic::gRegistry.transportClock (
            mach_continuous_time(), hostTicksToSeconds());
        if (visualizer::logic::gRegistry.activeSession() != session)
            return fail ("Constructing another Master changed the live registry session.");
        if (! beforeValidation.valid || ! afterValidation.valid
            || afterValidation.generation != beforeValidation.generation)
            return fail ("Constructing another Master reset the live transport clock.");

        const auto snapshots = visualizer::logic::gRegistry.snapshots();
        if (snapshots.size() < 4)
            return fail ("A live source disappeared when another Master was instantiated.");
    }

    visualizer::logic::gRegistry.refreshAvailableSources();
    clock = visualizer::logic::gRegistry.transportClock (mach_continuous_time(), hostTicksToSeconds());
    if (! clock.valid)
        return fail ("Refreshing live taps reset a healthy transport clock.");

    std::uint64_t temporaryID = 0;
    {
        SourceWriter temporary (SignalType::Audio, "Temporary Tap");
        temporaryID = temporary.id();
        temporary.publish (0.2f, 0.1f, 2, 64);
    }
    const auto afterRemoval = visualizer::logic::gRegistry.snapshots();
    if (std::any_of (afterRemoval.begin(), afterRemoval.end(), [temporaryID] (const auto& source)
        { return source.id == temporaryID; }))
        return fail ("Removing a tap left a same-process ghost source in the registry.");

    std::this_thread::sleep_for (std::chrono::milliseconds (850));
    clock = visualizer::logic::gRegistry.transportClock (mach_continuous_time(), hostTicksToSeconds());
    if (clock.valid)
        return fail ("A stopped publisher left an indefinitely advancing shared clock.");

    std::cout << "Visualizer registry lifecycle and transport tests passed\n";
    return 0;
}
