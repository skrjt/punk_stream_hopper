import AppKit
import CoreGraphics
import CoreMedia
import CoreVideo
import FlutterMacOS
import Foundation
import QuartzCore
import ScreenCaptureKit
import VideoToolbox

/// Owns the active capture session and its Flutter event subscription.
@available(macOS 13.0, *)
final class NativeHevcCaptureChannel: NSObject, FlutterStreamHandler {
  /// Listener for compressed video frames.
  private var events: FlutterEventSink?

  /// Capture assigned to the current subscription.
  private var capture: NativeHevcCapture?

  /// Pending capture initialization.
  private var starting: Task<Void, Never>?

  /// Shutdown that must complete before restarting.
  private var stopping: Task<Void, Never>?

  /// Creates an error in the native capture namespace.
  private static func error(_ code: String, _ message: String, details: Any? = nil) -> FlutterError {
    FlutterError(code: "macos_native_hevc_\(code)", message: message, details: details)
  }

  /// Registers the listener for encoded access units.
  func onListen(
    withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    self.events = events
    capture?.enableDelivery()
    return nil
  }

  /// Removes the listener and stops capture.
  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    events = nil
    stop()
    return nil
  }

  /// Validates capture options and starts a single session.
  func start(_ arguments: [String: Any], result: @escaping FlutterResult) {
    guard capture == nil, stopping == nil else {
      result(Self.error("busy", "HEVC capture is already running or stopping."))
      return
    }
    guard let options = NativeHevcCapture.Options(arguments) else {
      result(Self.error("arguments", "Invalid HEVC capture settings."))
      return
    }
    let capture = NativeHevcCapture(
      options: options, deliver: events != nil,
      onFrame: { [weak self] capture, frame in
        guard let self, self.capture === capture, let events = self.events else { return }
        events([
          "data": FlutterStandardTypedData(bytes: frame.data),
          "timestampUs": frame.timestampUs,
          "keyFrame": frame.keyFrame,
        ])
      },
      onFailure: { [weak self] capture, failure in
        guard let self, self.capture === capture else { return }
        self.events?(Self.error("capture", "HEVC capture interrupted.", details: failure))
        self.stop()
      }
    )
    self.capture = capture
    starting = Task { @MainActor [weak self] in
      do {
        try await capture.start()
        guard self?.capture === capture else { throw CancellationError() }
        self?.starting = nil
        result(nil)
      } catch {
        if self?.capture === capture { self?.stop() }
        let cancelled = error is CancellationError
        result(Self.error(
          cancelled ? "cancelled" : "start",
          cancelled ? "HEVC capture startup cancelled." : "Could not start HEVC capture.",
          details: cancelled ? nil : error.localizedDescription))
      }
    }
  }

  /// Requests a new reference frame from the active encoder.
  func requestKeyFrame() {
    capture?.requestKeyFrame()
  }

  /// Disconnects the event listener and stops capture.
  func detach() {
    events = nil
    stop()
  }

  /// Cancels startup and waits for capture resources to be released.
  func stop(result: FlutterResult? = nil) {
    if let stopping {
      Task { @MainActor in
        await stopping.value
        result?(nil)
      }
      return
    }
    guard let capture else {
      result?(nil)
      return
    }
    self.capture = nil
    capture.cancel()
    let starting = self.starting
    self.starting = nil
    stopping = Task { @MainActor [weak self] in
      await starting?.value
      await capture.stop()
      self?.stopping = nil
      result?(nil)
    }
  }
}

/// Keeps WindowServer refreshing PSH's virtual screen between bursts of input.
/// ScreenCaptureKit otherwise delivers only occasional changes on a static desktop.
@MainActor
private enum VirtualDisplayRefresh {
  /// Returns a noninteractive window to retain for the lifetime of a high-rate stream.
  static func start(displayID: CGDirectDisplayID, fps: Int) -> NSWindow? {
    // Match the descriptor in PunkVirtualDisplay.m, never a physical display.
    guard fps > 60, CGDisplayVendorNumber(displayID) == 0x5053,
          CGDisplayModelNumber(displayID) == 0x6000,
          ProcessInfo.processInfo.environment["PUNK_HEVC_KEEP_REFRESH"] != "0",
          let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
          }), screen.maximumFramesPerSecond >= fps else { return nil }
    let rect = NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 2, height: 2)
    let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.level = .floating
    window.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .fullScreenAuxiliary]
    window.setFrame(rect, display: true)
    guard let view = window.contentView else { return nil }
    view.wantsLayer = true
    guard let root = view.layer else { return nil }
    // Core Animation drives this tiny change without an app timer or synthetic input.
    let layer = CALayer()
    layer.frame = view.bounds
    layer.backgroundColor = NSColor.white.cgColor
    root.addSublayer(layer)
    let pulse = CABasicAnimation(keyPath: "opacity")
    pulse.fromValue = 0.01
    pulse.toValue = 0.04
    pulse.duration = 0.24
    pulse.autoreverses = true
    pulse.repeatCount = .infinity
    layer.add(pulse, forKey: "refresh")
    window.orderFrontRegardless()
    return window
  }
}

/// Captures one display and delivers ordered HEVC access units.
@available(macOS 13.0, *)
private final class NativeHevcCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
  /// Validated display selection and encoding limits.
  struct Options {
    /// Display selected for capture.
    let displayID: CGDirectDisplayID

    /// Encoded width in pixels.
    let width: Int

    /// Encoded height in pixels.
    let height: Int

    /// Target frames per second.
    let fps: Int

    /// Target bitrate in bits per second.
    let bitrate: Int

    init?(_ arguments: [String: Any]) {
      func integer(_ key: String) -> Int? {
        guard let number = arguments[key] as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        return arguments[key] as? Int
      }
      guard let source = arguments["sourceId"] as? String,
        let displayID = CGDirectDisplayID(source), displayID != 0,
        let width = integer("width"), let height = integer("height"),
        (2...7680).contains(width), (2...7680).contains(height),
        width.isMultiple(of: 2), height.isMultiple(of: 2),
        width * height <= 3840 * 2160,
        let fps = integer("fps"), (1...60).contains(fps) || fps == 90 || fps == 120,
        let bitrate = integer("bitrate"), (1_000...100_000_000).contains(bitrate)
      else { return nil }
      self.displayID = displayID
      self.width = width
      self.height = height
      self.fps = fps
      self.bitrate = bitrate
    }
  }

  /// Completion of an individual encoder submission.
  private struct EncodeResult {
    /// Whether a keyframe was requested for this submission.
    let forced: Bool

    /// Encoder completion status.
    let status: OSStatus

    /// Information about frame processing and drops.
    let flags: VTEncodeInfoFlags

    /// Encoded sample when compression succeeded.
    let sample: CMSampleBuffer?
  }

  /// Pixel layout shared by capture and compression.
  private static let pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

  /// Maximum access units queued for delivery.
  private static let maximumPendingFrames = 2

  /// Optional capture cadence override in frames per second.
  var probeIntervalFPS: Int?

  /// Optional capture queue depth for measurements.
  var probeDepth: Int?

  /// Optional limit on outstanding benchmark submissions.
  var probeInFlight: Int?

  /// Maximum concurrent encoder submissions.
  private var maximumInFlight: Int {
    probeInFlight ?? (options.fps == 120 ? 4 : 3)
  }

  /// Capture and compression totals for the current run.
  private var counts = CaptureCounts()

  /// Submission times in nanoseconds indexed by frame timestamp.
  private var submittedAt: [Int64: UInt64] = [:]

  /// Display and encoding constraints for the session.
  private let options: Options

  /// Receives a complete encoded frame with its owning capture.
  private let onFrame: (NativeHevcCapture, HevcAccessUnit) -> Void

  /// Receives a terminal failure with the affected capture.
  private let onFailure: (NativeHevcCapture, String) -> Void

  /// Serial queue protecting encoder and delivery state.
  private let queue = DispatchQueue(label: "dev.punk.punkStreamHopper.nativeHevc", qos: .userInteractive)

  // Stream lifecycle runs on the platform thread. Encoder and delivery state
  // stay on the capture queue, including VideoToolbox callback results.

  /// Screen capture stream managed on the platform thread.
  private var captureStream: SCStream?

  /// Owned only while streaming a high-refresh virtual display.
  @MainActor private var refreshWindow: NSWindow?

  /// Whether startup or capture has been cancelled.
  private var cancelled = false

  /// Hardware compression session.
  private var encoder: VTCompressionSession?

  /// Whether new samples may enter the encoder.
  private var acceptingFrames = true

  /// Whether encoded frames may be delivered.
  private var deliveryEnabled: Bool

  /// Outstanding timestamps in submission order.
  private var inFlight: [Int64] = []

  /// Encoder results awaiting earlier submissions.
  private var completed: [Int64: EncodeResult] = [:]

  /// Most recent presentation timestamp in microseconds.
  private var lastSubmittedTimestamp: Int64 = -1

  /// Whether the next submission needs a reference frame.
  private var forceKeyFrame = true

  /// Whether dependent frames must be discarded until a keyframe arrives.
  private var waitingForKeyFrame = true

  /// Access units awaiting delivery.
  private var pendingFrames: [HevcAccessUnit] = []

  /// Whether a frame is being delivered.
  private var delivering = false

  init(
    options: Options, deliver: Bool,
    onFrame: @escaping (NativeHevcCapture, HevcAccessUnit) -> Void,
    onFailure: @escaping (NativeHevcCapture, String) -> Void
  ) {
    self.options = options
    self.deliveryEnabled = deliver
    self.onFrame = onFrame
    self.onFailure = onFailure
    super.init()
  }

  /// Returns a consistent snapshot of capture counters.
  func probeSnapshot() async -> CaptureCounts {
    await withCheckedContinuation { continuation in
      queue.async { continuation.resume(returning: self.counts) }
    }
  }

  /// Prepares the encoder and starts capturing the selected display.
  @MainActor
  func start() async throws {
    let content = try await SCShareableContent.current
    guard !cancelled else { throw CancellationError() }
    guard let display = content.displays.first(where: { $0.displayID == options.displayID }) else {
      throw NSError(domain: "PunkScreenCapture", code: 1, userInfo: [
        NSLocalizedDescriptionKey: "Selected display unavailable for capture."
      ])
    }
    if probeIntervalFPS == nil {
      refreshWindow = VirtualDisplayRefresh.start(displayID: options.displayID, fps: options.fps)
    }
    try await prepareEncoder(continuous: refreshWindow != nil)
    guard !cancelled else { throw CancellationError() }
    let configuration = SCStreamConfiguration()
    configuration.width = options.width
    configuration.height = options.height
    configuration.minimumFrameInterval = captureInterval()
    configuration.pixelFormat = Self.pixelFormat
    configuration.queueDepth = probeDepth ?? (maximumInFlight + 1)
    configuration.showsCursor = true
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    captureStream = stream
    try await stream.startCapture()
  }

  /// Returns the minimum interval between captured frames.
  private func captureInterval() -> CMTime {
    if let probeIntervalFPS {
      return probeIntervalFPS == 0 ? .zero : CMTime(value: 1, timescale: Int32(probeIntervalFPS))
    }
    if options.fps > 60 || ProcessInfo.processInfo.environment["PUNK_HEVC_CAPTURE_DISPLAY_RATE"] == "1",
       let refresh = CGDisplayCopyDisplayMode(options.displayID)?.refreshRate,
       refresh > 0, refresh <= Double(options.fps) + 0.5 {
      NSLog("PSH HEVC capture follows display refresh: %.2f Hz", refresh)
      return .zero
    }
    return CMTime(value: 1, timescale: Int32(options.fps))
  }

  /// Prevents pending startup from activating the session.
  func cancel() {
    cancelled = true
    queue.async {
      self.acceptingFrames = false
      self.pendingFrames.removeAll()
    }
  }

  /// Stops capture and drains encoder resources.
  @MainActor
  func stop() async {
    refreshWindow?.orderOut(nil)
    refreshWindow = nil
    if let stream = captureStream {
      captureStream = nil
      try? await stream.stopCapture()
      try? stream.removeStreamOutput(self, type: .screen)
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      queue.async {
        if let encoder = self.encoder {
          VTCompressionSessionInvalidate(encoder)
          self.encoder = nil
        }
        self.inFlight.removeAll()
        self.completed.removeAll()
        continuation.resume()
      }
    }
  }

  /// Allows delivery of newly encoded frames.
  func enableDelivery() {
    queue.async {
      self.deliveryEnabled = true
      self.resynchronize()
    }
  }

  /// Requests an independently decodable frame.
  func requestKeyFrame() {
    queue.async { self.forceKeyFrame = true }
  }

  /// Prepares hardware compression on the capture queue.
  private func prepareEncoder(continuous: Bool) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        do {
          guard self.acceptingFrames else { throw CancellationError() }
          self.encoder = try self.makeEncoder(continuous: continuous)
          continuation.resume()
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  /// Creates and configures a real-time HEVC encoder.
  private func makeEncoder(continuous: Bool) throws -> VTCompressionSession {
    // Give wide desktops up to one bit per eight pixels per frame in motion.
    // Keep the existing target for small screens and cap the extra LAN traffic.
    let motionBitrate = min(60_000_000, options.width * options.height * options.fps / 8)
    let bitrate = continuous ? max(options.bitrate, motionBitrate) : options.bitrate
    let specification = [
      kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true
    ] as CFDictionary
    let attributes = [kCVPixelBufferPixelFormatTypeKey: Self.pixelFormat] as CFDictionary
    var session: VTCompressionSession?
    try check(VTCompressionSessionCreate(
      allocator: kCFAllocatorDefault, width: Int32(options.width), height: Int32(options.height),
      codecType: kCMVideoCodecType_HEVC, encoderSpecification: specification,
      imageBufferAttributes: attributes, compressedDataAllocator: nil,
      outputCallback: nil, refcon: nil, compressionSessionOut: &session
    ), "VTCompressionSessionCreate")
    guard let session else {
      throw NSError(domain: "PunkVideoToolbox", code: 1)
    }
    do {
      let required: [(CFString, CFTypeRef)] = [
        (kVTCompressionPropertyKey_RealTime, kCFBooleanTrue),
        (kVTCompressionPropertyKey_AllowFrameReordering, kCFBooleanFalse),
        (kVTCompressionPropertyKey_AverageBitRate, NSNumber(value: bitrate)),
      ]
      for (key, value) in required {
        try check(VTSessionSetProperty(session, key: key, value: value), String(describing: key))
      }
      var optional: [(CFString, CFTypeRef)] = [
        (kVTCompressionPropertyKey_ProfileLevel, kVTProfileLevel_HEVC_Main_AutoLevel),
        (kVTCompressionPropertyKey_ExpectedFrameRate, NSNumber(value: options.fps)),
        // Avoid frequent large intra frames while idle. Recovery still forces a keyframe.
        (kVTCompressionPropertyKey_MaxKeyFrameInterval, NSNumber(value: options.fps * (continuous ? 6 : 2))),
        (kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality, kCFBooleanTrue),
        (kVTCompressionPropertyKey_MaxFrameDelayCount, NSNumber(value: 1)),
      ]
      if #available(macOS 15.0, *), options.fps == 120 {
        // Per-frame spatial QP analysis can saturate the four-frame queue at 120 Hz.
        optional.append((
          kVTCompressionPropertyKey_SpatialAdaptiveQPLevel,
          NSNumber(value: kVTQPModulationLevel_Disable)
        ))
      }
      for (key, value) in optional {
        let status = VTSessionSetProperty(session, key: key, value: value)
        if status != noErr { NSLog("PSH HEVC: %@ returned %d", key as String, status) }
      }
      try check(VTCompressionSessionPrepareToEncodeFrames(session), "VTCompressionSessionPrepareToEncodeFrames")
      NSLog("PSH HEVC hardware required: %dx%d @ %d FPS, %d bit/s",
        options.width, options.height, options.fps, bitrate)
      return session
    } catch {
      VTCompressionSessionInvalidate(session)
      throw error
    }
  }

  /// Throws an operation-specific error for an unsuccessful system status.
  private func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else {
      throw NSError(domain: "PunkVideoToolbox", code: Int(status), userInfo: [
        NSLocalizedDescriptionKey: "\(operation) (\(status))."
      ])
    }
  }

  /// Reports an unexpected stream termination.
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    queue.async { self.fail(error.localizedDescription) }
  }

  /// Submits complete screen samples within the encoder capacity.
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, acceptingFrames, deliveryEnabled, let encoder else { return }
    guard sample.isValid,
      let attachment = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]])?.first,
      attachment[.status] as? Int == SCFrameStatus.complete.rawValue,
      let image = CMSampleBufferGetImageBuffer(sample)
    else {
      if probeIntervalFPS != nil { counts.other += 1 }
      return
    }
    if probeIntervalFPS != nil { counts.complete += 1 }
    guard inFlight.count < maximumInFlight else {
      if probeIntervalFPS != nil { counts.inFlightDrops += 1 }
      return
    }
    let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
    guard timestamp.isNumeric else { return }
    let timestampUs = CMTimeConvertScale(timestamp, timescale: 1_000_000, method: .roundTowardZero).value
    guard timestampUs > lastSubmittedTimestamp else { return }
    lastSubmittedTimestamp = timestampUs
    if probeIntervalFPS != nil {
      counts.submitted += 1
      submittedAt[timestampUs] = DispatchTime.now().uptimeNanoseconds
    }
    inFlight.append(timestampUs)
    let keyFrame = forceKeyFrame
    forceKeyFrame = false
    let properties = keyFrame ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
    var flags: VTEncodeInfoFlags = []
    let status = VTCompressionSessionEncodeFrame(
      encoder, imageBuffer: image, presentationTimeStamp: timestamp,
      duration: .invalid, frameProperties: properties, infoFlagsOut: &flags
    ) { [weak self] status, flags, encoded in
      guard let self else { return }
      self.queue.async {
        self.finish(timestampUs, forced: keyFrame, status: status, flags: flags, sample: encoded)
      }
    }
    if status != noErr || flags.contains(.frameDropped) {
      finish(timestampUs, forced: keyFrame, status: status, flags: flags, sample: nil)
    }
  }

  /// Processes encoder completions in submission order.
  private func finish(
    _ timestampUs: Int64, forced: Bool, status: OSStatus, flags: VTEncodeInfoFlags,
    sample: CMSampleBuffer?
  ) {
    guard acceptingFrames, inFlight.contains(timestampUs), completed[timestampUs] == nil
    else { return }
    completed[timestampUs] = EncodeResult(forced: forced, status: status, flags: flags, sample: sample)
    while acceptingFrames, let first = inFlight.first, let result = completed.removeValue(forKey: first) {
      inFlight.removeFirst()
      handleEncodedFrame(result, timestampUs: first)
    }
  }

  /// Converts a completed sample into a deliverable access unit.
  private func handleEncodedFrame(_ result: EncodeResult, timestampUs: Int64) {
    guard result.status == noErr else {
      fail("VTCompressionSessionEncodeFrame (\(result.status)).")
      return
    }
    guard !result.flags.contains(.frameDropped), let sample = result.sample else {
      if submittedAt.removeValue(forKey: timestampUs) != nil { counts.vtDrops += 1 }
      if result.forced { forceKeyFrame = true }
      return
    }
    if let started = submittedAt.removeValue(forKey: timestampUs) {
      counts.encoded += 1
      counts.encodeNanoseconds += DispatchTime.now().uptimeNanoseconds - started
    }
    guard let frame = HevcAccessUnit(sample, timestampUs: timestampUs) else {
      resynchronize()
      return
    }
    if pendingFrames.count >= Self.maximumPendingFrames { resynchronize() }
    if result.forced && !frame.keyFrame { forceKeyFrame = true }
    guard !waitingForKeyFrame || frame.keyFrame else { return }
    if frame.keyFrame {
      waitingForKeyFrame = false
    }
    pendingFrames.append(frame)
    deliverNextFrame()
  }

  /// Discards dependent frames and requests a new keyframe.
  private func resynchronize() {
    pendingFrames.removeAll()
    waitingForKeyFrame = true
    forceKeyFrame = true
  }

  /// Transfers one queued access unit to the listener.
  private func deliverNextFrame() {
    guard acceptingFrames, deliveryEnabled, !delivering, !pendingFrames.isEmpty else { return }
    delivering = true
    let frame = pendingFrames.removeFirst()
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.onFrame(self, frame)
      self.queue.async {
        self.delivering = false
        self.deliverNextFrame()
      }
    }
  }

  /// Ends frame processing and reports a terminal error.
  private func fail(_ message: String) {
    guard acceptingFrames else { return }
    acceptingFrames = false
    pendingFrames.removeAll()
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.onFailure(self, message)
    }
  }
}

/// One bounded Annex B access unit with its presentation timestamp.
private struct HevcAccessUnit {
  /// Annex B prefix for each NAL unit.
  private static let startCode: [UInt8] = [0, 0, 0, 1]

  /// Maximum serialized access unit length in bytes.
  private static let maximumSize = 2 * 1024 * 1024

  /// Encoded bytes including required parameter sets.
  let data: Data

  /// Presentation time in microseconds.
  let timestampUs: Int64

  /// Whether decoding can begin at this access unit.
  let keyFrame: Bool

  init?(_ sample: CMSampleBuffer, timestampUs: Int64) {
    guard let format = CMSampleBufferGetFormatDescription(sample),
      let block = CMSampleBufferGetDataBuffer(sample)
    else { return nil }
    var parameterCount = 0
    var headerSize: Int32 = 0
    guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
      format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
      parameterSetCountOut: &parameterCount, nalUnitHeaderLengthOut: &headerSize
    ) == noErr, (1...4).contains(headerSize), (3...16).contains(parameterCount) else { return nil }
    let length = CMBlockBufferGetDataLength(block)
    guard length > 0, length <= Self.maximumSize else { return nil }
    var payload = Data(count: length)
    let copied = payload.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> Bool in
      guard let address = buffer.baseAddress else { return false }
      return CMBlockBufferCopyDataBytes(
        block, atOffset: 0, dataLength: length, destination: address) == noErr
    }
    guard copied else { return nil }
    var annexB = Data()
    annexB.reserveCapacity(length)
    var randomAccess = false
    let valid = payload.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
      var position = 0
      while position < length {
        guard length - position >= Int(headerSize) else { return false }
        var size = 0
        for _ in 0..<Int(headerSize) {
          size = (size << 8) | Int(buffer[position])
          position += 1
        }
        guard size >= 2, size <= length - position,
          annexB.count + Self.startCode.count + size <= Self.maximumSize
        else { return false }
        let nalType = (buffer[position] >> 1) & 0x3f
        randomAccess = randomAccess || (16...23).contains(nalType)
        annexB.append(contentsOf: Self.startCode)
        annexB.append(contentsOf: buffer[position..<(position + size)])
        position += size
      }
      return !annexB.isEmpty
    }
    guard valid else { return nil }
    if randomAccess {
      guard let parameters = Self.parameterSets(format, count: parameterCount),
        parameters.count + annexB.count <= Self.maximumSize
      else { return nil }
      self.data = parameters + annexB
    } else {
      self.data = annexB
    }
    self.timestampUs = timestampUs
    self.keyFrame = randomAccess
  }

  /// Extracts the parameter sets needed to decode a keyframe.
  private static func parameterSets(_ format: CMFormatDescription, count: Int) -> Data? {
    var result = Data()
    var types: Set<UInt8> = []
    for index in 0..<count {
      var pointer: UnsafePointer<UInt8>?
      var size = 0
      guard CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
        format, parameterSetIndex: index, parameterSetPointerOut: &pointer,
        parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
      ) == noErr, let pointer, size >= 2,
        size <= maximumSize - result.count - startCode.count
      else { return nil }
      let type = (pointer[0] >> 1) & 0x3f
      guard (32...34).contains(type) else { continue }
      types.insert(type)
      result.append(contentsOf: startCode)
      result.append(pointer, count: size)
    }
    return types.count == 3 ? result : nil
  }
}



/// Capture counters for comparing encoder configurations.
private struct CaptureCounts: Sendable {
  /// Complete screen samples observed.
  var complete = 0

  /// Other screen samples observed.
  var other = 0

  /// Frames skipped because the encoder was at capacity.
  var inFlightDrops = 0

  /// Frames submitted to the encoder.
  var submitted = 0

  /// Frames successfully encoded.
  var encoded = 0

  /// Frames dropped by VideoToolbox.
  var vtDrops = 0

  /// Total measured encoding time in nanoseconds.
  var encodeNanoseconds: UInt64 = 0
}

/// Optional local benchmark for capture and compression.
@available(macOS 13.0, *)
enum NativeHevcCaptureProbe {
  /// Measures capture and encoder throughput under a moving pattern.
  @MainActor
  private static func runProbe() async throws {
    let available = try await SCShareableContent.current.displays
    guard let display = available.max(by: { $0.width < $1.width }),
          let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == display.displayID
          }) else { throw NSError(domain: "No display", code: 1) }
    let mode = CGDisplayCopyDisplayMode(display.displayID)
    print("display=\(display.displayID) captureSource=\(display.width)x\(display.height) mode=\(mode?.pixelWidth ?? 0)x\(mode?.pixelHeight ?? 0) hz=\(mode?.refreshRate ?? 0)")
    let window = NSWindow(contentRect: screen.visibleFrame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.setFrame(screen.visibleFrame, display: true)
    window.level = .floating
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    let view = NSView(frame: NSRect(origin: .zero, size: screen.visibleFrame.size))
    view.wantsLayer = true
    window.contentView = view
    guard let base = view.layer else { throw NSError(domain: "No animation layer", code: 2) }
    base.backgroundColor = NSColor(calibratedWhite: 0.17, alpha: 1).cgColor
    let width = view.bounds.width
    let height = view.bounds.height
    let stripes = CALayer()
    stripes.frame = CGRect(x: -width / 2, y: 0, width: width * 2, height: height)
    for index in 0..<32 {
      let tile = CALayer()
      tile.frame = CGRect(x: CGFloat(index) * width / 16, y: CGFloat(index % 5) * height / 15,
                          width: width / 32, height: height * 0.66)
      tile.backgroundColor = NSColor(hue: CGFloat(index) / 32, saturation: 0.8, brightness: 0.9, alpha: 1).cgColor
      stripes.addSublayer(tile)
    }
    for row in 0..<72 {
      let line = CATextLayer()
      let content = (0..<25).map { String(format: "%06X", (row * 16411 + $0 * 19661) % 0xFFFFFF) }
      line.string = String(repeating: content.joined(separator: " :: ") + "  ", count: 8)
      line.frame = CGRect(x: 0, y: CGFloat(row) * height / 72, width: width * 2, height: height / 72)
      line.fontSize = height / 100
      line.contentsScale = screen.backingScaleFactor
      line.foregroundColor = NSColor.white.cgColor
      line.backgroundColor = NSColor(calibratedWhite: row % 2 == 0 ? 0.13 : 0.22, alpha: 0.86).cgColor
      stripes.addSublayer(line)
    }
    base.addSublayer(stripes)
    let motion = CABasicAnimation(keyPath: "transform.translation.x")
    motion.fromValue = -width / 4
    motion.toValue = width / 4
    motion.duration = 0.9
    motion.autoreverses = true
    motion.repeatCount = .infinity
    stripes.add(motion, forKey: "motion")
    window.orderFrontRegardless()
    defer { window.orderOut(nil) }

    let configurations = [
      ("limit60_q4", 60, 4, 3, 5120, 1440),
      ("display_q4", 0, 4, 3, 5120, 1440),
      ("limit120_q4", 120, 4, 3, 5120, 1440),
      ("limit60_q7", 60, 7, 3, 5120, 1440),
      ("limit60_q7_f6", 60, 7, 6, 5120, 1440),
      ("limit60_q4_3840x1080", 60, 4, 3, 3840, 1080),
      ("limit60_q4_repeat", 60, 4, 3, 5120, 1440),
    ]
    for (label, intervalFPS, depth, inFlight, outputWidth, outputHeight) in configurations {
      let options = NativeHevcCapture.Options([
        "sourceId": "\(display.displayID)", "width": outputWidth, "height": outputHeight,
        "fps": 60, "bitrate": 20_000_000,
      ])!
      var delivered = 0
      var failure: String?
      let capture = NativeHevcCapture(options: options, deliver: true,
        onFrame: { _, _ in delivered += 1 },
        onFailure: { _, error in failure = error })
      capture.probeIntervalFPS = intervalFPS
      capture.probeDepth = depth
      capture.probeInFlight = inFlight
      try await capture.start()
      try await Task.sleep(nanoseconds: 900_000_000)
      let before = await capture.probeSnapshot()
      let deliveredBefore = delivered
      let time = DispatchTime.now()
      try await Task.sleep(nanoseconds: 4_000_000_000)
      let after = await capture.probeSnapshot()
      let elapsed = Double(DispatchTime.now().uptimeNanoseconds - time.uptimeNanoseconds) / 1e9
      let encoded = after.encoded - before.encoded
      let encodeMs = Double(after.encodeNanoseconds - before.encodeNanoseconds) / (Double(max(encoded, 1)) * 1e6)
      print(String(format: "%@ elapsed=%.3f complete=%.2f other=%.2f submitted=%.2f encoded=%.2f delivered=%.2f encodeMs=%.2f flightDrops=%d vtDrops=%d",
        label, elapsed, Double(after.complete - before.complete) / elapsed, Double(after.other - before.other) / elapsed,
        Double(after.submitted - before.submitted) / elapsed, Double(encoded) / elapsed, Double(delivered - deliveredBefore) / elapsed,
        encodeMs, after.inFlightDrops - before.inFlightDrops, after.vtDrops - before.vtDrops))
      if let failure { print("capture failure: \(failure)") }
      await capture.stop()
      try await Task.sleep(nanoseconds: 350_000_000)
    }
  }

  /// Runs the requested benchmark and exits the application when it finishes.
  static func startIfRequested() {
    guard ProcessInfo.processInfo.environment["PUNK_HEVC_CAPTURE_PROBE"] == "1" else { return }
    Task { @MainActor in
      print("screenPermission=\(CGPreflightScreenCaptureAccess())")
      do {
        try await runProbe()
      } catch {
        print("capture benchmark error: \(error)")
      }
      fflush(stdout)
      NSApp.terminate(nil)
    }
  }
}
