import 'dart:typed_data';

/// Timeline preview thumbnails from the server's BIF file: a small JPEG every few seconds.
/// Roku's format: a 64-byte header, then (timestamp, offset) pairs, then the JPEGs.
class PreviewThumbnails {
  PreviewThumbnails._(this._data, this.times, this._starts, this._ends);
  final Uint8List _data;
  final List<double> times;
  final List<int> _starts, _ends;

  static const _magic = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A];

  static PreviewThumbnails? parse(Uint8List data) {
    if (data.length <= 72) return null;
    for (var i = 0; i < 8; i++) {
      if (data[i] != _magic[i]) return null;
    }
    int word(int o) => o + 4 > data.length ? 0 : data[o] | data[o + 1] << 8 | data[o + 2] << 16 | data[o + 3] << 24;
    final count = word(12);
    final interval = word(16) == 0 ? 1000 : word(16);
    final times = <double>[], starts = <int>[], ends = <int>[];
    for (var i = 0; i < count; i++) {
      final entry = 64 + i * 8;
      if (entry + 16 > data.length) break;
      final start = word(entry + 4), end = word(entry + 12);
      if (start >= end || end > data.length) break;
      times.add(word(entry) * interval / 1000);
      starts.add(start);
      ends.add(end);
    }
    if (times.isEmpty) return null;
    return PreviewThumbnails._(data, times, starts, ends);
  }

  int get count => times.length;

  /// The JPEG shown at [seconds] into the video.
  Uint8List frameAt(double seconds) {
    var low = 0, high = times.length - 1;
    while (low < high) {
      final mid = (low + high + 1) ~/ 2;
      if (times[mid] <= seconds) {
        low = mid;
      } else {
        high = mid - 1;
      }
    }
    return Uint8List.sublistView(_data, _starts[low], _ends[low]);
  }
}
