#include "LidEvents.h"
#include <IOKit/IOMessage.h>
#include <IOKit/pwr_mgt/IOPM.h>

// The SDK defines this message as a nested macro unavailable to Swift.
uint32_t neverSleepClamshellMessage(void) {
    return kIOPMMessageClamshellStateChange;
}
