#include "TelemetryBridge.h"

#include <fcntl.h>
#include <sys/mman.h>

int visualizer_shm_open_readonly(void)
{
    return shm_open("/visualizer-tap-telemetry-v2", O_RDONLY, 0);
}
