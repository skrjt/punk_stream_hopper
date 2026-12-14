import CoreGraphics
import CoreMedia
import CoreVideo
import FlutterMacOS
import Foundation
import VideoToolbox

/// Negotiates HEVC viewer textures and publishes decoded pictures on the platform thread.
final class NativeHevcDecoder: NSObject, FlutterPlugin {
  /// Texture registry owned by this engine.
  private weak var textures: FlutterTextureRegistry?

  /// Active decoders indexed by the texture identifier returned to Dart.
  private var viewers: [Int64: HevcTexture] = [:]

  /// Registers the viewer independently of screen capture permissions.
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "punk_stream_hopper/macos/hevc_decoder", binaryMessenger: registrar.messenger)
    let decoder = NativeHevcDecoder()
    decoder.textures = registrar.textures
    registrar.addMethodCallDelegate(decoder, channel: channel)
  }

  /// Dispatches one decoder command from Dart.
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let values = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "createNativeHevcDecoder":
      guard let width = values["width"] as? Int, let height = values["height"] as? Int,
        let fps = values["fps"] as? Int, (1...60).contains(fps) || fps == 90 || fps == 120,
        (2...7680).contains(width), (2...7680).contains(height),
        width.isMultiple(of: 2), height.isMultiple(of: 2), width * height <= 3840 * 2160,
        VTIsHardwareDecodeSupported(kCMVideoCodecType_HEVC), let textures
      else { return result(DecodeFailure.unavailable.error) }
      let viewer = HevcTexture(width: width, height: height)
      let id = textures.register(viewer)
      guard id > 0 else { return result(DecodeFailure.unavailable.error) }
      viewers[id] = viewer
      result(id)
    case "pushNativeHevcFrame":
      guard let id = values["textureId"] as? Int64, let viewer = viewers[id], !viewer.busy,
        let bytes = values["data"] as? FlutterStandardTypedData,
        (1...2 * 1024 * 1024).contains(bytes.data.count),
        let time = values["timestampUs"] as? Int64, time >= 0,
        let keyFrame = values["keyFrame"] as? Bool
      else { return result(DecodeFailure.unavailable.error) }
      viewer.busy = true
      viewer.push(bytes.data, time: time, keyFrame: keyFrame) { [weak self] failure in
        viewer.busy = false
        guard let self, self.viewers[id] === viewer else { return result(false) }
        if let failure { return result(failure.error) }
        self.textures?.textureFrameAvailable(id)
        result(true)
      }
    case "closeNativeHevcDecoder":
      guard let id = values["textureId"] as? Int64,
        let viewer = viewers.removeValue(forKey: id)
      else { return result(nil) }
      textures?.unregisterTexture(id)
      viewer.close { result(nil) }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  deinit {
    for viewer in viewers.values { viewer.close {} }
  }
}

/// Distinguishes broken frame dependencies from unsupported decoder configurations.
private enum DecodeFailure: Error {
  /// An independent picture with parameter sets is needed.
  case keyFrame

  /// The requested decoder configuration is unavailable.
  case unavailable

  /// Stable recovery code for the Dart viewer.
  var error: FlutterError {
    switch self {
    case .keyFrame:
      return FlutterError(code: "macos_native_hevc_keyframe", message: "HEVC keyframe required.", details: nil)
    case .unavailable:
      return FlutterError(code: "macos_native_hevc", message: "HEVC decoder unavailable.", details: nil)
    }
  }
}

/// Decodes one access unit at a time and shares its pixel buffer with the raster thread.
private final class HevcTexture: NSObject, FlutterTexture {
  /// Negotiated picture dimensions in pixels.
  private let size: CGSize

  /// Serial owner of the decoder, parameter sets and stream format.
  private let queue = DispatchQueue(label: "dev.psh.hevc.decoder", qos: .userInteractive)

  /// Hardware decoder for the current parameter sets.
  private var session: VTDecompressionSession?

  /// Stream description used to tag compressed samples.
  private var format: CMVideoFormatDescription?

  /// Most recent complete VPS, SPS and PPS in that order.
  private var parameterSets: [Data] = []

  /// Protects the handoff between decoding and rasterization.
  private let lock = NSLock()

  /// Latest complete picture retained until Flutter acquires its own reference.
  private var picture: CVPixelBuffer?

  /// Whether the platform thread is awaiting a frame result.
  var busy = false

  init(width: Int, height: Int) {
    size = CGSize(width: width, height: height)
    super.init()
  }

  /// Returns a retained GPU-compatible image for Flutter.
  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let picture else { return nil }
    return Unmanaged.passRetained(picture)
  }

  /// Publishes an image or reports the reason decoding could not continue.
  func push(_ data: Data, time: Int64, keyFrame: Bool, completion: @escaping (DecodeFailure?) -> Void) {
    queue.async {
      do {
        let frame = try HevcFrame(data, keyFrame: keyFrame)
        if !frame.parameters.isEmpty && frame.parameters != self.parameterSets {
          self.reset()
          self.parameterSets = frame.parameters
        }
        if self.session == nil {
          guard keyFrame else { throw DecodeFailure.keyFrame }
          try self.open()
        }
        let buffer = try self.decode(frame, time: time)
        self.lock.lock()
        self.picture = buffer
        self.lock.unlock()
        DispatchQueue.main.async { completion(nil) }
      } catch {
        self.reset()
        DispatchQueue.main.async { completion(error as? DecodeFailure ?? .unavailable) }
      }
    }
  }

  /// Releases the session after any outstanding decode completes.
  func close(completion: @escaping () -> Void) {
    queue.async {
      self.reset()
      self.lock.lock()
      self.picture = nil
      self.lock.unlock()
      DispatchQueue.main.async { completion() }
    }
  }

  /// Discards reference frames while keeping the stream headers for recovery.
  private func reset() {
    if let session { VTDecompressionSessionInvalidate(session) }
    session = nil
    format = nil
  }

  /// Validates stream geometry before allocating hardware surfaces.
  private func open() throws {
    guard parameterSets.count == 3 else { throw DecodeFailure.keyFrame }
    let sets = parameterSets.map { $0 as NSData }
    let sizes = sets.map { $0.length }
    let status = withExtendedLifetime(sets) {
      let pointers = sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) }
      return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
        allocator: nil, parameterSetCount: sets.count, parameterSetPointers: pointers,
        parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil,
        formatDescriptionOut: &format)
    }
    guard status == noErr, let format else { throw DecodeFailure.keyFrame }
    let coded = CMVideoFormatDescriptionGetDimensions(format)
    guard coded.width > 0, coded.height > 0,
      Int(coded.width) <= Int(size.width) + 63, Int(coded.height) <= Int(size.height) + 63,
      CMVideoFormatDescriptionGetPresentationDimensions(
      format, usePixelAspectRatio: false, useCleanAperture: true) == size
    else { throw DecodeFailure.unavailable }
    let specification = [kVTVideoDecoderSpecification_RequireHardwareAcceleratedVideoDecoder: true] as CFDictionary
    let attributes: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: [
        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
      ],
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
    ]
    guard VTDecompressionSessionCreate(
      allocator: nil, formatDescription: format, decoderSpecification: specification,
      imageBufferAttributes: attributes as CFDictionary, outputCallback: nil,
      decompressionSessionOut: &session
    ) == noErr else { throw DecodeFailure.unavailable }
  }

  /// Uses synchronous output on the decoder queue to avoid display-order buffering.
  private func decode(_ frame: HevcFrame, time: Int64) throws -> CVPixelBuffer {
    guard let session, let format else { throw DecodeFailure.unavailable }
    let sample = try frame.sample(format: format, time: time)
    var output: CVPixelBuffer?
    let status = VTDecompressionSessionDecodeFrame(
      session, sampleBuffer: sample, flags: [], infoFlagsOut: nil
    ) { status, _, buffer, _, _ in
      if status == noErr { output = buffer }
    }
    guard status == noErr, let output else { throw DecodeFailure.keyFrame }
    guard CVPixelBufferGetWidth(output) == Int(size.width),
      CVPixelBufferGetHeight(output) == Int(size.height)
    else { throw DecodeFailure.unavailable }
    return output
  }
}

/// One Annex B picture converted to length-prefixed HEVC slices for Core Media.
private struct HevcFrame {
  /// Complete replacement headers, empty when the current format still applies.
  let parameters: [Data]

  /// Picture slices with four-byte big-endian lengths.
  private let payload: Data

  init(_ data: Data, keyFrame: Bool) throws {
    var headers = [Data](repeating: Data(), count: 3)
    var slices = Data()
    slices.reserveCapacity(data.count)
    try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      var index = 0
      var count = 0
      while index < bytes.count {
        let start = index
        while index < bytes.count && bytes[index] == 0 { index += 1 }
        guard index - start >= 2, index < bytes.count, bytes[index] == 1, count < 512
        else { throw DecodeFailure.keyFrame }
        count += 1
        index += 1
        let nal = index
        var zeros = 0
        while index < bytes.count {
          if bytes[index] == 1 && zeros >= 2 { break }
          zeros = bytes[index] == 0 ? zeros + 1 : 0
          index += 1
        }
        let end = index - zeros
        guard end - nal >= 3, bytes[nal] & 0x80 == 0, bytes[nal + 1] & 7 != 0
        else { throw DecodeFailure.keyFrame }
        let type = Int(bytes[nal] >> 1)
        if (32...34).contains(type) {
          headers[type - 32] = Data(bytes[nal..<end])
        } else if type <= 31 {
          guard keyFrame == (16...23).contains(type) else { throw DecodeFailure.keyFrame }
          var length = UInt32(end - nal).bigEndian
          withUnsafeBytes(of: &length) { slices.append(contentsOf: $0) }
          slices.append(contentsOf: bytes[nal..<end])
        }
        if index < bytes.count { index = end }
      }
    }
    guard !slices.isEmpty else { throw DecodeFailure.keyFrame }
    let complete = headers.filter { !$0.isEmpty }
    guard complete.isEmpty || (complete.count == 3 && keyFrame) else { throw DecodeFailure.keyFrame }
    parameters = complete
    payload = slices
  }

  /// Creates an owned compressed sample with a microsecond presentation time.
  func sample(format: CMVideoFormatDescription, time: Int64) throws -> CMSampleBuffer {
    var block: CMBlockBuffer?
    var size = payload.count
    guard CMBlockBufferCreateWithMemoryBlock(
      allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil,
      customBlockSource: nil, offsetToData: 0, dataLength: size, flags: 0,
      blockBufferOut: &block
    ) == noErr, let block else { throw DecodeFailure.unavailable }
    try payload.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
      guard let address = bytes.baseAddress,
        CMBlockBufferReplaceDataBytes(
          with: address, blockBuffer: block, offsetIntoDestination: 0, dataLength: size) == noErr
      else { throw DecodeFailure.unavailable }
    }
    var timing = CMSampleTimingInfo(
      duration: .invalid, presentationTimeStamp: CMTime(value: time, timescale: 1_000_000),
      decodeTimeStamp: .invalid)
    var sample: CMSampleBuffer?
    guard CMSampleBufferCreateReady(
      allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
      sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1,
      sampleSizeArray: &size, sampleBufferOut: &sample
    ) == noErr, let sample else { throw DecodeFailure.keyFrame }
    return sample
  }
}
