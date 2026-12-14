#ifndef PSH_WINDOWS_DESKTOP_CONTROLS_H_
#define PSH_WINDOWS_DESKTOP_CONTROLS_H_

#include <flutter/plugin_registry.h>

namespace psh {

// Registers the Windows control channel for the lifetime of the engine.
void RegisterDesktopControls(flutter::PluginRegistry* registry);

}  // namespace psh

#endif  // PSH_WINDOWS_DESKTOP_CONTROLS_H_
