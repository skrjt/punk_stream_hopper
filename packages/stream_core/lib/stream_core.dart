import 'src/stream_profile.dart';

export 'src/pairing_invitation.dart';
export 'src/remote_desktop_platform.dart';
export 'src/remote_input.dart';
export 'src/stream_diagnostics.dart';

/// Checks a requested desktop against the shared geometry constraints.
const isValidStreamDesktopSize = StreamGeometry.isValidDesktop;

/// Checks the video dimensions and frame rate.
const isValidStreamProfile = StreamGeometry.isValidProfile;

/// Resolves a profile for a viewer display measured in physical pixels.
const viewerStreamProfile = StreamGeometry.viewerProfile;

/// Preserves desktop aspect ratio within the requested video bounds.
const encodingProfileForDesktop = StreamGeometry.forDesktop;
