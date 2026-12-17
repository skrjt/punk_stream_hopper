/// Native operations for the already signed-in desktop. The LAN session owns
/// their lifetime, authorization and transport policy.
typedef BackgroundHostAdapter = ({Future<void> Function() start, Future<void> Function() stop});
