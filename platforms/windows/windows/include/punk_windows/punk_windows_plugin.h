#ifndef FLUTTER_PLUGIN_PUNK_WINDOWS_PLUGIN_H_
#define FLUTTER_PLUGIN_PUNK_WINDOWS_PLUGIN_H_

#include <flutter_plugin_registrar.h>

#ifdef FLUTTER_PLUGIN_IMPL
#define PUNK_WINDOWS_EXPORT __declspec(dllexport)
#else
#define PUNK_WINDOWS_EXPORT __declspec(dllimport)
#endif

#ifdef __cplusplus
extern "C" {
#endif

PUNK_WINDOWS_EXPORT void PunkWindowsPluginRegisterWithRegistrar(
    FlutterDesktopPluginRegistrarRef registrar);

#ifdef __cplusplus
}
#endif

#endif
