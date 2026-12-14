part of 'install_trust_store.dart';

/// Win32 file metadata layout for timestamp queries.
final class _WindowsFileBasicInfo extends ffi.Struct {
  /// File creation timestamp in Windows ticks.
  @ffi.Int64()
  external int creationTime;

  /// Last access timestamp in Windows ticks.
  @ffi.Int64()
  external int lastAccessTime;

  /// Last content write timestamp in Windows ticks.
  @ffi.Int64()
  external int lastWriteTime;

  /// Last metadata change timestamp in Windows ticks.
  @ffi.Int64()
  external int changeTime;

  /// Win32 attribute mask.
  @ffi.Uint32()
  external int fileAttributes;
}

/// Reads file identity with minimal access rights.
abstract final class _WindowsFileChangeTime {
  /// Permission needed for a metadata-only query.
  static const _fileReadAttributes = 0x80;

  /// Sharing policy compatible with a running executable.
  static const _shareReadWriteDelete = 0x01 | 0x02 | 0x04;

  /// Disposition that prevents accidental file creation.
  static const _openExisting = 3;

  /// Information class selecting basic file metadata.
  static const _fileBasicInfo = 0;

  /// Sentinel returned for an unsuccessful handle acquisition.
  static const _invalidHandle = -1;

  /// System library providing file handle operations.
  static final _kernel = ffi.DynamicLibrary.open('kernel32.dll');

  /// Opens a handle to an existing executable.
  static final _open = _kernel
      .lookupFunction<
        ffi.IntPtr Function(ffi.Pointer<Utf16>, ffi.Uint32, ffi.Uint32, ffi.Pointer<ffi.Void>, ffi.Uint32, ffi.Uint32, ffi.IntPtr),
        int Function(ffi.Pointer<Utf16>, int, int, ffi.Pointer<ffi.Void>, int, int, int)
      >('CreateFileW');

  /// Reads metadata into a caller-owned buffer.
  static final _fileInformation = _kernel
      .lookupFunction<
        ffi.Int32 Function(ffi.IntPtr, ffi.Int32, ffi.Pointer<_WindowsFileBasicInfo>, ffi.Uint32),
        int Function(int, int, ffi.Pointer<_WindowsFileBasicInfo>, int)
      >('GetFileInformationByHandleEx');

  /// Releases an acquired Windows handle.
  static final _close = _kernel.lookupFunction<ffi.Int32 Function(ffi.IntPtr), int Function(int)>('CloseHandle');

  /// Reads the Windows change timestamp even when a replacement retains
  /// the original creation time reported by FileStat.changed.
  static int? read(File executable) {
    try {
      return using((arena) {
        final path = executable.path.toNativeUtf16(allocator: arena);
        final handle = _open(path, _fileReadAttributes, _shareReadWriteDelete, ffi.nullptr, _openExisting, 0, 0);
        if (handle == _invalidHandle) return null;
        try {
          final info = arena<_WindowsFileBasicInfo>();
          final success = _fileInformation(handle, _fileBasicInfo, info, ffi.sizeOf<_WindowsFileBasicInfo>());
          final changed = info.ref.changeTime;
          return success != 0 && changed > 0 ? changed : null;
        } finally {
          _close(handle);
        }
      });
    } on ArgumentError {
      return null;
    }
  }
}
