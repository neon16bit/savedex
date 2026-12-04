import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

class Mp4MuxException implements Exception {
  final String message;

  const Mp4MuxException(this.message);

  @override
  String toString() => 'Mp4MuxException: $message';
}

class _Mp4Box {
  final String type;
  final int start;
  final int headerSize;
  final int size;
  final int dataStart;
  final int end;
  final bool isOpenEnded;

  const _Mp4Box({
    required this.type,
    required this.start,
    required this.headerSize,
    required this.size,
    required this.dataStart,
    required this.end,
    this.isOpenEnded = false,
  });

  int get dataLength => end - dataStart;

  Uint8List sliceBytes(Uint8List source) =>
      Uint8List.sublistView(source, start, end);

  Uint8List slicePayload(Uint8List source) =>
      Uint8List.sublistView(source, dataStart, end);
}

class _FragmentPair {
  final Uint8List moofBytes;
  final Uint8List mdatBytes;
  final int oldMoofStart;
  final double decodeTimeSeconds;
  final int trackId;
  final int originalOrder;

  const _FragmentPair({
    required this.moofBytes,
    required this.mdatBytes,
    required this.oldMoofStart,
    required this.decodeTimeSeconds,
    required this.trackId,
    required this.originalOrder,
  });
}

class Mp4Muxer {
  static Future<void> muxFiles({
    required File videoFile,
    required File audioFile,
    required File outputFile,
  }) async {
    final videoPath = videoFile.path;
    final audioPath = audioFile.path;
    final outputPath = outputFile.path;

    await Isolate.run(() async {
      final videoBytes = await File(videoPath).readAsBytes();
      final audioBytes = await File(audioPath).readAsBytes();
      final muxed = muxBytes(videoBytes, audioBytes);
      await File(outputPath).writeAsBytes(muxed, flush: true);
    });
  }

  static Uint8List muxBytes(Uint8List videoBytes, Uint8List audioBytes) {
    if (videoBytes.length < 8 || audioBytes.length < 8) {
      throw const Mp4MuxException('Input MP4 stream is too short.');
    }

    final videoTopBoxes = _parseBoxes(videoBytes, 0, videoBytes.length);
    final audioTopBoxes = _parseBoxes(audioBytes, 0, audioBytes.length);

    final ftypBox = _findBox(videoTopBoxes, 'ftyp');
    if (ftypBox == null) {
      throw const Mp4MuxException('Missing ftyp box in video MP4.');
    }

    final videoMoov = _findBox(videoTopBoxes, 'moov');
    final audioMoov = _findBox(audioTopBoxes, 'moov');
    if (videoMoov == null || audioMoov == null) {
      throw const Mp4MuxException('Missing moov box in video or audio MP4.');
    }

    final videoMoovChildren = _parseBoxes(
      videoBytes,
      videoMoov.dataStart,
      videoMoov.end,
    );
    final audioMoovChildren = _parseBoxes(
      audioBytes,
      audioMoov.dataStart,
      audioMoov.end,
    );

    final videoHasMoof = videoTopBoxes.any((b) => b.type == 'moof');
    final audioHasMoof = audioTopBoxes.any((b) => b.type == 'moof');
    final videoHasMvex = _findBox(videoMoovChildren, 'mvex') != null;
    final audioHasMvex = _findBox(audioMoovChildren, 'mvex') != null;

    final videoIsFragmented = videoHasMoof || videoHasMvex;
    final audioIsFragmented = audioHasMoof || audioHasMvex;

    if (videoIsFragmented != audioIsFragmented) {
      throw const Mp4MuxException(
        'Cannot mux fragmented MP4 with non-fragmented MP4.',
      );
    }

    if (videoIsFragmented) {
      return _muxFragmented(
        videoBytes: videoBytes,
        audioBytes: audioBytes,
        ftypBox: ftypBox,
        videoTopBoxes: videoTopBoxes,
        audioTopBoxes: audioTopBoxes,
        videoMoovChildren: videoMoovChildren,
        audioMoovChildren: audioMoovChildren,
      );
    }

    return _muxStandard(
      videoBytes: videoBytes,
      audioBytes: audioBytes,
      ftypBox: ftypBox,
      videoTopBoxes: videoTopBoxes,
      audioTopBoxes: audioTopBoxes,
      videoMoovChildren: videoMoovChildren,
      audioMoovChildren: audioMoovChildren,
    );
  }

  static ({
    Uint8List mergedMvhd,
    Uint8List videoTrak,
    Uint8List audioTrak,
    List<Uint8List> extraMoovChildren,
  })
  _prepareMergedTracks({
    required Uint8List videoBytes,
    required Uint8List audioBytes,
    required List<_Mp4Box> videoMoovChildren,
    required List<_Mp4Box> audioMoovChildren,
  }) {
    final videoMvhd = _findBox(videoMoovChildren, 'mvhd');
    final audioMvhd = _findBox(audioMoovChildren, 'mvhd');
    final videoTrak = _findBox(videoMoovChildren, 'trak');
    final audioTrak = _findBox(audioMoovChildren, 'trak');
    if (videoMvhd == null || videoTrak == null || audioTrak == null) {
      throw const Mp4MuxException('Missing mvhd or trak in MP4.');
    }

    final mergedMvhd = _mergeMvhd(
      Uint8List.fromList(videoMvhd.sliceBytes(videoBytes)),
      audioMvhd?.sliceBytes(audioBytes),
    );
    final videoTrakBytes = _rewriteTrakTrackId(
      Uint8List.fromList(videoTrak.sliceBytes(videoBytes)),
      1,
    );
    final audioTrakBytes = _rewriteTrakTrackId(
      Uint8List.fromList(audioTrak.sliceBytes(audioBytes)),
      2,
    );

    final extraMoovChildren = <Uint8List>[
      for (final box in videoMoovChildren)
        if (box.type != 'mvhd' && box.type != 'trak' && box.type != 'mvex')
          box.sliceBytes(videoBytes),
    ];

    return (
      mergedMvhd: mergedMvhd,
      videoTrak: videoTrakBytes,
      audioTrak: audioTrakBytes,
      extraMoovChildren: extraMoovChildren,
    );
  }

  static Uint8List _muxFragmented({
    required Uint8List videoBytes,
    required Uint8List audioBytes,
    required _Mp4Box ftypBox,
    required List<_Mp4Box> videoTopBoxes,
    required List<_Mp4Box> audioTopBoxes,
    required List<_Mp4Box> videoMoovChildren,
    required List<_Mp4Box> audioMoovChildren,
  }) {
    final prepared = _prepareMergedTracks(
      videoBytes: videoBytes,
      audioBytes: audioBytes,
      videoMoovChildren: videoMoovChildren,
      audioMoovChildren: audioMoovChildren,
    );

    final videoTimescale = _readTrakTimescale(prepared.videoTrak) ?? 1;
    final audioTimescale = _readTrakTimescale(prepared.audioTrak) ?? 1;

    final videoMvex = _findBox(videoMoovChildren, 'mvex');
    final audioMvex = _findBox(audioMoovChildren, 'mvex');
    final mergedMvex = _mergeMvex(
      videoBytes: videoBytes,
      audioBytes: audioBytes,
      videoMvex: videoMvex,
      audioMvex: audioMvex,
    );

    final mergedMoov = _buildBox('moov', [
      prepared.mergedMvhd,
      prepared.videoTrak,
      prepared.audioTrak,
      mergedMvex,
      ...prepared.extraMoovChildren,
    ]);

    final videoFragments = _extractFragments(
      bytes: videoBytes,
      topBoxes: videoTopBoxes,
      targetTrackId: 1,
      timescale: videoTimescale,
    );
    final audioFragments = _extractFragments(
      bytes: audioBytes,
      topBoxes: audioTopBoxes,
      targetTrackId: 2,
      timescale: audioTimescale,
    );
    if (videoFragments.isEmpty || audioFragments.isEmpty) {
      throw const Mp4MuxException('Missing media fragments in fragmented MP4.');
    }

    final allFragments = <_FragmentPair>[...videoFragments, ...audioFragments];
    allFragments.sort((a, b) {
      final timeCmp = a.decodeTimeSeconds.compareTo(b.decodeTimeSeconds);
      if (timeCmp != 0) return timeCmp;
      if (a.trackId != b.trackId) return a.trackId.compareTo(b.trackId);
      return a.originalOrder.compareTo(b.originalOrder);
    });

    final ftypBytes = ftypBox.sliceBytes(videoBytes);
    final out = BytesBuilder(copy: false);
    out.add(ftypBytes);
    out.add(mergedMoov);

    var cursor = ftypBytes.length + mergedMoov.length;
    for (var i = 0; i < allFragments.length; i++) {
      final frag = allFragments[i];
      final rewrittenMoof = _patchMoofOffsetsAndSeq(
        moofBytes: frag.moofBytes,
        sequenceNumber: i + 1,
        trackId: frag.trackId,
        newMoofStart: cursor,
        oldMoofStart: frag.oldMoofStart,
      );
      out.add(rewrittenMoof);
      out.add(frag.mdatBytes);
      cursor += rewrittenMoof.length + frag.mdatBytes.length;
    }

    return out.takeBytes();
  }

  static Uint8List _muxStandard({
    required Uint8List videoBytes,
    required Uint8List audioBytes,
    required _Mp4Box ftypBox,
    required List<_Mp4Box> videoTopBoxes,
    required List<_Mp4Box> audioTopBoxes,
    required List<_Mp4Box> videoMoovChildren,
    required List<_Mp4Box> audioMoovChildren,
  }) {
    final prepared = _prepareMergedTracks(
      videoBytes: videoBytes,
      audioBytes: audioBytes,
      videoMoovChildren: videoMoovChildren,
      audioMoovChildren: audioMoovChildren,
    );

    final videoMdatBoxes = videoTopBoxes
        .where((b) => b.type == 'mdat')
        .toList();
    final audioMdatBoxes = audioTopBoxes
        .where((b) => b.type == 'mdat')
        .toList();
    if (videoMdatBoxes.isEmpty || audioMdatBoxes.isEmpty) {
      throw const Mp4MuxException('Missing mdat box in video or audio MP4.');
    }

    final templateMoov = _buildBox('moov', [
      prepared.mergedMvhd,
      prepared.videoTrak,
      prepared.audioTrak,
      ...prepared.extraMoovChildren,
    ]);

    final videoPayloadLength = videoMdatBoxes.fold<int>(
      0,
      (sum, b) => sum + b.dataLength,
    );
    final audioPayloadLength = audioMdatBoxes.fold<int>(
      0,
      (sum, b) => sum + b.dataLength,
    );
    final combinedPayloadLength = videoPayloadLength + audioPayloadLength;
    final mdatHeaderSize = (combinedPayloadLength + 8) > 0xFFFFFFFF ? 16 : 8;

    final ftypBytes = ftypBox.sliceBytes(videoBytes);
    final mdatStart = ftypBytes.length + templateMoov.length;
    final videoNewPayloadBase = mdatStart + mdatHeaderSize;
    final audioNewPayloadBase = videoNewPayloadBase + videoPayloadLength;

    final videoSegments = _buildMdatSegments(
      videoMdatBoxes,
      newPayloadBase: videoNewPayloadBase,
    );
    final audioSegments = _buildMdatSegments(
      audioMdatBoxes,
      newPayloadBase: audioNewPayloadBase,
    );

    final patchedVideoTrak = _patchTrakChunkOffsets(
      prepared.videoTrak,
      videoSegments,
    );
    final patchedAudioTrak = _patchTrakChunkOffsets(
      prepared.audioTrak,
      audioSegments,
    );

    final finalMoov = _buildBox('moov', [
      prepared.mergedMvhd,
      patchedVideoTrak,
      patchedAudioTrak,
      ...prepared.extraMoovChildren,
    ]);

    if (finalMoov.length != templateMoov.length) {
      throw const Mp4MuxException(
        'Unexpected moov size change while patching chunk offsets.',
      );
    }

    final out = BytesBuilder(copy: false);
    out.add(ftypBytes);
    out.add(finalMoov);

    // Emit combined mdat box header
    final mdatHeader = ByteData(mdatHeaderSize);
    if (mdatHeaderSize == 8) {
      mdatHeader.setUint32(0, combinedPayloadLength + 8, Endian.big);
      mdatHeader.setUint32(4, _fourCcToInt('mdat'), Endian.big);
    } else {
      mdatHeader.setUint32(0, 1, Endian.big);
      mdatHeader.setUint32(4, _fourCcToInt('mdat'), Endian.big);
      mdatHeader.setUint64(8, combinedPayloadLength + 16, Endian.big);
    }
    out.add(mdatHeader.buffer.asUint8List());

    for (final b in videoMdatBoxes) {
      out.add(b.slicePayload(videoBytes));
    }
    for (final b in audioMdatBoxes) {
      out.add(b.slicePayload(audioBytes));
    }

    return out.takeBytes();
  }

  static List<({int oldStart, int oldEnd, int newStart})> _buildMdatSegments(
    List<_Mp4Box> mdatBoxes, {
    required int newPayloadBase,
  }) {
    final segments = <({int oldStart, int oldEnd, int newStart})>[];
    var cursor = newPayloadBase;
    for (final box in mdatBoxes) {
      segments.add((
        oldStart: box.dataStart,
        oldEnd: box.end,
        newStart: cursor,
      ));
      cursor += box.dataLength;
    }
    return segments;
  }

  static Uint8List _mergeMvhd(Uint8List videoMvhdBox, Uint8List? audioMvhdBox) {
    final parsed = _parseSingleBox(videoMvhdBox);
    if (parsed.dataLength < 1) {
      throw const Mp4MuxException('Invalid mvhd box length.');
    }
    final data = ByteData.sublistView(videoMvhdBox);
    final version = videoMvhdBox[parsed.dataStart];

    final videoTimescaleOffset = parsed.dataStart + (version == 1 ? 20 : 12);
    final videoDurationOffset = videoTimescaleOffset + 4;
    final videoNextTrackOffset = parsed.dataStart + (version == 1 ? 108 : 96);

    if (videoNextTrackOffset + 4 > parsed.end) {
      throw const Mp4MuxException('Invalid mvhd box length.');
    }

    final videoTimescale = data.getUint32(videoTimescaleOffset, Endian.big);
    var maxDuration = version == 1
        ? data.getUint64(videoDurationOffset, Endian.big)
        : data.getUint32(videoDurationOffset, Endian.big);

    if (audioMvhdBox != null && videoTimescale > 0) {
      final audioParsed = _parseSingleBox(audioMvhdBox);
      if (audioParsed.dataLength >= 1) {
        final audioData = ByteData.sublistView(audioMvhdBox);
        final audioVersion = audioMvhdBox[audioParsed.dataStart];
        final audioTsOffset =
            audioParsed.dataStart + (audioVersion == 1 ? 20 : 12);
        final audioDurOffset = audioTsOffset + 4;
        if (audioDurOffset + (audioVersion == 1 ? 8 : 4) <= audioParsed.end) {
          final audioTimescale = audioData.getUint32(audioTsOffset, Endian.big);
          final audioDuration = audioVersion == 1
              ? audioData.getUint64(audioDurOffset, Endian.big)
              : audioData.getUint32(audioDurOffset, Endian.big);
          if (audioTimescale > 0) {
            final scaledAudioDuration =
                (audioDuration * videoTimescale) ~/ audioTimescale;
            if (scaledAudioDuration > maxDuration) {
              maxDuration = scaledAudioDuration;
            }
          }
        }
      }
    }

    if (version == 1) {
      data.setUint64(videoDurationOffset, maxDuration, Endian.big);
    } else {
      final clamped = maxDuration > 0xFFFFFFFF ? 0xFFFFFFFF : maxDuration;
      data.setUint32(videoDurationOffset, clamped, Endian.big);
    }

    // Two tracks: track_ID 1 (video) and 2 (audio) -> next_track_ID = 3
    data.setUint32(videoNextTrackOffset, 3, Endian.big);
    return videoMvhdBox;
  }

  static Uint8List _rewriteTrakTrackId(Uint8List trakBox, int trackId) {
    final parsed = _parseSingleBox(trakBox);
    final children = _parseBoxes(trakBox, parsed.dataStart, parsed.end);
    final tkhd = _findBox(children, 'tkhd');
    if (tkhd == null || tkhd.dataLength < 24) {
      throw const Mp4MuxException('Missing or invalid tkhd box.');
    }

    final version = trakBox[tkhd.dataStart];
    final trackIdOffset = tkhd.dataStart + (version == 1 ? 20 : 12);
    if (trackIdOffset + 4 > tkhd.end) {
      throw const Mp4MuxException('Invalid tkhd box length.');
    }
    ByteData.sublistView(trakBox).setUint32(trackIdOffset, trackId, Endian.big);
    return trakBox;
  }

  static int? _readTrakTimescale(Uint8List trakBox) {
    final parsed = _parseSingleBox(trakBox);
    final trakChildren = _parseBoxes(trakBox, parsed.dataStart, parsed.end);
    final mdia = _findBox(trakChildren, 'mdia');
    if (mdia == null) return null;
    final mdiaChildren = _parseBoxes(trakBox, mdia.dataStart, mdia.end);
    final mdhd = _findBox(mdiaChildren, 'mdhd');
    if (mdhd == null || mdhd.dataLength < 16) return null;
    final version = trakBox[mdhd.dataStart];
    final tsOffset = mdhd.dataStart + (version == 1 ? 20 : 12);
    if (tsOffset + 4 > mdhd.end) return null;
    return ByteData.sublistView(trakBox).getUint32(tsOffset, Endian.big);
  }

  static Uint8List _mergeMvex({
    required Uint8List videoBytes,
    required Uint8List audioBytes,
    required _Mp4Box? videoMvex,
    required _Mp4Box? audioMvex,
  }) {
    Uint8List? mehdBytes;
    Uint8List? videoTrexBytes;
    Uint8List? audioTrexBytes;

    if (videoMvex != null) {
      final children = _parseBoxes(
        videoBytes,
        videoMvex.dataStart,
        videoMvex.end,
      );
      final mehd = _findBox(children, 'mehd');
      if (mehd != null) mehdBytes = mehd.sliceBytes(videoBytes);
      final trex = _findBox(children, 'trex');
      if (trex != null) {
        videoTrexBytes = _rewriteTrexTrackId(
          Uint8List.fromList(trex.sliceBytes(videoBytes)),
          1,
        );
      }
    }

    if (audioMvex != null) {
      final children = _parseBoxes(
        audioBytes,
        audioMvex.dataStart,
        audioMvex.end,
      );
      if (mehdBytes == null) {
        final mehd = _findBox(children, 'mehd');
        if (mehd != null) mehdBytes = mehd.sliceBytes(audioBytes);
      }
      final trex = _findBox(children, 'trex');
      if (trex != null) {
        audioTrexBytes = _rewriteTrexTrackId(
          Uint8List.fromList(trex.sliceBytes(audioBytes)),
          2,
        );
      }
    }

    videoTrexBytes ??= _buildDefaultTrex(1);
    audioTrexBytes ??= _buildDefaultTrex(2);

    return _buildBox('mvex', [?mehdBytes, videoTrexBytes, audioTrexBytes]);
  }

  static Uint8List _rewriteTrexTrackId(Uint8List trexBox, int trackId) {
    final parsed = _parseSingleBox(trexBox);
    if (parsed.dataLength < 8) {
      return _buildDefaultTrex(trackId);
    }
    ByteData.sublistView(trexBox)
        .setUint32(parsed.dataStart + 4, trackId, Endian.big);
    return trexBox;
  }

  static Uint8List _buildDefaultTrex(int trackId) {
    final payload = ByteData(24);
    payload.setUint32(4, trackId, Endian.big);
    payload.setUint32(8, 1, Endian.big); // default_sample_description_index
    return _buildBox('trex', [payload.buffer.asUint8List()]);
  }

  static List<_FragmentPair> _extractFragments({
    required Uint8List bytes,
    required List<_Mp4Box> topBoxes,
    required int targetTrackId,
    required int timescale,
  }) {
    final fragments = <_FragmentPair>[];
    for (var i = 0; i < topBoxes.length; i++) {
      final box = topBoxes[i];
      if (box.type != 'moof') continue;

      var mdatIndex = i + 1;
      while (mdatIndex < topBoxes.length &&
          (topBoxes[mdatIndex].type == 'free' ||
              topBoxes[mdatIndex].type == 'skip' ||
              topBoxes[mdatIndex].type == 'emsg')) {
        mdatIndex++;
      }

      if (mdatIndex >= topBoxes.length || topBoxes[mdatIndex].type != 'mdat') {
        throw const Mp4MuxException(
          'Malformed fragmented MP4: moof has no matching mdat.',
        );
      }

      final mdatBox = topBoxes[mdatIndex];
      final materializedMdat = _materializeFragmentMdat(bytes, mdatBox);
      final Uint8List fragmentPayloadBytes;
      if (mdatBox.start > box.end) {
        final intervening = Uint8List.sublistView(
          bytes,
          box.end,
          mdatBox.start,
        );
        fragmentPayloadBytes =
            (BytesBuilder(copy: false)
                  ..add(intervening)
                  ..add(materializedMdat))
                .takeBytes();
      } else {
        fragmentPayloadBytes = materializedMdat;
      }
      final decodeTimeSec = _readMoofDecodeTimeSeconds(
        bytes: bytes,
        moofBox: box,
        timescale: timescale,
        fallbackIndex: fragments.length,
      );
      fragments.add(
        _FragmentPair(
          moofBytes: Uint8List.fromList(box.sliceBytes(bytes)),
          mdatBytes: fragmentPayloadBytes,
          oldMoofStart: box.start,
          decodeTimeSeconds: decodeTimeSec,
          trackId: targetTrackId,
          originalOrder: fragments.length,
        ),
      );
      i = mdatIndex;
    }
    return fragments;
  }

  static Uint8List _materializeFragmentMdat(Uint8List bytes, _Mp4Box mdatBox) {
    if (!mdatBox.isOpenEnded) {
      return mdatBox.sliceBytes(bytes);
    }
    if (mdatBox.size <= 0xFFFFFFFF) {
      final copy = Uint8List.fromList(mdatBox.sliceBytes(bytes));
      ByteData.sublistView(copy).setUint32(0, mdatBox.size, Endian.big);
      return copy;
    }
    final payload = mdatBox.slicePayload(bytes);
    final header = ByteData(16)
      ..setUint32(0, 1, Endian.big)
      ..setUint32(4, _fourCcToInt('mdat'), Endian.big)
      ..setUint64(8, 16 + payload.length, Endian.big);
    return (BytesBuilder(copy: false)
          ..add(header.buffer.asUint8List())
          ..add(payload))
        .takeBytes();
  }

  static double _readMoofDecodeTimeSeconds({
    required Uint8List bytes,
    required _Mp4Box moofBox,
    required int timescale,
    required int fallbackIndex,
  }) {
    final moofChildren = _parseBoxes(bytes, moofBox.dataStart, moofBox.end);
    final traf = _findBox(moofChildren, 'traf');
    if (traf == null) return fallbackIndex.toDouble();
    final trafChildren = _parseBoxes(bytes, traf.dataStart, traf.end);
    final tfdt = _findBox(trafChildren, 'tfdt');
    if (tfdt == null || tfdt.dataLength < 8) return fallbackIndex.toDouble();

    final version = bytes[tfdt.dataStart];
    final data = ByteData.sublistView(bytes);
    final baseTime = version == 1 && tfdt.dataLength >= 12
        ? data.getUint64(tfdt.dataStart + 4, Endian.big)
        : data.getUint32(tfdt.dataStart + 4, Endian.big);

    return timescale > 0 ? baseTime / timescale : baseTime.toDouble();
  }

  static Uint8List _patchMoofOffsetsAndSeq({
    required Uint8List moofBytes,
    required int sequenceNumber,
    required int trackId,
    required int newMoofStart,
    required int oldMoofStart,
  }) {
    final parsed = _parseSingleBox(moofBytes);
    final children = _parseBoxes(moofBytes, parsed.dataStart, parsed.end);
    final data = ByteData.sublistView(moofBytes);

    final mfhd = _findBox(children, 'mfhd');
    if (mfhd != null && mfhd.dataLength >= 8) {
      data.setUint32(mfhd.dataStart + 4, sequenceNumber, Endian.big);
    }

    for (final child in children) {
      if (child.type != 'traf') continue;
      final trafChildren = _parseBoxes(moofBytes, child.dataStart, child.end);
      final tfhd = _findBox(trafChildren, 'tfhd');
      if (tfhd != null && tfhd.dataLength >= 8) {
        final flags =
            (moofBytes[tfhd.dataStart + 1] << 16) |
            (moofBytes[tfhd.dataStart + 2] << 8) |
            moofBytes[tfhd.dataStart + 3];
        data.setUint32(tfhd.dataStart + 4, trackId, Endian.big);

        const baseDataOffsetPresent = 0x000001;
        if ((flags & baseDataOffsetPresent) != 0 && tfhd.dataLength >= 16) {
          final oldBaseOffset = data.getUint64(tfhd.dataStart + 8, Endian.big);
          final adjusted = oldBaseOffset + (newMoofStart - oldMoofStart);
          if (adjusted < 0) {
            throw const Mp4MuxException(
              'Invalid adjusted tfhd base_data_offset.',
            );
          }
          data.setUint64(tfhd.dataStart + 8, adjusted, Endian.big);
        }
      }
    }

    return moofBytes;
  }

  static Uint8List _patchTrakChunkOffsets(
    Uint8List trakBytes,
    List<({int oldStart, int oldEnd, int newStart})> segments,
  ) {
    final parsed = _parseSingleBox(trakBytes);
    final trakChildren = _parseBoxes(trakBytes, parsed.dataStart, parsed.end);
    final mdia = _findBox(trakChildren, 'mdia');
    if (mdia == null) return trakBytes;
    final mdiaChildren = _parseBoxes(trakBytes, mdia.dataStart, mdia.end);
    final minf = _findBox(mdiaChildren, 'minf');
    if (minf == null) return trakBytes;
    final minfChildren = _parseBoxes(trakBytes, minf.dataStart, minf.end);
    final stbl = _findBox(minfChildren, 'stbl');
    if (stbl == null) return trakBytes;

    final stblChildren = _parseBoxes(trakBytes, stbl.dataStart, stbl.end);
    final data = ByteData.sublistView(trakBytes);

    final stco = _findBox(stblChildren, 'stco');
    if (stco != null && stco.dataLength >= 8) {
      final count = data.getUint32(stco.dataStart + 4, Endian.big);
      final entriesStart = stco.dataStart + 8;
      if (entriesStart + count * 4 > stco.end) {
        throw const Mp4MuxException('Corrupt stco table in MP4.');
      }
      for (var i = 0; i < count; i++) {
        final pos = entriesStart + i * 4;
        final oldOffset = data.getUint32(pos, Endian.big);
        final newOffset = _remapOffset(oldOffset, segments);
        if (newOffset > 0xFFFFFFFF) {
          throw const Mp4MuxException(
            'Combined MP4 exceeds 32-bit stco offset limit.',
          );
        }
        data.setUint32(pos, newOffset, Endian.big);
      }
    }

    final co64 = _findBox(stblChildren, 'co64');
    if (co64 != null && co64.dataLength >= 8) {
      final count = data.getUint32(co64.dataStart + 4, Endian.big);
      final entriesStart = co64.dataStart + 8;
      if (entriesStart + count * 8 > co64.end) {
        throw const Mp4MuxException('Corrupt co64 table in MP4.');
      }
      for (var i = 0; i < count; i++) {
        final pos = entriesStart + i * 8;
        final oldOffset = data.getUint64(pos, Endian.big);
        final newOffset = _remapOffset(oldOffset, segments);
        data.setUint64(pos, newOffset, Endian.big);
      }
    }

    return trakBytes;
  }

  static int _remapOffset(
    int oldOffset,
    List<({int oldStart, int oldEnd, int newStart})> segments,
  ) {
    for (final seg in segments) {
      if (oldOffset >= seg.oldStart && oldOffset < seg.oldEnd) {
        return seg.newStart + (oldOffset - seg.oldStart);
      }
    }
    if (segments.length == 1) {
      final only = segments.first;
      return only.newStart + (oldOffset - only.oldStart);
    }
    throw Mp4MuxException(
      'Chunk offset $oldOffset does not fall inside any mdat box.',
    );
  }

  static _Mp4Box _parseSingleBox(Uint8List bytes) {
    final boxes = _parseBoxes(bytes, 0, bytes.length);
    if (boxes.isEmpty) {
      throw const Mp4MuxException('Failed to parse MP4 box.');
    }
    return boxes.first;
  }

  static List<_Mp4Box> _parseBoxes(Uint8List bytes, int start, int end) {
    final boxes = <_Mp4Box>[];
    final data = ByteData.sublistView(bytes);
    var offset = start;

    while (offset + 8 <= end) {
      final size32 = data.getUint32(offset, Endian.big);
      final type = latin1.decode(
        Uint8List.sublistView(bytes, offset + 4, offset + 8),
      );

      var headerSize = 8;
      var isOpenEnded = false;
      int boxSize;
      if (size32 == 1) {
        if (offset + 16 > end) {
          throw Mp4MuxException('Truncated 64-bit box header for $type.');
        }
        boxSize = data.getUint64(offset + 8, Endian.big);
        headerSize = 16;
      } else if (size32 == 0) {
        boxSize = end - offset;
        isOpenEnded = true;
      } else {
        boxSize = size32;
      }

      if (boxSize < headerSize || offset + boxSize > end) {
        throw Mp4MuxException('Invalid box size ($boxSize) for $type.');
      }

      boxes.add(
        _Mp4Box(
          type: type,
          start: offset,
          headerSize: headerSize,
          size: boxSize,
          dataStart: offset + headerSize,
          end: offset + boxSize,
          isOpenEnded: isOpenEnded,
        ),
      );
      offset += boxSize;
    }

    return boxes;
  }

  static _Mp4Box? _findBox(List<_Mp4Box> boxes, String type) {
    for (final box in boxes) {
      if (box.type == type) return box;
    }
    return null;
  }

  static Uint8List _buildBox(String type, List<Uint8List> children) {
    var payloadLen = 0;
    for (final child in children) {
      payloadLen += child.length;
    }
    final totalLen = 8 + payloadLen;
    final builder = BytesBuilder(copy: false);
    final header = ByteData(8);
    header.setUint32(0, totalLen, Endian.big);
    header.setUint32(4, _fourCcToInt(type), Endian.big);
    builder.add(header.buffer.asUint8List());
    for (final child in children) {
      builder.add(child);
    }
    return builder.takeBytes();
  }

  static int _fourCcToInt(String fourCc) {
    final codes = latin1.encode(fourCc);
    return (codes[0] << 24) | (codes[1] << 16) | (codes[2] << 8) | codes[3];
  }
}
