# PSH platform contracts

The Windows, macOS and Linux adapters in `lib/desktop/` implement the minimal `RemoteDesktopPlatform<T extends ClientSession>` contract from `packages/stream_core`. They connect the application to WebRTC, LAN discovery and Dart bindings in `lib/platform/`. Native code lives in `windows/`, `macos/` and `linux/`. This document proposes how to extend the contract to additional platforms.

## Dependency direction

| Layer | Responsibilities | Dependencies |
| --- | --- | --- |
| Domain (pure Dart) | Device identity, trust, input authorization, compatible capabilities and valid session transitions | Dart standard libraries |
| Application (pure Dart) | Discovery, pairing, connection, source changes, device switching and session shutdown. Defines ports for external operations. | Domain |
| Presentation (Flutter) | Device list, permissions, full screen, presets, connection state and binding a video surface to a widget | Application API and video surface contract |
| Infrastructure | Dart adapters, native code, codecs, transport, local discovery and secure storage | Implements inner-layer contracts |
| Composition root | Selects implementations for the target platform and supplies dependencies to use cases | Inner layers and selected adapters |

Shared code connects devices based on advertised capabilities. OS-specific decisions belong in the composition root and adapters. This would let an Android viewer reuse the pairing rules and session lifecycle.

The pure Dart entry point is `RemoteDesktopPlatform`. Its current implementations are `LinuxRemoteDesktopPlatform`, `MacOsRemoteDesktopPlatform` and `WindowsRemoteDesktopPlatform`. In the proposed design the composition root selects a set of small adapters and gives each use case only the ports it needs. The base contract covers device capabilities, permissions, discovery and connection. Hosting, remote input and virtual displays can be added independently.

```dart
abstract interface class RemoteDesktopPlatform {
  PlatformCapabilitiesProvider get capabilities;
  PermissionGateway get permissions;
  DeviceDiscovery get discovery;
  RemoteSessionTransport get transport;
  HostPlatform? get host;
}

abstract interface class HostPlatform {
  DisplaySourceProvider get displays;
  ScreenShareGateway get screenShare;
  HostSessionTransport get transport;
  InputInjectionGateway? get input;
  VirtualDisplayController? get virtualDisplays;
}
```

A null port means the build lacks that role or operation. `PlatformCapabilitiesProvider` reports temporary unavailability of an implemented operation. Platform adapters connect `stream_core` to native code while keeping the core independent of Flutter and platform bindings.

## Ports and ownership

The signatures outline the design. Public contracts should use typed Dart values and errors. Adapters translate native failures at the boundary so use cases can distinguish permission denial, unavailable features, connection loss and incompatible capabilities.

| Port | Operations | Contract |
| --- | --- | --- |
| `DeviceDiscovery` | `watchDevices()`, `advertise(service)` | Returns device list snapshots. A disposable resource controls advertisement lifetime. Announcements include an address and UI hints. Peers verify identity during connection. |
| `TrustedDeviceRepository` | `find(peerId)`, `save(trustedDevice)`, `revoke(peerId)` | The domain owns the interface. Implementations store trusted identities securely. Revocation ends current access and prevents new connections from that device. |
| `PairingTransport` | `beginPairing(endpoint)`, `confirm(attemptId)`, `cancel(attemptId)` | A time-limited attempt binds both devices' keys. Save trust only after both peers confirm the same attempt. Transport confirmation returns the verified identity. |
| `PlatformCapabilitiesProvider` | `watchCapabilities()` | Emits an initial snapshot and updates. Distinguishes currently available features from those requiring permission or user action. |
| `PermissionGateway` | `request(permission)` | The OS prompts where applicable. Each permission covers a specific operation such as capture, input control or local network access. |
| `DisplaySourceProvider` | `watchSources()` | Lists available sources with modes, origin and geometry. Losing the selected source raises a session event. |
| `VirtualDisplayController` | `create(displayRequest)` | Optional. Returns the confirmed mode and a disposable display lease. Initially the lease lasts for the session. Resolution changes may require rebinding the source. |
| `ScreenShareGateway` | `prepare(selection)` | Prepares a local source and returns an opaque native handle with readiness status. Advertise system audio separately. Frames stay in the native media pipeline. |
| `RemoteSessionTransport` | `connect(peer, request)` | Connects the viewer and returns a session handle, negotiated profile and events. The adapter handles signaling, media channels and input delivery. |
| `HostSessionTransport` | `watchRequests()`, `accept(request, share)` | Publishes the prepared local source once the application validates the request. Returns a session handle and negotiated profile. Passes incoming input to the application for authorization. |
| `InputInjectionGateway` | `apply(input)`, `releaseAll()` | Optional on the host. The application checks the active session and control rights before admitting commands. The adapter maps keys and coordinates to OS APIs. |
| `VideoSurfaceBinding` | `attach(sessionId)`, `detach()` | Presentation contract. Platform code supplies a `textureId` or equivalent to the widget. Domain and application code use the session ID. |

Operations prefixed with `watch` are read-only. Pairing, input authorization and session changes must pass domain checks before persisting trust or acting on a command. The composition root supplies dependencies. Inner layers use Dart contracts and values free of Flutter, Swift, Win32, WebRTC and wire protocol types.

These two independent ports illustrate the proposed value types and ownership model.

```dart
abstract interface class DisplaySourceProvider {
  Stream<List<DisplaySource>> watchSources();
}

abstract interface class VirtualDisplayController {
  Future<PlatformResult<VirtualDisplayLease>> create(DisplayRequest request);
}

abstract interface class VirtualDisplayLease {
  DisplaySource get source;

  Future<void> close();
}
```

## Capability negotiation

- Keep LAN announcements minimal. After identity verification, exchange protocol versions and capabilities. End the connection with an actionable explanation if major versions differ. Older clients ignore new optional fields.
- Advertise capabilities individually. Viewers may render video, play audio and send specific input event classes. Hosts may capture screens and system audio, accept specific input classes and create virtual displays. Check hardware capabilities and permissions at request time.
- Negotiate a common media profile, available source geometry and allowed input classes. Show “View only” when input is unavailable. If a virtual display fails, retain available sources and explain why. Quality proposals leave the display mode unchanged.
- Absolute input carries normalized source coordinates and the geometry revision. The view accounts for letterboxing. The host rejects events from earlier geometry after a switch. Preserve key and button order. Pointer movements can be coalesced. Release held keys and buttons on disconnection, source change or shutdown.
- Closing sessions and releasing displays must be idempotent. After switching devices or cancelling a connection, dispose of late results from previous operations without affecting the active session. Use actual resolution, FPS and bitrate updates for status and diagnostics.

## Keyboard input

The viewer sends physical USB HID keyboard usages through `KeyboardInput`. Each host selects its own [DesktopKeyMap](../lib/platform/desktop_key_map.dart). The map reverses Flutter’s native-to-physical table and handles exceptions for that host. Each native adapter receives `key` with a native `code` and a boolean `pressed`. Unknown usages are ignored. Keep new host mappings independent of the viewer OS so one table covers every source.

If a viewer OS consumes a key before Flutter sees it, expose it as a `systemKeys` stream in the platform adapter. Subscribe only while the remote view has focus. Feed native and Flutter events through the same held-key tracking and release path. The Windows adapter filters only physical logo keys in the active Flutter view and excludes injected events.

To check Windows → macOS on two computers, focus the image and try Win+Space and Win+C in TextEdit. Check Ctrl+C in Terminal. Switch away with Win held, release it and return. Typing C should insert a letter. Outside the image, Win should open the local Start menu.

## Platform integration

| Platform | Planned roles | Implementation |
| --- | --- | --- |
| Linux | Viewer and single-monitor X11 host | GTK window controls, WebRTC or X11 capture, FFmpeg HEVC, XTest input and Secret Service for pairing keys. Wayland supports viewing only. |
| Windows | Viewer and host | WebRTC or DXGI capture, Media Foundation HEVC, D3D11 textures and native input. |
| macOS | Viewer and host | ScreenCaptureKit, VideoToolbox HEVC encoding and decoding, virtual displays and native input. |
| Android | Viewer first | Kotlin adapter with an optional native media module. Add hosting separately. MediaProjection requires system consent for each capture session. Audio capture depends on the source policy. [MediaProjection](https://developer.android.com/media/grow/media-projection) · [Audio capture](https://developer.android.com/media/platform/av-capture) |
| iOS | Viewer first | Swift adapter and native surface. If hosting is needed, evaluate a user-initiated view-only broadcast via the system API. The proposed capabilities exclude system-wide input injection. [ReplayKit](https://developer.apple.com/documentation/replaykit) · [System broadcast picker](https://developer.apple.com/documentation/replaykit/rpsystembroadcastpickerview) |

To add a platform, register its implementations at the composition root, connect transport and surface, advertise the supported roles and run the shared checks. A viewer needs only playback and connectivity. Separate ports add hosting and control.

## Architecture checks

- Pure Dart tests cover capability combinations, input authorization, state transitions and device switching without Flutter or a native SDK.
- Run the same contract tests for adapters sharing a role. Cover initial snapshots, permission revocation, resource release, reconnection and version incompatibility.
- On-device integration tests verify permissions, capture and display quality, system audio, key release and correct input after a screen resize.
